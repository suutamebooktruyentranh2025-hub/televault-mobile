import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/app_bootstrap.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/telegram/auth_service.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/services/telegram/telegram_api_credentials_store.dart';
import 'package:televault/services/transfer_service.dart';

void main() {
  late Directory tempDir;
  late TelegramApiCredentialsStore store;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('session_provider_test_');
    store = TelegramApiCredentialsStore(
      storage: AppSecureStorage(supportDirectory: () async => tempDir),
    );
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('start enters telegramApiSetup when no stored credentials exist', () async {
    final sp = SessionProvider(credentialsStore: store);
    await sp.start();
    expect(sp.phase, SessionPhase.telegramApiSetup);
    expect(sp.hasBoot, isFalse);
    sp.dispose();
  });

  test('submitTelegramApiCredentials validates invalid credentials', () async {
    final sp = SessionProvider(credentialsStore: store);
    await sp.submitTelegramApiCredentials(apiId: 0, apiHash: '');
    expect(sp.telegramApiError, 'telegram_api_invalid');
    sp.dispose();
  });

  test('signOutAll before boot initialized safely clears creds, resets queue, and returns to setup', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    final sp = SessionProvider(credentialsStore: store);
    sp.queue.restorePaused(
      TransferTask(
        id: 'stale',
        kind: TransferKind.upload,
        label: 'stale.bin',
        run: (_) async {},
      ),
    );
    expect(sp.queue.tasks, hasLength(1));

    await sp.signOutAll();
    expect(sp.phase, SessionPhase.telegramApiSetup);
    expect(await store.load(), isNull);
    expect(sp.queue.tasks, isEmpty);
    sp.dispose();
  });

  test('switchAccount before boot initialized is a safe no-op', () async {
    final sp = SessionProvider(credentialsStore: store);
    await sp.switchAccount('nonexistent');
    expect(sp.hasBoot, isFalse);
    sp.dispose();
  });

  test('start classifies TdWrongEncryptionKeyException into bootErrorIsEncryptionKey', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    final sp = SessionProvider(
      credentialsStore: store,
      bootstrapper: ({required int apiId, required String apiHash}) async {
        throw TdWrongEncryptionKeyException(
          TdException(401, 'Wrong database encryption key'),
        );
      },
    );

    await sp.start();
    expect(sp.phase, SessionPhase.auth);
    expect(sp.bootError, contains('Wrong database encryption key'));
    expect(sp.bootErrorIsEncryptionKey, isTrue);
    sp.dispose();
  });

  test('retryStart clears bootError and retries bootstrap', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    var attempts = 0;
    final sp = SessionProvider(
      credentialsStore: store,
      bootstrapper: ({required int apiId, required String apiHash}) async {
        attempts++;
        if (attempts == 1) {
          throw TdWrongEncryptionKeyException(
            TdException(401, 'Wrong database encryption key'),
          );
        }
        throw StateError('second failure');
      },
    );

    await sp.start();
    expect(sp.bootErrorIsEncryptionKey, isTrue);

    await sp.retryStart();
    expect(attempts, 2);
    expect(sp.bootError, contains('second failure'));
    expect(sp.bootErrorIsEncryptionKey, isFalse);
    expect(sp.phase, SessionPhase.auth);
    sp.dispose();
  });

  test('resetLocalTdSessionAndRetry calls reset callback and handles reset error cleanly', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    var resetCalls = 0;
    var bootCalls = 0;
    final sp = SessionProvider(
      credentialsStore: store,
      resetTdSession: () async {
        resetCalls++;
        if (resetCalls == 2) throw StateError('reset failed');
      },
      bootstrapper: ({required int apiId, required String apiHash}) async {
        bootCalls++;
        throw TdWrongEncryptionKeyException(
          TdException(401, 'Wrong database encryption key'),
        );
      },
    );

    await sp.start();
    await sp.resetLocalTdSessionAndRetry();
    expect(resetCalls, 1);
    expect(bootCalls, 2);
    expect(sp.phase, SessionPhase.auth);
    expect(sp.bootErrorIsEncryptionKey, isTrue);

    await sp.resetLocalTdSessionAndRetry();
    expect(resetCalls, 2);
    expect(bootCalls, 2);
    expect(sp.phase, SessionPhase.auth);
    expect(sp.bootError, contains('reset failed'));
    expect(sp.bootErrorIsEncryptionKey, isFalse);
    sp.dispose();
  });

  test('signOutTelegram catches bootstrap errors cleanly into bootError', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    final sp = SessionProvider(
      credentialsStore: store,
      bootstrapper: ({required int apiId, required String apiHash}) async {
        throw TdWrongEncryptionKeyException(
          TdException(401, 'Wrong database encryption key'),
        );
      },
    );

    await sp.signOutTelegram();
    expect(sp.phase, SessionPhase.auth);
    expect(sp.bootErrorIsEncryptionKey, isTrue);
    sp.dispose();
  });

  test('submitTelegramApiCredentials routes encryption key error to bootError card', () async {
    final sp = SessionProvider(
      credentialsStore: store,
      bootstrapper: ({required int apiId, required String apiHash}) async {
        throw TdWrongEncryptionKeyException(
          TdException(401, 'Wrong database encryption key'),
        );
      },
    );

    await sp.submitTelegramApiCredentials(apiId: 123, apiHash: 'hash');
    expect(sp.phase, SessionPhase.auth);
    expect(sp.bootErrorIsEncryptionKey, isTrue);
    expect(sp.telegramApiError, isNull);
    sp.dispose();
  });

  test('authNoticeKey is exposed after recovered bootstrap and cleared on signOutAll', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    final sp = SessionProvider(
      credentialsStore: store,
      bootstrapper: ({required int apiId, required String apiHash}) async {
        throw StateError('placeholder');
      },
    );
    sp.authNoticeKey = 'tdlib_session_recovered_notice';
    expect(sp.authNoticeKey, 'tdlib_session_recovered_notice');

    await sp.signOutAll();
    expect(sp.authNoticeKey, isNull);
    expect(sp.bootErrorIsEncryptionKey, isFalse);
    sp.dispose();
  });

  test('concurrent boot transitions are ignored while bootstrap is in flight', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    final gate = Completer<Bootstrap>();
    var bootCalls = 0;
    final sp = SessionProvider(
      credentialsStore: store,
      bootstrapper: ({required int apiId, required String apiHash}) {
        bootCalls++;
        return gate.future;
      },
    );

    final first = sp.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await sp.retryStart();
    await sp.resetLocalTdSessionAndRetry();
    await sp.submitTelegramApiCredentials(apiId: 456, apiHash: 'other');
    expect(bootCalls, 1);

    gate.completeError(TdException(401, 'Wrong password'));
    await first;
    expect(sp.bootErrorIsEncryptionKey, isTrue);
    sp.dispose();
  });

  test('signOutAll cancels an in-flight bootstrap and stays on telegramApiSetup', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    final gate = Completer<Bootstrap>();
    final sp = SessionProvider(
      credentialsStore: store,
      bootstrapper: ({required int apiId, required String apiHash}) => gate.future,
    );

    final first = sp.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await sp.signOutAll();
    gate.completeError(StateError('late failure'));
    await first;

    expect(sp.phase, SessionPhase.telegramApiSetup);
    expect(sp.bootError, isNull);
    sp.dispose();
  });

  test('signOutTelegram clears stale bootError and authNoticeKey before re-bootstrapping', () async {
    await store.save(apiId: 123, apiHash: 'hash');
    final sp = SessionProvider(
      credentialsStore: store,
      bootstrapper: ({required int apiId, required String apiHash}) async {
        throw StateError('fail');
      },
    );

    sp.bootError = 'stale';
    sp.bootErrorIsEncryptionKey = true;
    sp.authNoticeKey = 'tdlib_session_recovered_notice';

    await store.clear();
    await sp.signOutTelegram();
    expect(sp.phase, SessionPhase.telegramApiSetup);
    expect(sp.bootError, isNull);
    expect(sp.bootErrorIsEncryptionKey, isFalse);
    expect(sp.authNoticeKey, isNull);
    sp.dispose();
  });
}
