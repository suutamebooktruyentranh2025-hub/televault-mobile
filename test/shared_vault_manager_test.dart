import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:televault/models/caption_codec.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/shared_vault_manager.dart';
import 'package:televault/services/telegram/bot_pool_store.dart';
import 'package:televault/services/telegram/bot_upload_pool.dart';
import 'package:televault/services/transfer_service.dart';

import 'helpers/scripted_td.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    sqfliteFfiInit();
    tempDir = Directory.systemTemp.createTempSync('shared_vault_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('starts with empty discovered vaults', () {
    final td = ScriptedTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    expect(manager.discoveredVaults, isEmpty);
  });

  test('discover populates vault list', () async {
    final td = ScriptedTd();
    td.responses['getChats'] = [
      {'chat_ids': [200]},
    ];
    td.responses['getChat'] = [
      {'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1 storage'},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();
    expect(manager.discoveredVaults.length, 1);
    expect(manager.discoveredVaults[0].chatId, 200);
    expect(manager.discoveredVaults[0].title, 'Friend Vault');
    await manager.dispose();
  });

  test('scanVault creates per-vault DB directory', () async {
    final td = ScriptedTd();
    td.responses['getChats'] = [
      {'chat_ids': [200]},
    ];
    td.responses['getChat'] = [
      {'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1 storage'},
    ];
    // getChatHistory for scan — return empty to finish immediately
    td.responses['getChatHistory'] = [
      {'@type': 'messages', 'messages': []},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();
    await manager.scanVault(200);

    final dbDir = Directory('${tempDir.path}/shared-vaults/200');
    expect(dbDir.existsSync(), isTrue);
    await manager.dispose();
  });

  test('getListing returns empty for unscanned vault', () async {
    final td = ScriptedTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    final listing = await manager.getListing(999, '/');
    expect(listing.folders, isEmpty);
    expect(listing.files, isEmpty);
    await manager.dispose();
  });

  test('getFileCount returns 0 for unknown vault', () async {
    final td = ScriptedTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    expect(await manager.getFileCount(999), 0);
    await manager.dispose();
  });

  test('dispose cleans up all instances', () async {
    final td = ScriptedTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.dispose();
    expect(manager.discoveredVaults, isEmpty);
  });

  test('discover retains disk-cached shared vaults even when omitted from getChats', () async {
    // Create a local shared vault folder on disk for chatId 300
    final diskVaultDir = Directory('${tempDir.path}/shared-vaults/300');
    diskVaultDir.createSync(recursive: true);

    final td = ScriptedTd();
    // getChats does not return 300
    td.responses['getChats'] = [
      {'chat_ids': <int>[]},
    ];
    // But getChat verifies it
    td.responses['getChat'] = [
      {'id': 300, 'title': 'Cached Vault 300', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1 storage'},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();
    expect(manager.discoveredVaults.any((v) => v.chatId == 300), isTrue);
    await manager.dispose();
  });

  test('vaultServiceFor uses shared chatId and saves localPath to shared vault DB', () async {
    final tmp = File('${tempDir.path}/shared_file.bin')..writeAsBytesSync([9, 8, 7]);
    final digest = sha256.convert([9, 8, 7]).toString();
    final entry = VaultEntry(
      messageId: 77,
      path: '/shared.bin',
      size: 3,
      sha256: digest,
      mtime: DateTime.utc(2026),
    );
    final td = ScriptedTd();
    td.responses['getChatHistory'] = [
      {
        '@type': 'messages',
        'messages': [
          {
            '@type': 'message',
            'id': 77,
            'chat_id': 200,
            'content': {
              '@type': 'messageDocument',
              'document': {'document': {'id': 770}},
              'caption': {'text': encodeCaption(entry)},
            },
          },
        ],
      },
      {'@type': 'messages', 'messages': []},
    ];
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 77,
        'chat_id': 200,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 770}},
        },
      },
    ];
    td.responses['getFile'] = [
      {
        '@type': 'file',
        'id': 770,
        'size': 3,
        'local': {'is_downloading_completed': true, 'path': tmp.path},
      },
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.scanVault(200);

    final queue = TransferQueue(maxConcurrent: 1);
    final sharedVault = manager.vaultServiceFor(200, queue);
    expect(sharedVault, isNotNull);
    expect(sharedVault!.chatId, 200);

    final (_, done) = sharedVault.enqueueDownload(entry);
    await done;

    final getMsg = td.sent.singleWhere((r) => r['@type'] == 'getMessage');
    expect(getMsg['chat_id'], 200);
    expect(await sharedVault.readLocalPath(77), tmp.path);
    expect(manager.dbFor(200), isNotNull);

    queue.dispose();
    await manager.dispose();
  });

  test('discover splits ownedExtraVaults and sharedOnlyVaults and prunes removed ghost vault', () async {
    final ghostDir = Directory('${tempDir.path}/shared-vaults/400')..createSync(recursive: true);
    expect(ghostDir.existsSync(), isTrue);

    final td = ScriptedTd();
    td.responses['getChats'] = [
      {'chat_ids': [200, 300]},
    ];
    td.responses['getChat'] = [
      {'id': 200, 'title': 'My Comics Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
      {'id': 300, 'title': 'Team Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
      {'id': 400, 'title': 'Ghost Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 40}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1'},
      {'description': '#televault-v1'},
    ];
    td.responses['getSupergroup'] = [
      {'status': {'@type': 'chatMemberStatusCreator'}},
      {'status': {'@type': 'chatMemberStatusAdministrator', 'rights': {'can_post_messages': true}}},
      {'status': {'@type': 'chatMemberStatusLeft'}},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();

    expect(manager.ownedExtraVaults.map((v) => v.chatId), [200]);
    expect(manager.sharedOnlyVaults.map((v) => v.chatId), [300]);
    expect(manager.sharedOnlyVaults.single.canWrite, isTrue);
    expect(manager.discoveredVaults.any((v) => v.chatId == 400), isFalse);

    await manager.dispose();
  });

  test('createOwnedVault creates channel and initializes writable owned vault instance', () async {
    final td = ScriptedTd();
    td.responses['createNewSupergroupChat'] = [
      {'@type': 'chat', 'id': 555},
    ];
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    final created = await manager.createOwnedVault('  Backup Docs  ');
    expect(created.chatId, 555);
    expect(created.title, 'Backup Docs');
    expect(created.isOwner, isTrue);
    expect(created.canWrite, isTrue);
    expect(manager.ownedExtraVaults.single.chatId, 555);
    expect(manager.dbFor(555), isNotNull);
    expect(manager.channelFor(555), isNotNull);

    await manager.dispose();
  });

  test('ensureWritableSharedVault allows writable vaults and rejects read-only vaults', () async {
    final td = ScriptedTd();
    td.responses['getChats'] = [
      {'chat_ids': [300, 301]},
    ];
    td.responses['getChat'] = [
      {'id': 300, 'title': 'Writable', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
      {'id': 301, 'title': 'ReadOnly', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 31}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1'},
      {'description': '#televault-v1'},
    ];
    td.responses['getSupergroup'] = [
      {'status': {'@type': 'chatMemberStatusAdministrator', 'rights': {'can_post_messages': true}}},
      {'status': {'@type': 'chatMemberStatusMember'}},
    ];
    td.responses['getChatHistory'] = [
      {'@type': 'messages', 'messages': []},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();

    final queue = TransferQueue(maxConcurrent: 1);
    expect(await manager.ensureWritableSharedVault(301, queue), isNull);
    final writableSvc = await manager.ensureWritableSharedVault(300, queue);
    expect(writableSvc, isNotNull);
    expect(writableSvc!.chatId, 300);

    queue.dispose();
    await manager.dispose();
  });

  test('openOwnedVault returns immediately with needsScan=true without scanning history', () async {
    final td = ScriptedTd();
    td.responses['getChats'] = [
      {'chat_ids': [200]},
    ];
    td.responses['getChat'] = [
      {'id': 200, 'title': 'Ebook sách', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1'},
    ];
    td.responses['getSupergroup'] = [
      {'status': {'@type': 'chatMemberStatusCreator'}},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();

    final queue = TransferQueue(maxConcurrent: 1);
    final opened = await manager.openOwnedVault(200, queue);
    expect(opened, isNotNull);
    expect(opened!.needsScan, isTrue);
    expect(opened.vault.chatId, 200);
    expect(td.sent.where((m) => m['@type'] == 'getChatHistory'), isEmpty);

    queue.dispose();
    await manager.dispose();
  });

  test('concurrent scanVault calls deduplicate to a single history scan', () async {
    final td = _DelayedHistoryTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );

    final progress1 = <int>[];
    final progress2 = <int>[];
    final f1 = manager.scanVault(200, onProgress: progress1.add);
    final f2 = manager.scanVault(200, onProgress: progress2.add);

    await td.firstHistoryRequest.future;
    td.releaseHistory.complete({
      '@type': 'messages',
      'messages': [
        {
          'id': 10,
          'content': {
            '@type': 'messageDocument',
            'caption': {'text': encodeCaption(VaultEntry(messageId: 10, path: '/book.epub', size: 1, sha256: 'abc', mtime: DateTime.utc(2026)))},
          },
        },
      ],
    });
    await Future.wait([f1, f2]);

    expect(td.historyRequests, 2);
    expect(progress1, [1]);
    expect(progress2, [1]);

    await manager.dispose();
  });

  test('openOwnedVault and ensureWritableSharedVault forward botUploadPool', () async {
    final td = ScriptedTd();
    td.responses['getChats'] = [
      {'chat_ids': [300]},
    ];
    td.responses['getChat'] = [
      {'id': 300, 'title': 'Owned Extra', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
    ];
    td.responses['getSupergroup'] = [
      {'status': {'@type': 'chatMemberStatusCreator'}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1 extra'},
    ];
    td.responses['getChatHistory'] = [
      {'@type': 'messages', 'messages': []},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();

    final store = BotPoolStore(tempDir.path);
    final pool = BotUploadPool(
      store: store,
      rootDataDir: tempDir.path,
      getApiCredentials: () => (apiId: 1, apiHash: 'hash'),
      createClient: ({required botId, required tdDir, required filesDir}) async =>
          ScriptedTd(),
    );
    addTearDown(pool.dispose);

    final queue = TransferQueue();
    addTearDown(queue.dispose);
    final opened = await manager.openOwnedVault(300, queue, botUploadPool: pool);
    expect(opened, isNotNull);
    expect(identical(opened!.vault.botUploadPool, pool), isTrue);

    final shared = await manager.ensureWritableSharedVault(
      300,
      queue,
      botUploadPool: pool,
    );
    expect(shared, isNotNull);
    expect(identical(shared!.botUploadPool, pool), isTrue);

    await manager.dispose();
  });
}

class _DelayedHistoryTd extends ScriptedTd {
  final firstHistoryRequest = Completer<void>();
  final releaseHistory = Completer<Map<String, dynamic>>();
  int historyRequests = 0;

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) async {
    final type = request['@type'] as String;
    if (type == 'getChatHistory') {
      sent.add(request);
      historyRequests++;
      if (historyRequests == 1) {
        firstHistoryRequest.complete();
        return releaseHistory.future;
      }
      return {'@type': 'messages', 'messages': []};
    }
    return super.send(request);
  }
}
