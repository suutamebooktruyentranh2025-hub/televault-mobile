import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/telegram/td_db_key_store.dart';

void main() {
  late Directory tempDir;
  late Directory tdDir;
  late AppSecureStorage storage;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('td_db_key_store_test_');
    tdDir = Directory(p.join(tempDir.path, 'accounts', 'default', 'td'))
      ..createSync(recursive: true);
    storage = AppSecureStorage(supportDirectory: () async => tempDir);
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('mobile generates and persists a 32-byte base64 key under td_db_key for default account', () async {
    var seed = 1;
    final store = TdDbKeyStore(
      storage: storage,
      isDesktop: false,
      randomBytes: (len) => List<int>.generate(len, (i) => (seed * 10 + i) % 256),
    );

    final first = await store.loadOrCreate(tdDir, accountId: 'default');
    expect(base64Decode(first), hasLength(32));
    expect(await storage.read('td_db_key'), first);

    seed = 99;
    final second = await store.loadOrCreate(tdDir, accountId: 'default');
    expect(second, first);
  });

  test('mobile isolates keys per account and leaves other accounts untouched on rotate/clear', () async {
    var call = 0;
    final store = TdDbKeyStore(
      storage: storage,
      isDesktop: false,
      randomBytes: (len) {
        final fill = ++call;
        return List<int>.filled(len, fill);
      },
    );

    final defaultKey = await store.loadOrCreate(tdDir, accountId: 'default');
    final otherTdDir = Directory(p.join(tempDir.path, 'accounts', 'acc-2', 'td'))
      ..createSync(recursive: true);
    final otherKey = await store.loadOrCreate(otherTdDir, accountId: 'acc-2');

    expect(TdDbKeyStore.storageKeyForAccount('default'), 'td_db_key');
    expect(TdDbKeyStore.storageKeyForAccount('acc-2'), 'td_db_key_acc-2');
    expect(otherKey, isNot(defaultKey));

    final rotated = await store.rotateKey(otherTdDir, accountId: 'acc-2');
    expect(rotated, isNot(otherKey));
    expect(await store.loadOrCreate(tdDir, accountId: 'default'), defaultKey);
    expect(await store.loadOrCreate(otherTdDir, accountId: 'acc-2'), rotated);

    await store.clearKey(otherTdDir, accountId: 'acc-2');
    expect(await storage.read('td_db_key_acc-2'), isNull);
    expect(await store.loadOrCreate(tdDir, accountId: 'default'), defaultKey);
  });

  test('mobile markUnencrypted stores sentinel so loadOrCreate returns empty key without regenerating', () async {
    final store = TdDbKeyStore(
      storage: storage,
      isDesktop: false,
      randomBytes: (len) => List<int>.filled(len, 42),
    );

    await store.markUnencrypted(tdDir, accountId: 'default');
    expect(await storage.read('td_db_key'), TdDbKeyStore.emptyKeySentinel);
    expect(await store.loadOrCreate(tdDir, accountId: 'default'), '');
  });

  test('mobile loadOrCreate recovers from PlatformException on read by generating a fresh key', () async {
    final store = TdDbKeyStore(
      storage: storage,
      isDesktop: false,
      randomBytes: (len) => List<int>.filled(len, 7),
      readKey: (_) async {
        throw PlatformException(code: 'decrypt_failed', message: 'bad padding');
      },
    );

    final key = await store.loadOrCreate(tdDir, accountId: 'default');
    expect(key, base64Encode(List<int>.filled(32, 7)));
    expect(await storage.read('td_db_key'), key);
  });

  test('desktop removes stale db_key on fresh dir and returns empty key', () async {
    final keyFile = File(p.join(tdDir.path, 'db_key'))..writeAsStringSync('stale-key');
    final store = TdDbKeyStore(storage: storage, isDesktop: true);

    final key = await store.loadOrCreate(tdDir, accountId: 'default');
    expect(key, '');
    expect(keyFile.existsSync(), isFalse);
  });

  test('desktop returns empty key for existing DB without db_key', () async {
    File(p.join(tdDir.path, 'db.sqlite')).writeAsStringSync('stub');
    final store = TdDbKeyStore(storage: storage, isDesktop: true);

    expect(await store.loadOrCreate(tdDir, accountId: 'default'), '');
  });

  test('desktop migrates 64-char hex db_key to base64 and clears file on markUnencrypted/rotateKey', () async {
    File(p.join(tdDir.path, 'td.binlog')).writeAsStringSync('stub');
    final hex = List<int>.generate(32, (i) => i)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final expectedB64 = base64Encode(List<int>.generate(32, (i) => i));
    final keyFile = File(p.join(tdDir.path, 'db_key'))..writeAsStringSync(hex);
    final store = TdDbKeyStore(storage: storage, isDesktop: true);

    final migrated = await store.loadOrCreate(tdDir, accountId: 'default');
    expect(migrated, expectedB64);
    expect(keyFile.readAsStringSync(), expectedB64);

    await store.markUnencrypted(tdDir, accountId: 'default');
    expect(keyFile.existsSync(), isFalse);

    keyFile.writeAsStringSync('another');
    expect(await store.rotateKey(tdDir, accountId: 'default'), '');
    expect(keyFile.existsSync(), isFalse);
  });

  test('hasExistingTdDb checks top-level DB files only and ignores files/ subdir', () {
    final missingDir = Directory(p.join(tempDir.path, 'does_not_exist'));
    expect(TdDbKeyStore.hasExistingTdDb(missingDir), isFalse);
    expect(TdDbKeyStore.hasExistingTdDb(tdDir), isFalse);

    final filesDir = Directory(p.join(tdDir.path, 'files'))
      ..createSync(recursive: true);
    File(p.join(filesDir.path, 'td.pdf')).writeAsStringSync('downloaded');
    File(p.join(filesDir.path, 'app.binlog')).writeAsStringSync('downloaded');
    File(p.join(tdDir.path, 'db_key')).writeAsStringSync('abc');
    expect(TdDbKeyStore.hasExistingTdDb(tdDir), isFalse);

    final binlog = File(p.join(tdDir.path, 'session.binlog'))..createSync();
    expect(TdDbKeyStore.hasExistingTdDb(tdDir), isTrue);
    binlog.deleteSync();

    final dbSqlite = File(p.join(tdDir.path, 'db.sqlite'))..createSync();
    expect(TdDbKeyStore.hasExistingTdDb(tdDir), isTrue);
    dbSqlite.deleteSync();

    final tdSqlite = File(p.join(tdDir.path, 'td.sqlite'))..createSync();
    expect(TdDbKeyStore.hasExistingTdDb(tdDir), isTrue);
    tdSqlite.deleteSync();

    File(p.join(tdDir.path, 'td.binlog')).createSync();
    expect(TdDbKeyStore.hasExistingTdDb(tdDir), isTrue);
  });
}
