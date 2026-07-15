import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/telegram/telegram_api_credentials_store.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('televault_secure_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('save and load', () async {
    final storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
    );
    final store = TelegramApiCredentialsStore(storage: storage);
    await store.save(apiId: 12345, apiHash: 'abcd');
    final creds = await store.load();
    expect(creds?.apiId, 12345);
    expect(creds?.apiHash, 'abcd');
  });

  test('clear', () async {
    final storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
    );
    final store = TelegramApiCredentialsStore(storage: storage);
    await store.save(apiId: 1, apiHash: 'a');
    await store.clear();
    expect(await store.load(), isNull);
  });

  test('load returns null for invalid payload', () async {
    final storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
    );
    final secretsDir = Directory(p.join(tempDir.path, 'secure_storage'))
      ..createSync(recursive: true);
    File(p.join(secretsDir.path, 'televault_tg_api_local.dat')).writeAsStringSync('{not json');

    final store = TelegramApiCredentialsStore(storage: storage);
    expect(await store.load(), isNull);
  });
}
