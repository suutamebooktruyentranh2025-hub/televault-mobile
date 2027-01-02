import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/tv/tv_crypto.dart';
import 'package:televault/services/tv/tv_lan_client.dart';
import 'package:televault/services/tv/tv_lan_server.dart';
import 'package:televault/services/tv/tv_paired_devices_store.dart';
import 'package:televault/services/tv/tv_pairing_models.dart';
import 'package:televault/services/tv/tv_tls_cert.dart';

final class _FakeTvDelegate implements TvLanServerDelegate {
  @override
  final String tvDeviceId = 'tv-test-001';
  @override
  String tvName = 'Phòng khách TV';
  @override
  bool isPaired = false;
  @override
  bool isReady = false;
  @override
  TvVaultPolicy? currentPolicy;
  @override
  String? authorizedControllerPublicKey;
  @override
  TvTdlibPairState tdlibPairState = const TvTdlibPairState(
    authState: 'waitOtherDeviceConfirmation',
    qrLink: 'tg://login?token=fake-token',
    linkSequence: 1,
  );

  TvIncomingPairingRequest? lastRequest;
  String? last2faPassword;
  String? lastAppliedOpId;
  int unlinkCalls = 0;
  int expectedAccountId = 123456;
  bool tdlibReadyForComplete = true;

  @override
  void onPairingRequest(TvIncomingPairingRequest request) {
    lastRequest = request;
  }

  @override
  void onPairingCancelled(String sessionId) {
    lastRequest = null;
  }

  @override
  Future<void> onPairingCommit({
    required String controllerPublicKeyBase64,
    required int apiId,
    required String apiHash,
  }) async {
    authorizedControllerPublicKey = controllerPublicKeyBase64;
  }

  @override
  Future<String?> onPairing2faPassword(String password) async {
    last2faPassword = password;
    return null;
  }

  @override
  Future<({bool ok, String? error})> onPairingComplete({
    required TvVaultPolicy policy,
    required int expectedAccountId,
  }) async {
    if (!tdlibReadyForComplete) return (ok: false, error: 'tdlib_not_ready');
    if (expectedAccountId != this.expectedAccountId) {
      authorizedControllerPublicKey = null;
      return (ok: false, error: 'account_mismatch');
    }
    currentPolicy = policy;
    isPaired = true;
    isReady = true;
    tvName = policy.tvName;
    return (ok: true, error: null);
  }

  @override
  Future<TvRemoteStatus> onApplyConfig(TvConfigUpdateCommand command) async {
    final cur = currentPolicy!;
    if (command.operationId == lastAppliedOpId ||
        command.version <= cur.version) {
      return TvRemoteStatus(
        tvDeviceId: tvDeviceId,
        tvName: tvName,
        accountId: cur.accountId,
        policyVersion: cur.version,
        allowedCount: cur.allowedVaultIds.length,
        lockedCount: cur.lockedVaultIds.length,
        ready: isReady,
      );
    }
    lastAppliedOpId = command.operationId;
    final next = cur.copyWith(
      tvName: command.tvName,
      version: command.version,
      allowedVaultIds: command.allowedVaultIds,
      lockedVaultIds: command.lockedVaultIds,
      pinHash: command.pinHash,
      clearPinHash: command.clearPin,
    );
    currentPolicy = next;
    tvName = next.tvName;
    return TvRemoteStatus(
      tvDeviceId: tvDeviceId,
      tvName: tvName,
      accountId: next.accountId,
      policyVersion: next.version,
      allowedCount: next.allowedVaultIds.length,
      lockedCount: next.lockedVaultIds.length,
      ready: isReady,
    );
  }

  @override
  Future<TvUnlinkResult> onUnlink() async {
    unlinkCalls++;
    isPaired = false;
    isReady = false;
    currentPolicy = null;
    authorizedControllerPublicKey = null;
    return const TvUnlinkResult(
      localWiped: true,
      telegramLoggedOut: true,
    );
  }
}

void main() {
  test('isValidPrivateLanHost accepts RFC1918 and rejects public/hostnames', () {
    expect(isValidPrivateLanHost('192.168.1.42'), isTrue);
    expect(isValidPrivateLanHost('10.0.0.5'), isTrue);
    expect(isValidPrivateLanHost('172.16.5.9'), isTrue);
    expect(isValidPrivateLanHost('172.31.255.1'), isTrue);
    expect(isValidPrivateLanHost('172.32.0.1'), isFalse);
    expect(isValidPrivateLanHost('8.8.8.8'), isFalse);
    expect(isValidPrivateLanHost('example.com'), isFalse);
    expect(isValidPrivateLanHost('127.0.0.1'), isFalse);
    expect(isValidPrivateLanHost('127.0.0.1', allowLoopbackForTests: true), isTrue);
  });

  test('TvPairingQrPayload round-trip and validation rejects secrets/public IP',
      () {
    final valid = TvPairingQrPayload(
      version: 1,
      host: '192.168.1.50',
      port: 8443,
      sessionId: 'sess_12345678',
      certFingerprint: 'a' * 64,
      challenge: 'challenge_1234567890abcdef',
      expiresAtEpochMs: DateTime.now().millisecondsSinceEpoch + 120000,
      tvName: 'TV Phòng ngủ',
    );
    final parsed = TvPairingQrPayload.tryParse(valid.toQrString());
    expect(parsed, isNotNull);
    expect(parsed!.host, '192.168.1.50');
    expect(parsed.tvName, 'TV Phòng ngủ');
    expect(parsed.isExpired(), isFalse);

    final badHost = TvPairingQrPayload(
      version: 1,
      host: '1.1.1.1',
      port: 8443,
      sessionId: 'sess_12345678',
      certFingerprint: 'a' * 64,
      challenge: 'challenge_1234567890abcdef',
      expiresAtEpochMs: DateTime.now().millisecondsSinceEpoch + 120000,
    );
    expect(TvPairingQrPayload.tryParse(badHost.toQrString()), isNull);
  });

  test('full HTTPS pinned pairing, 2FA, config idempotency, and unlink flow',
      () async {
    final tls = await TvTlsIdentity.generate(commonName: 'TeleVault TV Test');
    final tvKeys = await TvCrypto.generateEd25519KeyPair();
    final phoneKeys = await TvCrypto.generateEd25519KeyPair();
    final otherPhoneKeys = await TvCrypto.generateEd25519KeyPair();
    final delegate = _FakeTvDelegate();

    final server = TvLanServer(
      tlsIdentity: tls,
      tvKeyPair: tvKeys,
      delegate: delegate,
      bindAddress: InternetAddress.loopbackIPv4,
      enableDiscovery: false,
      allowLoopbackForTests: true,
    );
    final port = await server.start();
    addTearDown(server.stop);

    final qr = server.generateQrPayload(host: '127.0.0.1');
    final client = TvLanClient(allowLoopbackForTests: true);

    // Bad cert fingerprint must be rejected.
    final badQr = TvPairingQrPayload(
      version: qr.version,
      host: qr.host,
      port: qr.port,
      sessionId: qr.sessionId,
      certFingerprint: 'f' * 64,
      challenge: qr.challenge,
      expiresAtEpochMs: qr.expiresAtEpochMs,
    );
    await expectLater(
      client.pairHello(
        qr: badQr,
        controllerKeyPair: phoneKeys,
        phoneName: 'Pixel',
      ),
      throwsA(isA<TvLanException>().having((e) => e.code, 'code', 'tls_pin_failed')),
    );

    // Valid hello produces matching 6-digit code.
    final hello = await client.pairHello(
      qr: qr,
      controllerKeyPair: phoneKeys,
      phoneName: 'Pixel 9',
    );
    expect(hello.status, 'pending');
    expect(hello.verificationCode, delegate.lastRequest?.verificationCode);

    // Second concurrent phone is rejected.
    await expectLater(
      client.pairHello(
        qr: qr,
        controllerKeyPair: otherPhoneKeys,
        phoneName: 'Rogue Phone',
      ),
      throwsA(isA<TvLanException>().having((e) => e.code, 'code', 'pairing_in_progress')),
    );

    // Commit before TV approval is rejected.
    await expectLater(
      client.pairCommit(
        qr: qr,
        controllerKeyPair: phoneKeys,
        tvPublicKeyBase64: hello.tvPublicKeyBase64,
        apiId: 99999,
        apiHash: 'a' * 32,
      ),
      throwsA(isA<TvLanException>().having((e) => e.code, 'code', 'pairing_not_approved')),
    );

    // TV user approves pairing.
    server.approvePendingPairing();
    final status = await client.pairStatus(
      qr: qr,
      controllerKeyPair: phoneKeys,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
    );
    expect(status, 'approved');

    await client.pairCommit(
      qr: qr,
      controllerKeyPair: phoneKeys,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
      apiId: 99999,
      apiHash: 'a' * 32,
    );

    final pairState = await client.fetchTdlibPairState(
      qr: qr,
      controllerKeyPair: phoneKeys,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
    );
    expect(pairState.authState, 'waitOtherDeviceConfirmation');
    expect(pairState.qrLink, 'tg://login?token=fake-token');

    // 2FA password passes straight through once.
    final tfa = await client.submitPairing2fa(
      qr: qr,
      controllerKeyPair: phoneKeys,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
      password: 'test-2fa-value',
    );
    expect(tfa.ok, isTrue);
    expect(delegate.last2faPassword, 'test-2fa-value');

    final pinHash = await TvPinHash.create('2468', iterations: 1000);
    final policy = TvVaultPolicy(
      accountId: 123456,
      tvDeviceId: hello.tvDeviceId,
      tvName: 'TV Phòng khách',
      version: 1,
      allowedVaultIds: {-1001, -1002},
      lockedVaultIds: {-1002},
      pinHash: pinHash,
    );
    await client.pairComplete(
      qr: qr,
      controllerKeyPair: phoneKeys,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
      expectedAccountId: 123456,
      policy: policy,
    );
    expect(delegate.isPaired, isTrue);

    final record = PairedTvRecord(
      tvDeviceId: hello.tvDeviceId,
      name: policy.tvName,
      lastHost: '127.0.0.1',
      lastPort: port,
      tvCertFingerprint: tls.sha256Fingerprint,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
      controllerPublicKeyBase64: phoneKeys.publicKeyBase64,
      controllerKeyId: phoneKeys.keyId,
      accountId: 123456,
      policy: policy,
    );

    // Unpaired/wrong phone cannot call management endpoints.
    await expectLater(
      client.fetchStatus(device: record, controllerKeyPair: otherPhoneKeys),
      throwsA(isA<TvLanException>().having((e) => e.code, 'code', 'invalid_signature')),
    );

    // Config update works and stale/duplicate opId is idempotent.
    final updated = await client.applyConfig(
      device: record,
      controllerKeyPair: phoneKeys,
      command: const TvConfigUpdateCommand(
        operationId: 'op-2',
        version: 2,
        tvName: 'TV Phòng ngủ',
        allowedVaultIds: {-1001},
        lockedVaultIds: {},
      ),
    );
    expect(updated.policyVersion, 2);
    expect(updated.allowedCount, 1);
    expect(updated.tvName, 'TV Phòng ngủ');

    final stale = await client.applyConfig(
      device: record,
      controllerKeyPair: phoneKeys,
      command: const TvConfigUpdateCommand(
        operationId: 'op-1-stale',
        version: 1,
        tvName: 'Old Name',
        allowedVaultIds: {-1001, -1002},
        lockedVaultIds: {-1002},
      ),
    );
    expect(stale.policyVersion, 2);
    expect(stale.tvName, 'TV Phòng ngủ');

    // Unlink reports both local wipe and Telegram logout.
    final unlinkRes = await client.unlink(
      device: record,
      controllerKeyPair: phoneKeys,
    );
    expect(unlinkRes.localWiped, isTrue);
    expect(unlinkRes.telegramLoggedOut, isTrue);
    expect(delegate.unlinkCalls, 1);
  });

  test('TvReplayNonceCache rejects replayed nonces and expired timestamps', () {
    final now = DateTime(2027, 1, 2, 12, 0, 0);
    final cache = TvReplayNonceCache(now: () => now);
    final ts = now.millisecondsSinceEpoch;
    expect(cache.checkAndRecord(timestampMs: ts, nonce: 'n1'), isTrue);
    expect(cache.checkAndRecord(timestampMs: ts, nonce: 'n1'), isFalse);
    expect(
      cache.checkAndRecord(
        timestampMs: ts - const Duration(seconds: 90).inMilliseconds,
        nonce: 'n2',
      ),
      isFalse,
    );
  });

  test('TvPairedDevicesStore supports upsert and remove starting from empty store',
      () async {
    final tempDir =
        await Directory.systemTemp.createTemp('televault_tv_store_test_');
    addTearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    final storage = AppSecureStorage(supportDirectory: () async => tempDir);
    final store = TvPairedDevicesStore(storage: storage);

    // Removing from an empty store must not throw on an unmodifiable list.
    await store.remove('missing-id');
    expect(await store.loadAll(), isEmpty);

    final record = PairedTvRecord(
      tvDeviceId: 'tv-empty-1',
      name: 'TV Phòng khách',
      lastHost: '192.168.2.250',
      lastPort: 8443,
      tvCertFingerprint: 'a' * 64,
      tvPublicKeyBase64: 'tv-pub',
      controllerPublicKeyBase64: 'ctrl-pub',
      controllerKeyId: 'ctrl-id',
      accountId: 123456,
      policy: TvVaultPolicy(
        accountId: 123456,
        tvDeviceId: 'tv-empty-1',
        tvName: 'TV Phòng khách',
        version: 1,
        allowedVaultIds: {-1001},
        lockedVaultIds: {},
      ),
    );

    // First upsert on empty store previously threw UnsupportedError.
    await store.upsert(record);
    final loaded = await store.loadAll();
    expect(loaded.length, 1);
    expect(loaded.single.name, 'TV Phòng khách');

    // Update existing record.
    await store.upsert(record.copyWith(name: 'TV Phòng ngủ'));
    final updated = await store.loadAll();
    expect(updated.length, 1);
    expect(updated.single.name, 'TV Phòng ngủ');

    // Remove record.
    await store.remove('tv-empty-1');
    expect(await store.loadAll(), isEmpty);
  });
}
