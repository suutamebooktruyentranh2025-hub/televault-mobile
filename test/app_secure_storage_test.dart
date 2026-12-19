import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/app_secure_storage.dart';

class _FakeFlutterSecureStorage extends Fake implements FlutterSecureStorage {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      values[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    values.remove(key);
  }
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('app_secure_storage_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('AppSecureStorage.shouldUseFileStore', () {
    test('uses file store on non-macOS (Linux CI / Windows) when supportDirectory is injected', () {
      expect(
        AppSecureStorage.shouldUseFileStore(
          isMacOS: false,
          hasCustomSecureStorage: false,
          hasCustomSupportDirectory: true,
        ),
        isTrue,
      );
    });

    test('uses FlutterSecureStorage by default on Android/iOS/Linux prod without overrides', () {
      expect(
        AppSecureStorage.shouldUseFileStore(
          isMacOS: false,
          hasCustomSecureStorage: false,
          hasCustomSupportDirectory: false,
        ),
        isFalse,
      );
    });

    test('uses file store by default on macOS prod', () {
      expect(
        AppSecureStorage.shouldUseFileStore(
          isMacOS: true,
          hasCustomSecureStorage: false,
          hasCustomSupportDirectory: false,
        ),
        isTrue,
      );
    });

    test('honors injected secureStorage even on macOS unless useFileStore is true', () {
      expect(
        AppSecureStorage.shouldUseFileStore(
          isMacOS: true,
          hasCustomSecureStorage: true,
          hasCustomSupportDirectory: false,
        ),
        isFalse,
      );
      expect(
        AppSecureStorage.shouldUseFileStore(
          isMacOS: false,
          hasCustomSecureStorage: true,
          hasCustomSupportDirectory: true,
        ),
        isFalse,
      );
    });

    test('honors explicit useFileStore override', () {
      expect(
        AppSecureStorage.shouldUseFileStore(
          isMacOS: false,
          hasCustomSecureStorage: true,
          hasCustomSupportDirectory: false,
          useFileStore: true,
        ),
        isTrue,
      );
      expect(
        AppSecureStorage.shouldUseFileStore(
          isMacOS: true,
          hasCustomSecureStorage: false,
          hasCustomSupportDirectory: true,
          useFileStore: false,
        ),
        isFalse,
      );
    });
  });

  group('AppSecureStorage operations', () {
    test('file store roundtrips read/write/delete and sanitizes key names', () async {
      final storage = AppSecureStorage(
        supportDirectory: () async => tempDir,
        useFileStore: true,
      );

      expect(storage.usesFileStore, isTrue);
      expect(await storage.read('td_db_key/acc:1'), isNull);

      await storage.write('td_db_key/acc:1', 'secret-value');
      expect(await storage.read('td_db_key/acc:1'), 'secret-value');

      await storage.delete('td_db_key/acc:1');
      expect(await storage.read('td_db_key/acc:1'), isNull);
    });

    test('delegates to injected FlutterSecureStorage on any OS', () async {
      final fake = _FakeFlutterSecureStorage();
      final storage = AppSecureStorage(secureStorage: fake);

      expect(storage.usesFileStore, isFalse);
      await storage.write('k1', 'v1');
      expect(fake.values['k1'], 'v1');
      expect(await storage.read('k1'), 'v1');

      await storage.delete('k1');
      expect(fake.values.containsKey('k1'), isFalse);
      expect(await storage.read('k1'), isNull);
    });
  });
}
