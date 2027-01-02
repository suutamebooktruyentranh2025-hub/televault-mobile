import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/providers/tv_session_provider.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/tv/tv_crypto.dart';
import 'package:televault/services/tv/tv_lan_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpOverrides? previousOverrides;
  late Directory tempDir;
  late AppSecureStorage storage;

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('televault_tv_first_pair_');
    storage = AppSecureStorage(supportDirectory: () async => tempDir);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('POST /pair/commit returns immediately without waiting for slow TDLib start and reports late errors via tdlib-link',
      () async {
    final tdlibBootCompleter = Completer<void>();
    final provider = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: true,
      allowLoopbackForTests: true,
      lanHostResolver: () async => '127.0.0.1',
      startTdlibForPairingOverride: ({
        required int apiId,
        required String apiHash,
      }) =>
          tdlibBootCompleter.future,
    );
    addTearDown(provider.dispose);

    await provider.start();
    final qr = provider.activeQr;
    expect(qr, isNotNull);

    final client = TvLanClient(
      timeout: const Duration(seconds: 2),
      allowLoopbackForTests: true,
    );
    final phoneKeys = await TvCrypto.generateEd25519KeyPair();

    final hello = await client.pairHello(
      qr: qr!,
      controllerKeyPair: phoneKeys,
      phoneName: 'Test Phone',
    );
    provider.approvePairingRequest();

    // Must complete before tdlibBootCompleter resolves (otherwise 2s client timeout).
    await client.pairCommit(
      qr: qr,
      controllerKeyPair: phoneKeys,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
      apiId: 99999,
      apiHash: 'a' * 32,
    );

    final startingState = await client.fetchTdlibPairState(
      qr: qr,
      controllerKeyPair: phoneKeys,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
    );
    expect(startingState.authState, 'starting');

    // Now simulate delayed TDLib startup failure.
    tdlibBootCompleter.completeError(StateError('slow tdlib boom'));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final errorState = await client.fetchTdlibPairState(
      qr: qr,
      controllerKeyPair: phoneKeys,
      tvPublicKeyBase64: hello.tvPublicKeyBase64,
    );
    expect(errorState.authState, 'error');
    expect(errorState.error, contains('slow tdlib boom'));
  });

  test('lifecycle background then foreground regenerates QR bound to the live restarted port',
      () async {
    final provider = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: true,
      allowLoopbackForTests: true,
      lanHostResolver: () async => '127.0.0.1',
    );
    addTearDown(provider.dispose);

    await provider.start();
    final qrBefore = provider.activeQr;
    expect(qrBefore, isNotNull);
    expect(qrBefore!.port, greaterThan(0));

    provider.onAppLifecycleState(false);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    provider.onAppLifecycleState(true);
    // Allow async _resumeLanServer() to bind and regenerate QR.
    await Future<void>.delayed(const Duration(milliseconds: 250));

    final qrAfter = provider.activeQr;
    expect(qrAfter, isNotNull);
    expect(qrAfter!.sessionId, isNot(equals(qrBefore.sessionId)));
    expect(qrAfter.port, greaterThan(0));

    final client = TvLanClient(
      timeout: const Duration(seconds: 2),
      allowLoopbackForTests: true,
    );
    final phoneKeys = await TvCrypto.generateEd25519KeyPair();
    final hello = await client.pairHello(
      qr: qrAfter,
      controllerKeyPair: phoneKeys,
      phoneName: 'Test Phone',
    );
    expect(hello.status, 'pending');
  });

  test('regenerateQr refreshes LAN IP instead of caching fallback 192.168.1.1',
      () async {
    final sequence = <String?>[null, '192.168.1.42', '192.168.1.99'];
    var idx = 0;
    final provider = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async {
        final value = sequence[idx < sequence.length ? idx : sequence.length - 1];
        idx++;
        return value;
      },
    );
    addTearDown(provider.dispose);

    await provider.start();
    expect(provider.activeQr?.host, '192.168.1.1');

    await provider.regenerateQr();
    expect(provider.activeQr?.host, '192.168.1.42');

    await provider.regenerateQr();
    expect(provider.activeQr?.host, '192.168.1.99');
  });
}
