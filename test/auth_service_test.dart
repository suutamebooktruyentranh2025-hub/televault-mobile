import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/telegram/auth_service.dart';
import 'package:televault/services/telegram/td_client.dart';

class FakeTd implements TdSender {
  FakeTd({this.replayBuffer = false});

  final bool replayBuffer;
  final sent = <Map<String, dynamic>>[];
  final _buffer = <Map<String, dynamic>>[];
  late final StreamController<Map<String, dynamic>> updateCtrl =
      StreamController<Map<String, dynamic>>.broadcast(
    onListen: () {
      if (!replayBuffer) return;
      for (final u in _buffer) {
        if (!updateCtrl.isClosed) updateCtrl.add(u);
      }
    },
  );
  Future<Map<String, dynamic>> Function(Map<String, dynamic> request)? onSend;

  void emitUpdate(Map<String, dynamic> u) {
    if (replayBuffer) _buffer.add(u);
    if (!updateCtrl.isClosed) updateCtrl.add(u);
  }

  @override
  Stream<Map<String, dynamic>> get updates => updateCtrl.stream;

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) async {
    sent.add(request);
    if (onSend != null) return onSend!(request);
    if (request['@type'] == 'setTdlibParameters') {
      scheduleMicrotask(() => emitUpdate({
            '@type': 'updateAuthorizationState',
            'authorization_state': {'@type': 'authorizationStateWaitEncryptionKey'},
          }));
    }
    if (request['@type'] == 'checkDatabaseEncryptionKey') {
      scheduleMicrotask(() => emitUpdate({
            '@type': 'updateAuthorizationState',
            'authorization_state': {'@type': 'authorizationStateWaitPhoneNumber'},
          }));
    }
    return {'@type': 'ok'};
  }
}

void main() {
  late FakeTd td;
  late AuthService auth;

  setUp(() {
    td = FakeTd();
    auth = AuthService(
      td,
      apiId: 1,
      apiHash: 'h',
      databaseDirectory: '/tmp/td',
      filesDirectory: '/tmp/td/files',
      databaseEncryptionKey: 'aGVsbG8=',
    );
  });

  tearDown(() async {
    await auth.dispose();
    await td.updateCtrl.close();
  });

  test('init sends setTdlibParameters first then checkDatabaseEncryptionKey', () async {
    await auth.init();
    expect(td.sent[0]['@type'], 'setTdlibParameters');
    expect(td.sent[0]['parameters'], isNotNull);
    expect(td.sent[1]['@type'], 'checkDatabaseEncryptionKey');
    expect(auth.current, AuthState.waitPhone);
  });

  test('init does not emit duplicate auth state when TdSender replays buffer on listen', () async {
    final replayTd = FakeTd(replayBuffer: true);
    final localAuth = AuthService(
      replayTd,
      apiId: 1,
      apiHash: 'h',
      databaseDirectory: '/tmp/td',
      filesDirectory: '/tmp/td/files',
      databaseEncryptionKey: '',
      legacySetTdlibParameters: false,
    );
    final emitted = <AuthState>[];
    final sub = localAuth.states.listen(emitted.add);

    replayTd.onSend = (req) async {
      if (req['@type'] == 'setTdlibParameters') {
        scheduleMicrotask(() => replayTd.emitUpdate({
              '@type': 'updateAuthorizationState',
              'authorization_state': {
                '@type': 'authorizationStateWaitPhoneNumber',
              },
            }));
      }
      return {'@type': 'ok'};
    };

    await localAuth.init();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(emitted, [AuthState.waitPhone]);

    await sub.cancel();
    await localAuth.dispose();
    await replayTd.updateCtrl.close();
  });

  test('submitPhone sends after init', () async {
    await auth.init();
    await auth.submitPhone('+84900000001');
    expect(td.sent.last['@type'], 'setAuthenticationPhoneNumber');
  });

  test('modern TDLib setTdlibParameters 401 throws TdWrongEncryptionKeyException and cancels waiter', () async {
    final unhandledErrors = <Object>[];
    final localTd = FakeTd()
      ..onSend = (req) async {
        if (req['@type'] == 'setTdlibParameters') {
          throw TdException(401, 'Wrong database encryption key');
        }
        return {'@type': 'ok'};
      };
    final localAuth = AuthService(
      localTd,
      apiId: 1,
      apiHash: 'h',
      databaseDirectory: '/tmp/td',
      filesDirectory: '/tmp/td/files',
      databaseEncryptionKey: 'badkey==',
      legacySetTdlibParameters: false,
      authStateTimeout: const Duration(milliseconds: 40),
    );

    await runZonedGuarded(() async {
      await expectLater(
        localAuth.init(),
        throwsA(isA<TdWrongEncryptionKeyException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }, (error, _) {
      unhandledErrors.add(error);
    });

    expect(unhandledErrors, isEmpty);
    await localAuth.dispose();
    await localTd.updateCtrl.close();
  });

  test('legacy TDLib checkDatabaseEncryptionKey 401 throws TdWrongEncryptionKeyException and cancels waiter', () async {
    final unhandledErrors = <Object>[];
    final localTd = FakeTd();
    localTd.onSend = (req) async {
      if (req['@type'] == 'setTdlibParameters') {
        scheduleMicrotask(() => localTd.emitUpdate({
              '@type': 'updateAuthorizationState',
              'authorization_state': {
                '@type': 'authorizationStateWaitEncryptionKey',
              },
            }));
        return {'@type': 'ok'};
      }
      if (req['@type'] == 'checkDatabaseEncryptionKey') {
        throw TdException(401, 'Wrong password');
      }
      return {'@type': 'ok'};
    };
    final localAuth = AuthService(
      localTd,
      apiId: 1,
      apiHash: 'h',
      databaseDirectory: '/tmp/td',
      filesDirectory: '/tmp/td/files',
      databaseEncryptionKey: 'badkey==',
      legacySetTdlibParameters: true,
      authStateTimeout: const Duration(milliseconds: 40),
    );

    await runZonedGuarded(() async {
      await expectLater(
        localAuth.init(),
        throwsA(isA<TdWrongEncryptionKeyException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }, (error, _) {
      unhandledErrors.add(error);
    });

    expect(unhandledErrors, isEmpty);
    await localAuth.dispose();
    await localTd.updateCtrl.close();
  });

  test('setTdlibParameters 400 database lock error is not swallowed', () async {
    final localTd = FakeTd()
      ..onSend = (req) async {
        if (req['@type'] == 'setTdlibParameters') {
          throw TdException(400, "Can't lock file \"/tmp/td/td.binlog\"");
        }
        return {'@type': 'ok'};
      };
    final localAuth = AuthService(
      localTd,
      apiId: 1,
      apiHash: 'h',
      databaseDirectory: '/tmp/td',
      filesDirectory: '/tmp/td/files',
      databaseEncryptionKey: '',
      legacySetTdlibParameters: false,
      authStateTimeout: const Duration(milliseconds: 40),
    );

    await expectLater(
      localAuth.init(),
      throwsA(isA<TdException>().having((e) => e.code, 'code', 400)),
    );
    await localAuth.dispose();
    await localTd.updateCtrl.close();
  });

  test('non-401 setTdlibParameters error rethrows TdException and cancels waiter', () async {
    final unhandledErrors = <Object>[];
    final localTd = FakeTd()
      ..onSend = (req) async {
        if (req['@type'] == 'setTdlibParameters') {
          throw TdException(500, 'Internal error');
        }
        return {'@type': 'ok'};
      };
    final localAuth = AuthService(
      localTd,
      apiId: 1,
      apiHash: 'h',
      databaseDirectory: '/tmp/td',
      filesDirectory: '/tmp/td/files',
      databaseEncryptionKey: '',
      legacySetTdlibParameters: false,
      authStateTimeout: const Duration(milliseconds: 40),
    );

    await runZonedGuarded(() async {
      await expectLater(
        localAuth.init(),
        throwsA(isA<TdException>().having((e) => e.code, 'code', 500)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }, (error, _) {
      unhandledErrors.add(error);
    });

    expect(unhandledErrors, isEmpty);
    await localAuth.dispose();
    await localTd.updateCtrl.close();
  });

  test('dispose during pending init resolves initFuture promptly without hanging or unhandled errors', () async {
    final unhandledErrors = <Object>[];
    final localTd = FakeTd()
      ..onSend = (req) async => {'@type': 'ok'};
    final localAuth = AuthService(
      localTd,
      apiId: 1,
      apiHash: 'h',
      databaseDirectory: '/tmp/td',
      filesDirectory: '/tmp/td/files',
      databaseEncryptionKey: '',
      legacySetTdlibParameters: false,
      authStateTimeout: const Duration(seconds: 10),
    );

    await runZonedGuarded(() async {
      final initFuture = localAuth.init();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await localAuth.dispose();
      await initFuture.timeout(const Duration(seconds: 1));
    }, (error, _) {
      unhandledErrors.add(error);
    });

    expect(unhandledErrors, isEmpty);
    await localTd.updateCtrl.close();
  });

  test('updates stream closing during init rejects promptly instead of waiting for timeout', () async {
    final localTd = FakeTd()..onSend = (req) async => {'@type': 'ok'};
    final localAuth = AuthService(
      localTd,
      apiId: 1,
      apiHash: 'h',
      databaseDirectory: '/tmp/td',
      filesDirectory: '/tmp/td/files',
      databaseEncryptionKey: '',
      legacySetTdlibParameters: false,
      authStateTimeout: const Duration(seconds: 10),
    );

    final initFuture = localAuth.init();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await localTd.updateCtrl.close();

    await expectLater(
      initFuture.timeout(const Duration(seconds: 1)),
      throwsA(isA<StateError>()),
    );
    await localAuth.dispose();
  });

  test('TdWrongEncryptionKeyException.matches avoids false positives and matches encryption errors', () {
    expect(
      TdWrongEncryptionKeyException.matches(
        TdException(401, 'Wrong database encryption key'),
      ),
      isTrue,
    );
    expect(
      TdWrongEncryptionKeyException.matches(TdException(401, 'Wrong password')),
      isTrue,
    );
    expect(
      TdWrongEncryptionKeyException.matches(
        TdException(401, 'Database is encrypted'),
      ),
      isTrue,
    );
    expect(
      TdWrongEncryptionKeyException.matches(
        TdException(500, 'Wrong database encryption key'),
      ),
      isTrue,
    );
    expect(
      TdWrongEncryptionKeyException.matches(TdException(401, '')),
      isFalse,
    );
    expect(
      TdWrongEncryptionKeyException.matches(TdException(401, 'Invalid API key')),
      isFalse,
    );
    expect(
      TdWrongEncryptionKeyException.matches(TdException(401, 'Database locked')),
      isFalse,
    );
    expect(
      TdWrongEncryptionKeyException.matches(
        TdException(400, 'Parameter already set'),
      ),
      isFalse,
    );
    expect(
      TdWrongEncryptionKeyException.matches(
        TdException(500, 'Internal server error'),
      ),
      isFalse,
    );
    expect(
      TdWrongEncryptionKeyException.matches(
        TdException(401, 'Unauthorized user'),
      ),
      isFalse,
    );
  });

  test('QR authentication requests link, emits updates/refreshes, handles 2FA and ready',
      () async {
    final states = <AuthState>[];
    final links = <String>[];
    final stateSub = auth.states.listen(states.add);
    final linkSub = auth.qrConfirmationLinks.listen(links.add);

    td.onSend = (req) async {
      if (req['@type'] == 'setTdlibParameters') {
        td.emitUpdate({
          '@type': 'updateAuthorizationState',
          'authorization_state': {
            '@type': 'authorizationStateWaitPhoneNumber',
          },
        });
      }
      if (req['@type'] == 'requestQrCodeAuthentication') {
        td.emitUpdate({
          '@type': 'updateAuthorizationState',
          'authorization_state': {
            '@type': 'authorizationStateWaitOtherDeviceConfirmation',
            'link': 'tg://login?token=first',
          },
        });
      }
      if (req['@type'] == 'confirmQrCodeAuthentication') {
        expect(req['link'], 'tg://login?token=first');
        return {'@type': 'ok'};
      }
      return {'@type': 'ok'};
    };

    await auth.init();
    await auth.requestQrCodeAuthentication();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(auth.current, AuthState.waitOtherDeviceConfirmation);
    expect(auth.qrConfirmationLink, 'tg://login?token=first');
    expect(links, ['tg://login?token=first']);

    // Refresh link
    td.emitUpdate({
      '@type': 'updateAuthorizationState',
      'authorization_state': {
        '@type': 'authorizationStateWaitOtherDeviceConfirmation',
        'link': 'tg://login?token=second',
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(auth.qrConfirmationLink, 'tg://login?token=second');
    expect(links, ['tg://login?token=first', 'tg://login?token=second']);

    // Confirm from mobile
    await auth.confirmQrCodeAuthentication('tg://login?token=first');

    // 2FA clears QR link
    td.emitUpdate({
      '@type': 'updateAuthorizationState',
      'authorization_state': {
        '@type': 'authorizationStateWaitPassword',
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(auth.current, AuthState.waitPassword);
    expect(auth.qrConfirmationLink, isNull);

    // Ready after password
    td.emitUpdate({
      '@type': 'updateAuthorizationState',
      'authorization_state': {
        '@type': 'authorizationStateReady',
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(auth.current, AuthState.ready);
    expect(auth.qrConfirmationLink, isNull);

    await stateSub.cancel();
    await linkSub.cancel();
  });
}
