import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/services/index_db.dart';

void main() {
  late Directory tempDir;
  late IndexDb db;

  setUpAll(() {
    sqfliteFfiInit();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('televault_last_vault_');
    db = await IndexDb.open(
      databaseFactoryFfi,
      p.join(tempDir.path, 'account.db'),
    );
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('defaults to null and persists negative Telegram vault chat IDs',
      () async {
    expect(await db.getLastActiveVaultChatId(), isNull);

    await db.setLastActiveVaultChatId(-1001234567890);
    expect(await db.getLastActiveVaultChatId(), -1001234567890);

    await db.setLastActiveVaultChatId(-1009876543210);
    expect(await db.getLastActiveVaultChatId(), -1009876543210);
  });

  test('returns null when stored value is corrupted', () async {
    await db.close();
    final dbPath = p.join(tempDir.path, 'account.db');
    final rawDb = await databaseFactoryFfi.openDatabase(dbPath);
    await rawDb.insert(
      'kv',
      {'key': 'last_active_vault_chat_id', 'value': 'not-a-number'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await rawDb.close();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    expect(await db.getLastActiveVaultChatId(), isNull);
  });
}
