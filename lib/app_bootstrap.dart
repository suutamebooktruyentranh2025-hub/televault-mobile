import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'services/account_manager.dart';
import 'services/index_db.dart';
import 'services/telegram/auth_service.dart';
import 'services/telegram/td_active_client_store.dart';
import 'services/telegram/td_client.dart';
import 'services/telegram/td_db_key_store.dart';

const _compileApiId = int.fromEnvironment('TG_API_ID');
const _compileApiHash = String.fromEnvironment('TG_API_HASH');

/// Dev fallback khi chưa có Supabase session (dart_defines.json).
({int apiId, String apiHash})? compileTimeTelegramCredentials() {
  if (_compileApiId == 0 || _compileApiHash.isEmpty) return null;
  return (apiId: _compileApiId, apiHash: _compileApiHash);
}

class Bootstrap {
  final TdClient td;
  final AuthService auth;
  final IndexDb db;
  final AccountManager accountManager;
  final DatabaseFactory dbFactory;
  final bool legacyTdApi;
  final bool recoveredFromEncryptionKeyMismatch;

  const Bootstrap(
    this.td,
    this.auth,
    this.db,
    this.accountManager,
    this.dbFactory, {
    this.legacyTdApi = true,
    this.recoveredFromEncryptionKeyMismatch = false,
  });
}

class TdSessionAttemptResult<TClient, TAuth> {
  final TClient td;
  final TAuth auth;
  final bool recovered;

  const TdSessionAttemptResult({
    required this.td,
    required this.auth,
    required this.recovered,
  });
}

Future<void> resetAccountTdDirectory(Directory tdDir) async {
  final failed = <String>[];
  if (await tdDir.exists()) {
    await for (final entity in tdDir.list(followLinks: false)) {
      try {
        await entity.delete(recursive: true);
      } catch (e) {
        if (entity.existsSync()) {
          failed.add('${entity.path}: $e');
        }
      }
    }
  }
  if (failed.isNotEmpty) {
    throw FileSystemException(
      'Failed to clear TDLib directory: ${failed.join('; ')}',
      tdDir.path,
    );
  }
  await Directory(p.join(tdDir.path, 'files')).create(recursive: true);
}

Future<void> resetActiveTdSession({
  Future<Directory> Function()? supportDirectory,
  TdDbKeyStore? keyStore,
}) async {
  final support = await (supportDirectory ?? getApplicationSupportDirectory)();
  final accountManager = AccountManager(support.path);
  final activeId = accountManager.activeAccountId ?? 'default';
  final tdDir = Directory(p.join(support.path, 'accounts', activeId, 'td'));
  await resetAccountTdDirectory(tdDir);
  await (keyStore ?? TdDbKeyStore()).clearKey(tdDir, accountId: activeId);
}

Future<TdSessionAttemptResult<TClient, TAuth>>
    openTdSessionWithRecovery<TClient, TAuth>({
  required Directory tdDir,
  required String accountId,
  required TdDbKeyStore keyStore,
  required String initialKey,
  required Future<TClient> Function() startClient,
  Future<TClient> Function()? startClientAfterLockRecovery,
  required TAuth Function(TClient td, String key) createAuth,
  required Future<void> Function(TAuth auth) initAuth,
  required Future<void> Function(TClient td, TAuth? auth) shutdown,
}) async {
  Future<TdSessionAttemptResult<TClient, TAuth>> openOnce(
    String key, {
    required bool recovered,
    required Future<TClient> Function() start,
  }) async {
    final client = await start();
    TAuth? auth;
    try {
      final createdAuth = createAuth(client, key);
      auth = createdAuth;
      await initAuth(createdAuth);
      return TdSessionAttemptResult(
        td: client,
        auth: createdAuth,
        recovered: recovered,
      );
    } catch (_) {
      await shutdown(client, auth);
      rethrow;
    }
  }

  Future<TdSessionAttemptResult<TClient, TAuth>> tryOpen(
    String key, {
    required bool recovered,
  }) async {
    try {
      return await openOnce(key, recovered: recovered, start: startClient);
    } catch (e) {
      if (!isTdBinlogInProcessLockError(e)) rethrow;
      return openOnce(
        key,
        recovered: recovered,
        start: startClientAfterLockRecovery ?? startClient,
      );
    }
  }

  try {
    return await tryOpen(initialKey, recovered: false);
  } on TdWrongEncryptionKeyException {
    if (initialKey.isNotEmpty) {
      try {
        final fallback = await tryOpen('', recovered: false);
        try {
          await keyStore.markUnencrypted(tdDir, accountId: accountId);
        } catch (_) {
          await shutdown(fallback.td, fallback.auth);
          rethrow;
        }
        return fallback;
      } on TdWrongEncryptionKeyException {
        // Proceed to local TDLib directory reset & key rotation below.
      }
    }

    await resetAccountTdDirectory(tdDir);
    final freshKey = await keyStore.rotateKey(tdDir, accountId: accountId);
    return tryOpen(freshKey, recovered: true);
  }
}

/// Gracefully shuts down TDLib, waiting for `authorizationStateClosed` before
/// closing the Dart isolate so native SQLite/binlog locks flush cleanly.
Future<void> shutdownTd(TdClient td, AuthService? auth) async {
  try {
    await auth?.dispose();
  } catch (_) {}

  final closedFuture = td.updates
      .firstWhere(
        (u) =>
            u['@type'] == 'updateAuthorizationState' &&
            (u['authorization_state'] as Map<String, dynamic>?)?['@type'] ==
                'authorizationStateClosed',
      )
      .timeout(const Duration(seconds: 2))
      .then<void>((_) {}, onError: (_) {});

  final sendFuture = td
      .send({'@type': 'close'})
      .timeout(const Duration(seconds: 2))
      .then<void>((_) {}, onError: (_) {});

  await Future.any<void>([closedFuture, sendFuture]);
  await closedFuture;
  try {
    await td.close();
  } catch (_) {}
}

Future<Bootstrap> bootstrap({
  required int apiId,
  required String apiHash,
}) async {
  if (apiId == 0 || apiHash.isEmpty) {
    throw StateError('Thiếu TG_API_ID/TG_API_HASH');
  }

  final support = await getApplicationSupportDirectory();
  final accountManager = AccountManager(support.path);

  if (accountManager.activeAccountId == null) {
    accountManager.addOrUpdateAccount('default', name: 'Default Account');
  }

  final activeId = accountManager.activeAccountId!;
  final accountDir = p.join(support.path, 'accounts', activeId);
  final tdDir = Directory(p.join(accountDir, 'td'))..createSync(recursive: true);
  final filesDir = Directory(p.join(tdDir.path, 'files'))
    ..createSync(recursive: true);

  final keyStore = TdDbKeyStore();
  final initialKey = await keyStore.loadOrCreate(tdDir, accountId: activeId);
  final activeClientsFilePath = p.join(support.path, '.td_active_clients.json');

  final session = await openTdSessionWithRecovery<TdClient, AuthService>(
    tdDir: tdDir,
    accountId: activeId,
    keyStore: keyStore,
    initialKey: initialKey,
    startClient: () =>
        TdClient.start(activeClientsFilePath: activeClientsFilePath),
    startClientAfterLockRecovery: () => TdClient.start(
      activeClientsFilePath: activeClientsFilePath,
      probePriorClientIds: true,
    ),
    createAuth: (td, key) => AuthService(
      td,
      apiId: apiId,
      apiHash: apiHash,
      databaseDirectory: tdDir.path,
      filesDirectory: filesDir.path,
      databaseEncryptionKey: key,
      legacySetTdlibParameters: td.legacySetTdlibParameters,
    ),
    initAuth: (auth) => auth.init(),
    shutdown: shutdownTd,
  );

  final DatabaseFactory factory;
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    factory = databaseFactoryFfi;
  } else {
    factory = databaseFactory;
  }

  final IndexDb db;
  try {
    db = await IndexDb.open(factory, p.join(accountDir, 'index.db'));
  } catch (_) {
    await shutdownTd(session.td, session.auth);
    rethrow;
  }

  return Bootstrap(
    session.td,
    session.auth,
    db,
    accountManager,
    factory,
    legacyTdApi: session.td.legacySetTdlibParameters,
    recoveredFromEncryptionKeyMismatch: session.recovered,
  );
}
