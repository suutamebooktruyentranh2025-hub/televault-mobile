import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';

void main() {
  late Directory tempDir;
  late AppSecureStorage storage;
  late DateTime fakeNow;

  const int chatA = -100111222;
  const int chatB = -100333444;
  const int fastIterations = 2000;
  const String passphrase = 'session-lock-passphrase';

  TvencKeyService makeService({
    TvencAutoLockPolicy defaultPolicy = TvencAutoLockPolicy.after5Min,
  }) {
    return TvencKeyService(
      storage: storage,
      accountKeyScope: 'test_autolock',
      pbkdf2Iterations: fastIterations,
      defaultPolicy: defaultPolicy,
      clock: () => fakeNow,
    );
  }

  Future<TvencHeader> createEncryptedHeader(
    TvencKeyService svc, {
    required int originChatId,
    required String name,
  }) async {
    final src = File(p.join(tempDir.path, '${name}_src.bin'));
    final dst = File(p.join(tempDir.path, '$name.tvenc'));
    await src.writeAsBytes(Uint8List.fromList(List<int>.generate(64, (i) => i)));
    final master = await svc.deriveMasterSecret(
      passphrase,
      originChatId: originChatId,
    );
    await TvencCipher.encryptFile(
      source: src,
      dest: dst,
      originChatId: originChatId,
      masterSecret: master,
      meta: TvencEmbeddedMeta(originalName: name, mimeType: 'video/mp4'),
      chunkPlaintextSize: 1024,
    );
    final raf = await dst.open();
    try {
      return await TvencCipher.readHeader(raf);
    } finally {
      await raf.close();
    }
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tvenc_autolock_test_');
    storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
      useFileStore: true,
    );
    fakeNow = DateTime.utc(2026, 12, 29, 9, 0, 0);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test('native key copy can be erased independently of the channel buffer', () {
    final buffer = Uint8List(32)..fillRange(0, 32, 7);
    final owned = TvencKeyService.takeNativeKey(buffer.asUnmodifiableView());
    expect(owned, orderedEquals(buffer));
    owned.fillRange(0, owned.length, 0);
    expect(buffer, everyElement(7));
    final second = TvencKeyService.takeNativeKey(buffer);
    expect(buffer, everyElement(0));
    expect(second, everyElement(7));
  });

  group('biometric sessions', () {
    const channel = MethodChannel('com.televault.televault/tvenc');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final protected = <String, Uint8List>{};
    bool cancel = false;
    Completer<void>? pending;
    Completer<void>? started;
    setUp(() {
      protected.clear();
      cancel = false;
      pending = null;
      started = null;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final id = (call.arguments as Map?)?['id'] as String? ?? '';
        switch (call.method) {
          case 'available':
            return true;
          case 'store':
            protected[id] = Uint8List.fromList(call.arguments['key'] as Uint8List);
            return true;
          case 'read':
            started?.complete();
            await pending?.future;
            return cancel ? null : protected[id];
          case 'remove':
            protected.remove(id);
            return true;
        }
        return null;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('background timeout survives an in-flight biometric response', () async {
      final svc = makeService();
      final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'bg');
      await svc.setBiometricsEnabled(true);
      await svc.unlockHeaderWithPassphrase(header, passphrase, rememberInKeychain: true);
      await svc.lockDevice();
      started = Completer<void>();
      pending = Completer<void>();
      final read = svc.unlockWithBiometrics(header);
      await started!.future;
      await svc.onAppBackgrounded();
      pending!.complete();
      await read;
      fakeNow = fakeNow.add(const Duration(minutes: 6));
      await svc.onAppResumed();
      expect(await svc.isUnlocked(), isFalse);
    });

    test('biometric channel can return read-only bytes and relock', () async {
      final svc = makeService();
      final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'native');
      await svc.setBiometricsEnabled(true);
      await svc.unlockHeaderWithPassphrase(header, passphrase, rememberInKeychain: true);
      await svc.lockDevice();
      final response = channel.codec.encodeSuccessEnvelope(protected.values.single);
      messenger.setMockMessageHandler(channel.name, (message) async {
        expect(channel.codec.decodeMethodCall(message!).method, 'read');
        return response.asUnmodifiableView();
      });
      expect(await svc.unlockWithBiometrics(header), isNotNull);
      await svc.lockDevice();
      expect(await svc.isUnlocked(), isFalse);
      expect(await svc.tryResolveFileKeyForHeader(header), isNull);
    });

    test('only a verified password enrolls, lock requires a fresh prompt', () async {
      final svc = makeService(defaultPolicy: TvencAutoLockPolicy.never);
      final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'bio');
      await svc.savePassphrase(passphrase, primaryChatId: chatA);
      await svc.setBiometricsEnabled(true);
      expect(await svc.hasSavedPassphrase(), isFalse);
      expect(await svc.getAutoLockPolicy(), TvencAutoLockPolicy.after5Min);
      await svc.lockDevice();
      await expectLater(svc.unlockHeaderWithPassphrase(header, 'invalid',
          rememberInKeychain: true), throwsA(isA<TvencWrongPassphraseException>()));
      expect(protected, isEmpty);
      await svc.unlockHeaderWithPassphrase(header, passphrase, rememberInKeychain: true);
      expect(protected.length, 1);
      await svc.lockDevice();
      final restarted = makeService();
      expect(await restarted.tryResolveFileKeyForHeader(header), isNull);
      cancel = true;
      expect(await restarted.unlockWithBiometrics(header), isNull);
      expect(await restarted.isUnlocked(), isFalse);
      cancel = false;
      expect(await restarted.unlockWithBiometrics(header), isNotNull);
      expect(await restarted.isUnlocked(), isTrue);
      await restarted.lockDevice();
      pending = Completer<void>();
      started = Completer<void>();
      final reading = restarted.unlockWithBiometrics(header);
      await started!.future;
      await restarted.lockDevice();
      pending!.complete();
      started = null;
      expect(await reading, isNull);
      expect(await restarted.isUnlocked(), isFalse);
      protected.values.single.fillRange(0, 32, 0);
      expect(await restarted.unlockWithBiometrics(header), isNull);
      expect(await restarted.isUnlocked(), isFalse);
      await restarted.unlockHeaderWithPassphrase(header, passphrase, rememberInKeychain: true);
      await restarted.lockDevice();
      expect(await restarted.unlockWithBiometrics(header), isNotNull);
      await restarted.setBiometricsEnabled(false);
      expect(protected, isEmpty);
    });
  });

  test('timed policy (after5Min) keeps key in RAM only and locks on app kill', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'a.mp4');

    final derived = await svc.unlockHeaderWithPassphrase(
      header,
      passphrase,
      rememberInKeychain: true,
    );
    expect(derived.aesKeyBytes, hasLength(32));
    expect(await svc.isUnlocked(), isTrue);
    // Must NOT persist passphrase in AppSecureStorage under timed policy.
    expect(await svc.hasSavedPassphrase(), isFalse);
    expect(await svc.tryResolveFileKeyForHeader(header), isNotNull);

    // Simulate kill & restart by creating a fresh TvencKeyService over the same storage.
    final restarted = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    expect(await restarted.isUnlocked(), isFalse);
    expect(await restarted.tryResolveFileKeyForHeader(header), isNull);
  });

  test('background timeout keeps unlocked at 4m59s and locks at 5m00s', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'b.mp4');
    await svc.unlockHeaderWithPassphrase(
      header,
      passphrase,
      rememberInKeychain: true,
    );

    await svc.onAppBackgrounded();
    fakeNow = fakeNow.add(const Duration(minutes: 4, seconds: 59));
    expect(await svc.onAppResumed(), isFalse);
    expect(await svc.isUnlocked(), isTrue);
    expect(await svc.tryResolveFileKeyForHeader(header), isNotNull);

    await svc.onAppBackgrounded();
    fakeNow = fakeNow.add(const Duration(minutes: 5));
    expect(await svc.onAppResumed(), isTrue);
    expect(await svc.isUnlocked(), isFalse);
    expect(await svc.tryResolveFileKeyForHeader(header), isNull);
  });

  test('immediate policy locks right when app moves to background', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.immediate);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'c.mp4');
    await svc.unlockHeaderWithPassphrase(
      header,
      passphrase,
      rememberInKeychain: true,
    );
    expect(await svc.isUnlocked(), isTrue);

    await svc.onAppBackgrounded();
    expect(await svc.isUnlocked(), isFalse);
    expect(await svc.tryResolveFileKeyForHeader(header), isNull);
  });

  test('cross-vault originChatId unlock works in RAM-only mode', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    final headerA = await createEncryptedHeader(svc, originChatId: chatA, name: 'va.mp4');
    final headerB = await createEncryptedHeader(svc, originChatId: chatB, name: 'vb.mp4');

    await svc.unlockHeaderWithPassphrase(
      headerA,
      passphrase,
      rememberInKeychain: true,
    );
    expect(await svc.hasSavedPassphrase(), isFalse);

    final keyB = await svc.tryResolveFileKeyForHeader(headerB);
    expect(keyB, isNotNull);
    expect(keyB!.aesKeyBytes, hasLength(32));
  });

  test('switching never -> after5Min purges Keychain while keeping RAM; after5Min -> never persists', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.never);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'sw.mp4');

    await svc.savePassphrase(passphrase, primaryChatId: chatA);
    expect(await svc.hasSavedPassphrase(), isTrue);

    await svc.setAutoLockPolicy(TvencAutoLockPolicy.after5Min);
    expect(await svc.hasSavedPassphrase(), isFalse);
    expect(await svc.isUnlocked(), isTrue);
    expect(await svc.tryResolveFileKeyForHeader(header), isNotNull);

    // Fresh instance sees locked after kill.
    final killed = makeService();
    expect(await killed.getAutoLockPolicy(), TvencAutoLockPolicy.after5Min);
    expect(await killed.isUnlocked(), isFalse);

    // Switch back to never while current session is unlocked in RAM -> persists!
    await svc.setAutoLockPolicy(TvencAutoLockPolicy.never);
    expect(await svc.hasSavedPassphrase(), isTrue);
    final restarted = makeService();
    expect(await restarted.getAutoLockPolicy(), TvencAutoLockPolicy.never);
    expect(await restarted.isUnlocked(), isTrue);
    expect(await restarted.tryResolveFileKeyForHeader(header), isNotNull);
  });

  test('lockDevice preserves the selected auto-lock policy', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.never);
    await svc.setAutoLockPolicy(TvencAutoLockPolicy.after15Min);
    await svc.savePassphrase(passphrase, primaryChatId: chatA);
    expect(await svc.isUnlocked(), isTrue);

    await svc.lockDevice();
    expect(await svc.isUnlocked(), isFalse);
    expect(await svc.hasSavedPassphrase(), isFalse);
    expect(await svc.getAutoLockPolicy(), TvencAutoLockPolicy.after15Min);
  });

  test('wrong passphrase with policyOverride does not mutate saved policy or Keychain', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.never);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'neg.mp4');
    await svc.savePassphrase(passphrase, primaryChatId: chatA);

    await expectLater(
      svc.unlockHeaderWithPassphrase(
        header,
        'wrong-passphrase',
        rememberInKeychain: true,
        policyOverride: TvencAutoLockPolicy.immediate,
      ),
      throwsA(isA<TvencWrongPassphraseException>()),
    );

    expect(await svc.getAutoLockPolicy(), TvencAutoLockPolicy.never);
    expect(await svc.hasSavedPassphrase(), isTrue);
  });

  test('onAppResumed cancels in-flight onAppBackgrounded timestamp', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'lc.mp4');
    await svc.unlockHeaderWithPassphrase(
      header,
      passphrase,
      rememberInKeychain: true,
    );

    final bgFuture = svc.onAppBackgrounded();
    final resumedLocked = await svc.onAppResumed();
    await bgFuture;

    expect(resumedLocked, isFalse);
    fakeNow = fakeNow.add(const Duration(minutes: 10));
    // Must stay unlocked because resume already happened after background call.
    expect(await svc.isUnlocked(), isTrue);
  });

  group('unified vault passphrase verifier & unlock', () {
    test('hasConfiguredPassphrase persists across lockSession and lockDevice', () async {
      final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
      expect(await svc.hasConfiguredPassphrase(), isFalse);

      await svc.savePassphrase(passphrase, primaryChatId: chatA);
      expect(await svc.hasConfiguredPassphrase(), isTrue);
      expect(await svc.isUnlocked(), isTrue);

      svc.lockSession();
      expect(await svc.isUnlocked(), isFalse);
      expect(await svc.hasConfiguredPassphrase(), isTrue);

      await svc.lockDevice();
      expect(await svc.isUnlocked(), isFalse);
      expect(await svc.hasConfiguredPassphrase(), isTrue);
    });

    test('unlockVaultWithPassphrase verifies against saved verifier', () async {
      final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
      await svc.savePassphrase(passphrase, primaryChatId: chatA);
      final expectedMaster = await svc.tryResolveMasterSecretForChat(chatA);
      expect(expectedMaster, isNotNull);

      await svc.lockDevice();
      expect(await svc.isUnlocked(), isFalse);

      await expectLater(
        svc.unlockVaultWithPassphrase('wrong-pass', primaryChatId: chatA),
        throwsA(isA<TvencWrongPassphraseException>()),
      );
      expect(await svc.isUnlocked(), isFalse);

      final ok = await svc.unlockVaultWithPassphrase(
        passphrase,
        primaryChatId: chatA,
      );
      expect(ok, isTrue);
      expect(await svc.isUnlocked(), isTrue);
      final unlockedMaster = await svc.tryResolveMasterSecretForChat(chatA);
      expect(unlockedMaster, orderedEquals(expectedMaster!));
    });

    test('unlockVaultWithBiometrics restores enrolled master secret after lockDevice', () async {
      const channel = MethodChannel('com.televault.televault/tvenc');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final protected = <String, Uint8List>{};
      var cancel = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final id = (call.arguments as Map?)?['id'] as String? ?? '';
        switch (call.method) {
          case 'available':
            return true;
          case 'store':
            protected[id] = Uint8List.fromList(call.arguments['key'] as Uint8List);
            return true;
          case 'read':
            return cancel ? null : protected[id];
          case 'remove':
            protected.remove(id);
            return true;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
      await svc.setBiometricsEnabled(true);
      await svc.savePassphrase(passphrase, primaryChatId: chatA);
      final expectedMaster = await svc.tryResolveMasterSecretForChat(chatA);
      await svc.lockDevice();

      cancel = true;
      expect(await svc.unlockVaultWithBiometrics(primaryChatId: chatA), isFalse);
      expect(await svc.isUnlocked(), isFalse);

      cancel = false;
      expect(await svc.unlockVaultWithBiometrics(primaryChatId: chatA), isTrue);
      expect(await svc.isUnlocked(), isTrue);
      final restored = await svc.tryResolveMasterSecretForChat(chatA);
      expect(restored, orderedEquals(expectedMaster!));
    });

    test('runWithoutAutoLock prevents immediate and timed auto-lock during system pickers and restores afterward', () async {
      final svc = makeService(defaultPolicy: TvencAutoLockPolicy.immediate);
      await svc.savePassphrase(passphrase, primaryChatId: chatA);
      expect(await svc.isUnlocked(), isTrue);

      await svc.runWithoutAutoLock(() async {
        await svc.onAppBackgrounded();
        await svc.onAppResumed();
        expect(await svc.isUnlocked(), isTrue);
      });

      // Normal auto-lock resumes after runWithoutAutoLock finishes (even on error).
      await expectLater(
        svc.runWithoutAutoLock(() async => throw StateError('picker failed')),
        throwsA(isA<StateError>()),
      );
      await svc.onAppBackgrounded();
      expect(await svc.isUnlocked(), isFalse);
    });

    test('isUnlockedForChat distinguishes cached biometric master across chats', () async {
      const channel = MethodChannel('com.televault.televault/tvenc');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final protected = <String, Uint8List>{};
      messenger.setMockMethodCallHandler(channel, (call) async {
        final id = (call.arguments as Map?)?['id'] as String? ?? '';
        switch (call.method) {
          case 'available':
            return true;
          case 'store':
            protected[id] = Uint8List.fromList(call.arguments['key'] as Uint8List);
            return true;
          case 'read':
            return protected[id];
          case 'remove':
            protected.remove(id);
            return true;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final svc = makeService(defaultPolicy: TvencAutoLockPolicy.immediate);
      await svc.setBiometricsEnabled(true);
      await svc.savePassphrase(passphrase, primaryChatId: chatA);
      await svc.lockDevice();

      expect(await svc.unlockVaultWithBiometrics(primaryChatId: chatA), isTrue);
      expect(await svc.isUnlockedForChat(chatA), isTrue);
      expect(await svc.isUnlockedForChat(chatB), isFalse);
    });
  });
}
