import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/services/tv/tv_crypto.dart';
import 'package:televault/services/tv/tv_pairing_models.dart';
import 'package:televault/services/tv/tv_pin_lock_controller.dart';
import 'package:televault/services/tv/tv_policy_guard.dart';
import 'package:televault/services/tv/tv_watch_history_store.dart';

void main() {
  late Directory tempDir;
  late AppSecureStorage storage;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('televault_tv_policy_test_');
    storage = AppSecureStorage(supportDirectory: () async => tempDir);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('TvPinLockController enforces 5-strike 30s lockout, escalates, persists',
      () async {
    var clock = DateTime(2027, 1, 2, 10, 0, 0);
    final pinHash = await TvPinHash.create('1357', iterations: 1000);
    final lock = TvPinLockController(
      tvDeviceId: 'tv-pin-1',
      storage: storage,
      now: () => clock,
    );

    for (var i = 0; i < 4; i++) {
      final res = await lock.verifyAndUnlock(
        chatId: -1001,
        candidatePin: '0000',
        pinHash: pinHash,
      );
      expect(res.status, TvPinVerifyStatus.wrongPin);
      expect(res.remainingAttempts, 4 - i);
    }
    final fifth = await lock.verifyAndUnlock(
      chatId: -1001,
      candidatePin: '0000',
      pinHash: pinHash,
    );
    expect(fifth.status, TvPinVerifyStatus.lockedOut);
    expect(fifth.lockoutRemaining.inSeconds, 30);

    // Restarting TV app preserves lockout state.
    final restarted = TvPinLockController(
      tvDeviceId: 'tv-pin-1',
      storage: storage,
      now: () => clock,
    );
    await restarted.load();
    expect(restarted.isLockedOut, isTrue);
    final blocked = await restarted.verifyAndUnlock(
      chatId: -1001,
      candidatePin: '1357',
      pinHash: pinHash,
    );
    expect(blocked.status, TvPinVerifyStatus.lockedOut);

    // Advance past 30s -> correct PIN unlocks vault.
    clock = clock.add(const Duration(seconds: 31));
    final ok = await restarted.verifyAndUnlock(
      chatId: -1001,
      candidatePin: '1357',
      pinHash: pinHash,
    );
    expect(ok.status, TvPinVerifyStatus.unlocked);
    expect(restarted.isVaultUnlocked(-1001), isTrue);

    // lockAll clears unlock immediately.
    restarted.lockAll();
    expect(restarted.isVaultUnlocked(-1001), isFalse);
  });

  test('TvPolicyGuard default-deny matrix, stale generation, and revocation',
      () async {
    final lock = TvPinLockController(tvDeviceId: 'tv-guard-1', storage: storage);
    final pinHash = await TvPinHash.create('4321', iterations: 1000);
    final guard = TvPolicyGuard(
      pinLock: lock,
      initialPolicy: TvVaultPolicy(
        accountId: 10,
        tvDeviceId: 'tv-guard-1',
        tvName: 'TV A',
        version: 1,
        allowedVaultIds: {-1001, -1002},
        lockedVaultIds: {-1002},
        pinHash: pinHash,
      ),
    );

    expect(guard.evaluate(-1001), TvAccessDecision.allowed);
    expect(guard.evaluate(-1002), TvAccessDecision.requiresPin);
    // Hidden or newly added vault is default-deny.
    expect(guard.evaluate(-1009), TvAccessDecision.denied);

    final genBefore = guard.policyGeneration;
    expect(
      guard.isResultStillValid(chatId: -1001, generation: genBefore),
      isTrue,
    );

    // Unlock -1002 then revoke it in policy update.
    await lock.verifyAndUnlock(
      chatId: -1002,
      candidatePin: '4321',
      pinHash: pinHash,
    );
    expect(guard.evaluate(-1002), TvAccessDecision.allowed);

    final revoked = guard.updatePolicy(TvVaultPolicy(
      accountId: 10,
      tvDeviceId: 'tv-guard-1',
      tvName: 'TV A',
      version: 2,
      allowedVaultIds: {-1001},
      lockedVaultIds: {},
      pinHash: pinHash,
    ));
    expect(revoked, {-1002});
    expect(guard.evaluate(-1002), TvAccessDecision.denied);
    expect(
      guard.isResultStillValid(chatId: -1001, generation: genBefore),
      isFalse,
    );
  });

  test('TvWatchHistoryStore isolates same filename across vaults & purges revoked',
      () async {
    final store = TvWatchHistoryStore(tempDir.path);
    await store.saveProgress(const TvWatchHistoryEntry(
      accountId: 1,
      chatId: -1001,
      messageId: 101,
      title: 'movie.mp4',
      positionMs: 12000,
      durationMs: 60000,
      updatedAtMs: 1000,
    ));
    await store.saveProgress(const TvWatchHistoryEntry(
      accountId: 1,
      chatId: -1002,
      messageId: 202,
      title: 'movie.mp4',
      positionMs: 45000,
      durationMs: 60000,
      updatedAtMs: 2000,
    ));

    final v1 = await store.getContinueWatching(accountId: 1, chatId: -1001);
    final v2 = await store.getContinueWatching(accountId: 1, chatId: -1002);
    expect(v1.single.positionMs, 12000);
    expect(v2.single.positionMs, 45000);

    await store.purgeVault(accountId: 1, chatId: -1001);
    expect(await store.getContinueWatching(accountId: 1, chatId: -1001), isEmpty);
    expect(
      (await store.getContinueWatching(accountId: 1, chatId: -1002)).single.positionMs,
      45000,
    );
  });

  test('findAllVaultChannels warms loadChats and discovers owned, shared, and archived vaults without duplicates',
      () async {
    final td = _FakeVaultListTd();
    final vaults = await ChannelService.findAllVaultChannels(td, -1000);
    expect(td.loadChatsCalls, greaterThanOrEqualTo(3));
    expect(vaults.map((v) => v.chatId).toSet(), {-1001, -1002, -1003});
    expect(vaults.length, 3);
    expect(vaults.firstWhere((v) => v.chatId == -1001).isOwner, isTrue);
    expect(vaults.firstWhere((v) => v.chatId == -1002).isOwner, isFalse);
    expect(vaults.firstWhere((v) => v.chatId == -1003).title, 'Phim AI');
    expect(vaults.firstWhere((v) => v.chatId == -1003).isOwner, isTrue);
  });
}

final class _FakeVaultListTd implements TdSender {
  int loadChatsCalls = 0;
  final Map<String, int> _loadByList = <String, int>{};

  @override
  Stream<Map<String, dynamic>> get updates => const Stream.empty();

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> req) async {
    switch (req['@type']) {
      case 'loadChats':
        loadChatsCalls++;
        final listType = (req['chat_list'] as Map?)?['@type']?.toString() ??
            'chatListMain';
        final count = (_loadByList[listType] ?? 0) + 1;
        _loadByList[listType] = count;
        if (listType == 'chatListMain' && count == 1) return {'@type': 'ok'};
        throw TdException(404, 'Not Found');
      case 'getChats':
        final listType = (req['chat_list'] as Map?)?['@type']?.toString() ??
            'chatListMain';
        if (listType == 'chatListArchive') {
          return {
            'chat_ids': [-1001, -1003],
          };
        }
        return {
          'chat_ids': [-1000, -1001, -1002],
        };
      case 'getChat':
        final id = req['chat_id'] as int;
        final title = switch (id) {
          -1001 => 'Kho phụ',
          -1003 => 'Phim AI',
          _ => 'Kho chia sẻ',
        };
        return {
          'id': id,
          'title': title,
          'type': {
            '@type': 'chatTypeSupergroup',
            'is_channel': true,
            'supergroup_id': -id,
          },
        };
      case 'getSupergroupFullInfo':
        return {'description': 'TeleVault #televault-v1'};
      case 'getSupergroup':
        final sgId = req['supergroup_id'] as int;
        return {
          'status': {
            '@type': (sgId == 1001 || sgId == 1003)
                ? 'chatMemberStatusCreator'
                : 'chatMemberStatusMember',
          },
        };
      default:
        return {'@type': 'ok'};
    }
  }
}
