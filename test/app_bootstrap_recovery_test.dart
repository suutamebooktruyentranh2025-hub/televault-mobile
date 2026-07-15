import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/app_bootstrap.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/telegram/auth_service.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/services/telegram/td_db_key_store.dart';

class _FakeSessionClient {
  _FakeSessionClient(this.id, this.key);

  final int id;
  final String key;
}

class _FakeAuth {
  _FakeAuth(this.id);

  final int id;
}

void main() {
  late Directory tempDir;
  late Directory accountDir;
  late Directory tdDir;
  late File indexDbFile;
  late AppSecureStorage storage;
  late TdDbKeyStore keyStore;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('app_bootstrap_recovery_');
    accountDir = Directory(p.join(tempDir.path, 'accounts', 'default'))
      ..createSync(recursive: true);
    tdDir = Directory(p.join(accountDir.path, 'td'))..createSync(recursive: true);
    Directory(p.join(tdDir.path, 'files')).createSync(recursive: true);
    indexDbFile = File(p.join(accountDir.path, 'index.db'))
      ..writeAsStringSync('keep-me');
    storage = AppSecureStorage(supportDirectory: () async => tempDir);
    var seq = 0;
    keyStore = TdDbKeyStore(
      storage: storage,
      isDesktop: false,
      randomBytes: (len) => List<int>.filled(len, ++seq),
    );
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('happy path opens with stored key and returns recovered=false', () async {
    final initialKey = await keyStore.loadOrCreate(tdDir, accountId: 'default');
    final attempts = <String>[];
    final closed = <int>[];

    final result = await openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
      tdDir: tdDir,
      accountId: 'default',
      keyStore: keyStore,
      initialKey: initialKey,
      startClient: () async => _FakeSessionClient(attempts.length + 1, ''),
      createAuth: (client, key) => _FakeAuth(client.id),
      initAuth: (auth) async {
        attempts.add(initialKey);
      },
      shutdown: (client, auth) async {
        closed.add(client.id);
      },
    );

    expect(result.recovered, isFalse);
    expect(attempts, [initialKey]);
    expect(closed, isEmpty);
  });

  test('empty-key fallback succeeds non-destructively and marks DB unencrypted', () async {
    final initialKey = await keyStore.loadOrCreate(tdDir, accountId: 'default');
    final dbFile = File(p.join(tdDir.path, 'db.sqlite'))
      ..writeAsStringSync('existing-db');
    final usedKeys = <String>[];
    final closed = <int>[];
    var attempt = 0;

    final result = await openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
      tdDir: tdDir,
      accountId: 'default',
      keyStore: keyStore,
      initialKey: initialKey,
      startClient: () async => _FakeSessionClient(++attempt, ''),
      createAuth: (client, key) {
        usedKeys.add(key);
        return _FakeAuth(client.id);
      },
      initAuth: (auth) async {
        if (auth.id == 1) {
          throw TdWrongEncryptionKeyException(
            TdException(401, 'Wrong database encryption key'),
          );
        }
      },
      shutdown: (client, auth) async {
        closed.add(client.id);
      },
    );

    expect(result.recovered, isFalse);
    expect(usedKeys, [initialKey, '']);
    expect(closed, [1]);
    expect(dbFile.existsSync(), isTrue);
    expect(await keyStore.loadOrCreate(tdDir, accountId: 'default'), '');
  });

  test('unrecoverable key mismatch wipes only tdDir, rotates key, preserves index.db', () async {
    final initialKey = await keyStore.loadOrCreate(tdDir, accountId: 'default');
    final dbFile = File(p.join(tdDir.path, 'db.sqlite'))
      ..writeAsStringSync('corrupted');
    final otherTdFile = File(
      p.join(tempDir.path, 'accounts', 'other', 'td', 'db.sqlite'),
    )
      ..createSync(recursive: true)
      ..writeAsStringSync('other-account');
    final usedKeys = <String>[];
    final closed = <int>[];
    var attempt = 0;

    final result = await openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
      tdDir: tdDir,
      accountId: 'default',
      keyStore: keyStore,
      initialKey: initialKey,
      startClient: () async => _FakeSessionClient(++attempt, ''),
      createAuth: (client, key) {
        usedKeys.add(key);
        return _FakeAuth(client.id);
      },
      initAuth: (auth) async {
        if (auth.id <= 2) {
          throw TdWrongEncryptionKeyException(
            TdException(401, 'Wrong database encryption key'),
          );
        }
      },
      shutdown: (client, auth) async {
        closed.add(client.id);
      },
    );

    expect(result.recovered, isTrue);
    expect(closed, [1, 2]);
    expect(usedKeys, hasLength(3));
    expect(usedKeys[0], initialKey);
    expect(usedKeys[1], '');
    expect(usedKeys[2], isNot(initialKey));
    expect(usedKeys[2], isNotEmpty);
    expect(dbFile.existsSync(), isFalse);
    expect(Directory(p.join(tdDir.path, 'files')).existsSync(), isTrue);
    expect(indexDbFile.existsSync(), isTrue);
    expect(otherTdFile.existsSync(), isTrue);
    expect(await keyStore.loadOrCreate(tdDir, accountId: 'default'), usedKeys[2]);
  });

  test('desktop empty initial key mismatch skips duplicate empty fallback and wipes tdDir', () async {
    final desktopStore = TdDbKeyStore(storage: storage, isDesktop: true);
    File(p.join(tdDir.path, 'db.sqlite')).writeAsStringSync('encrypted-db');
    File(p.join(tdDir.path, 'db_key')).writeAsStringSync('stale');
    final usedKeys = <String>[];
    final closed = <int>[];
    var attempt = 0;

    final result = await openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
      tdDir: tdDir,
      accountId: 'default',
      keyStore: desktopStore,
      initialKey: '',
      startClient: () async => _FakeSessionClient(++attempt, ''),
      createAuth: (client, key) {
        usedKeys.add(key);
        return _FakeAuth(client.id);
      },
      initAuth: (auth) async {
        if (auth.id == 1) {
          throw TdWrongEncryptionKeyException(
            TdException(401, 'Wrong database encryption key'),
          );
        }
      },
      shutdown: (client, auth) async {
        closed.add(client.id);
      },
    );

    expect(result.recovered, isTrue);
    expect(usedKeys, ['', '']);
    expect(closed, [1]);
    expect(indexDbFile.existsSync(), isTrue);
  });

  test('non-encryption error shuts down client without wiping tdDir and rethrows', () async {
    final initialKey = await keyStore.loadOrCreate(tdDir, accountId: 'default');
    final dbFile = File(p.join(tdDir.path, 'db.sqlite'))
      ..writeAsStringSync('keep-me');
    final closed = <int>[];

    await expectLater(
      openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
        tdDir: tdDir,
        accountId: 'default',
        keyStore: keyStore,
        initialKey: initialKey,
        startClient: () async => _FakeSessionClient(1, ''),
        createAuth: (client, key) => _FakeAuth(client.id),
        initAuth: (auth) async => throw TimeoutException('boom'),
        shutdown: (client, auth) async => closed.add(client.id),
      ),
      throwsA(isA<TimeoutException>()),
    );

    expect(closed, [1]);
    expect(dbFile.existsSync(), isTrue);
  });

  test('recovery retry failure shuts down final client and rethrows', () async {
    final initialKey = await keyStore.loadOrCreate(tdDir, accountId: 'default');
    final closed = <int>[];
    var attempt = 0;

    await expectLater(
      openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
        tdDir: tdDir,
        accountId: 'default',
        keyStore: keyStore,
        initialKey: initialKey,
        startClient: () async => _FakeSessionClient(++attempt, ''),
        createAuth: (client, key) => _FakeAuth(client.id),
        initAuth: (auth) async {
          if (auth.id <= 2) {
            throw TdWrongEncryptionKeyException(
              TdException(401, 'Wrong database encryption key'),
            );
          }
          throw TdException(500, 'Disk full');
        },
        shutdown: (client, auth) async => closed.add(client.id),
      ),
      throwsA(isA<TdException>().having((e) => e.code, 'code', 500)),
    );

    expect(closed, [1, 2, 3]);
  });

  test('resetActiveTdSession wipes only active account tdDir and clears active key', () async {
    final otherDir = Directory(p.join(tempDir.path, 'accounts', 'acc-2', 'td'))
      ..createSync(recursive: true);
    final otherDb = File(p.join(otherDir.path, 'db.sqlite'))
      ..writeAsStringSync('keep-other');
    final defaultDb = File(p.join(tdDir.path, 'db.sqlite'))
      ..writeAsStringSync('wipe-default');
    File(p.join(tempDir.path, 'accounts.json')).writeAsStringSync(
      '{"activeId":"default","accounts":{"default":{"id":"default","name":"Default"},"acc-2":{"id":"acc-2","name":"Two"}}}',
    );
    await keyStore.loadOrCreate(tdDir, accountId: 'default');
    final otherKey = await keyStore.loadOrCreate(otherDir, accountId: 'acc-2');

    await resetActiveTdSession(
      supportDirectory: () async => tempDir,
      keyStore: keyStore,
    );

    expect(defaultDb.existsSync(), isFalse);
    expect(Directory(p.join(tdDir.path, 'files')).existsSync(), isTrue);
    expect(indexDbFile.existsSync(), isTrue);
    expect(otherDb.existsSync(), isTrue);
    expect(await storage.read('td_db_key'), isNull);
    expect(await storage.read('td_db_key_acc-2'), otherKey);
  });

  test('fallback client is shut down if keyStore.markUnencrypted throws', () async {
    final failingStore = _FailingMarkUnencryptedKeyStore(
      storage: storage,
      isDesktop: false,
    );
    final initialKey = await failingStore.loadOrCreate(tdDir, accountId: 'default');
    final closed = <int>[];
    var attempt = 0;

    await expectLater(
      openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
        tdDir: tdDir,
        accountId: 'default',
        keyStore: failingStore,
        initialKey: initialKey,
        startClient: () async => _FakeSessionClient(++attempt, ''),
        createAuth: (client, key) => _FakeAuth(client.id),
        initAuth: (auth) async {
          if (auth.id == 1) {
            throw TdWrongEncryptionKeyException(
              TdException(401, 'Wrong database encryption key'),
            );
          }
        },
        shutdown: (client, auth) async => closed.add(client.id),
      ),
      throwsA(isA<StateError>()),
    );

    expect(closed, [1, 2]);
  });

  test('resetAccountTdDirectory creates files dir when tdDir does not exist', () async {
    final missing = Directory(p.join(tempDir.path, 'accounts', 'new', 'td'));
    await resetAccountTdDirectory(missing);
    expect(Directory(p.join(missing.path, 'files')).existsSync(), isTrue);
  });

  test('in-process td.binlog lock error retries once with lock recovery without wiping tdDir', () async {
    final initialKey = await keyStore.loadOrCreate(tdDir, accountId: 'default');
    final dbFile = File(p.join(tdDir.path, 'db.sqlite'))
      ..writeAsStringSync('keep-me');
    final closed = <int>[];
    var normalStarts = 0;
    var lockRecoveryStarts = 0;
    var attempt = 0;

    final result = await openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
      tdDir: tdDir,
      accountId: 'default',
      keyStore: keyStore,
      initialKey: initialKey,
      startClient: () async {
        normalStarts++;
        return _FakeSessionClient(++attempt, '');
      },
      startClientAfterLockRecovery: () async {
        lockRecoveryStarts++;
        return _FakeSessionClient(++attempt, '');
      },
      createAuth: (client, key) => _FakeAuth(client.id),
      initAuth: (auth) async {
        if (auth.id == 1) {
          throw TdException(
            400,
            'Can\'t lock file "/data/data/com.televault.televault/files/accounts/default/td/td.binlog", because it is already in use by current program',
          );
        }
      },
      shutdown: (client, auth) async => closed.add(client.id),
    );

    expect(result.recovered, isFalse);
    expect(result.td.id, 2);
    expect(normalStarts, 1);
    expect(lockRecoveryStarts, 1);
    expect(closed, [1]);
    expect(dbFile.existsSync(), isTrue);
    expect(indexDbFile.existsSync(), isTrue);
  });

  test('repeated in-process td.binlog lock error shuts down both clients, preserves tdDir, and rethrows', () async {
    final initialKey = await keyStore.loadOrCreate(tdDir, accountId: 'default');
    final dbFile = File(p.join(tdDir.path, 'db.sqlite'))
      ..writeAsStringSync('keep-me');
    final closed = <int>[];
    var attempt = 0;

    await expectLater(
      openTdSessionWithRecovery<_FakeSessionClient, _FakeAuth>(
        tdDir: tdDir,
        accountId: 'default',
        keyStore: keyStore,
        initialKey: initialKey,
        startClient: () async => _FakeSessionClient(++attempt, ''),
        startClientAfterLockRecovery: () async =>
            _FakeSessionClient(++attempt, ''),
        createAuth: (client, key) => _FakeAuth(client.id),
        initAuth: (auth) async {
          throw TdException(
            400,
            'Can\'t lock file "/data/data/com.televault.televault/files/accounts/default/td/td.binlog", because it is already in use by current program',
          );
        },
        shutdown: (client, auth) async => closed.add(client.id),
      ),
      throwsA(isA<TdException>().having((e) => e.code, 'code', 400)),
    );

    expect(closed, [1, 2]);
    expect(dbFile.existsSync(), isTrue);
    expect(indexDbFile.existsSync(), isTrue);
  });
}

class _FailingMarkUnencryptedKeyStore extends TdDbKeyStore {
  _FailingMarkUnencryptedKeyStore({
    required super.storage,
    required super.isDesktop,
  });

  @override
  Future<void> markUnencrypted(
    Directory tdDir, {
    required String accountId,
  }) async {
    throw StateError('secure storage write failed');
  }
}
