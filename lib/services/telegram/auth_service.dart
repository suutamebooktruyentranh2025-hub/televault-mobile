import 'dart:async';
import 'dart:io';

import 'td_client.dart';

enum AuthState {
  starting,
  waitPhone,
  waitCode,
  waitPassword,
  waitOtherDeviceConfirmation,
  ready,
  loggedOut,
}

/// Typed exception raised when TDLib rejects the local database encryption key.
class TdWrongEncryptionKeyException implements Exception {
  final TdException cause;

  const TdWrongEncryptionKeyException(this.cause);

  static bool matches(TdException e) {
    final msg = e.message.toLowerCase();
    if (msg.contains('wrong database encryption key')) return true;
    if (e.code != 401) return false;
    return msg.contains('wrong password') ||
        msg.contains('encryption') ||
        msg.contains('encrypted');
  }

  @override
  String toString() => cause.toString();
}

class _AuthInitCancelledException implements Exception {
  const _AuthInitCancelledException();
}

class _AuthStateWaiter {
  final Set<String> skip;
  final Completer<Map<String, dynamic>> _completer =
      Completer<Map<String, dynamic>>();
  late final Timer _timer;
  bool _done = false;

  _AuthStateWaiter({
    required this.skip,
    required Duration timeout,
  }) {
    _timer = Timer(timeout, () {
      if (_done) return;
      _done = true;
      if (!_completer.isCompleted) {
        _completer.completeError(TimeoutException('TDLib auth state timeout'));
      }
    });
  }

  Future<Map<String, dynamic>> get future => _completer.future;

  void onState(Map<String, dynamic> state) {
    if (_done) return;
    if (skip.contains(state['@type'])) return;
    _done = true;
    _timer.cancel();
    if (!_completer.isCompleted) _completer.complete(state);
  }

  void onError(Object error, StackTrace st) {
    if (_done) return;
    _done = true;
    _timer.cancel();
    if (!_completer.isCompleted) _completer.completeError(error, st);
  }

  void cancel() {
    if (_done) return;
    _done = true;
    _timer.cancel();
    _completer.future.ignore();
    if (!_completer.isCompleted) {
      _completer.completeError(const _AuthInitCancelledException());
    }
  }
}

class AuthService {
  final TdSender _td;
  final int apiId;
  final String apiHash;
  final String databaseDirectory;
  final String filesDirectory;
  /// Base64-encoded 32-byte database encryption key (TDLib JSON bytes format).
  final String databaseEncryptionKey;
  final bool legacySetTdlibParameters;
  final Duration authStateTimeout;

  final _states = StreamController<AuthState>.broadcast();
  Stream<AuthState> get states => _states.stream;
  AuthState current = AuthState.starting;

  final _qrConfirmationLinks = StreamController<String>.broadcast();
  Stream<String> get qrConfirmationLinks => _qrConfirmationLinks.stream;
  String? _qrConfirmationLink;
  String? get qrConfirmationLink => _qrConfirmationLink;

  StreamSubscription<Map<String, dynamic>>? _updatesSub;
  _AuthStateWaiter? _activeWaiter;
  Future<void> _chain = Future.value();
  bool _paramsReady = false;
  bool _setupComplete = false;
  bool _disposed = false;

  static const _skipTdlibParams = {
    'authorizationStateWaitTdlibParameters',
  };

  static const _skipSetupStates = {
    'authorizationStateWaitTdlibParameters',
    'authorizationStateWaitEncryptionKey',
  };

  AuthService(
    this._td, {
    required this.apiId,
    required this.apiHash,
    required this.databaseDirectory,
    required this.filesDirectory,
    required this.databaseEncryptionKey,
    this.legacySetTdlibParameters = true,
    this.authStateTimeout = const Duration(seconds: 30),
  });

  static bool _isIgnorableSetupBadRequest(TdException e) {
    if (e.code != 400) return false;
    final msg = e.message.toLowerCase();
    if (msg.contains('lock') || msg.contains('database directory')) return false;
    return true;
  }

  /// TDLib không gửi update cho tới request đầu tiên — setTdlibParameters phải là request #1.
  ///
  /// Uses a single continuous subscription from before the first request so
  /// buffered updates replayed on `onListen` are never emitted twice.
  Future<void> init() async {
    Directory(filesDirectory).createSync(recursive: true);

    await _updatesSub?.cancel();
    _updatesSub = _td.updates
        .where((u) => u['@type'] == 'updateAuthorizationState')
        .listen(
      (u) {
        final rawState = u['authorization_state'];
        if (rawState is! Map<String, dynamic>) return;
        if (!_setupComplete) {
          _activeWaiter?.onState(rawState);
          return;
        }
        _chain = _chain.then((_) => _handleAuthState(rawState)).catchError(
          (Object e, StackTrace st) {
            if (!_states.isClosed) _states.addError(e, st);
          },
        );
      },
      onError: (Object error, StackTrace st) {
        if (!_setupComplete && _activeWaiter != null) {
          _activeWaiter!.onError(error, st);
        } else if (!_states.isClosed) {
          _states.addError(error, st);
        }
      },
      onDone: () {
        if (!_setupComplete && _activeWaiter != null) {
          _activeWaiter!.onError(
            StateError('TDLib update stream closed'),
            StackTrace.current,
          );
        }
      },
    );

    try {
      final firstSetup = _startAuthStateWaiter(skip: _skipTdlibParams);
      Map<String, dynamic> state;
      try {
        await _sendTdlibParameters();
        state = await firstSetup.future;
      } catch (_) {
        _cancelWaiter(firstSetup);
        rethrow;
      }
      _clearWaiter(firstSetup);

      state = await _advancePastSetupStates(state);
      if (_disposed) return;
      _setupComplete = true;
      await _handleAuthState(state);
    } on _AuthInitCancelledException {
      return;
    }
  }

  _AuthStateWaiter _startAuthStateWaiter({Set<String> skip = const {}}) {
    final waiter = _AuthStateWaiter(
      skip: skip,
      timeout: authStateTimeout,
    );
    _activeWaiter = waiter;
    return waiter;
  }

  void _clearWaiter(_AuthStateWaiter waiter) {
    if (identical(_activeWaiter, waiter)) _activeWaiter = null;
  }

  void _cancelWaiter(_AuthStateWaiter waiter) {
    _clearWaiter(waiter);
    waiter.cancel();
  }

  Future<void> _sendTdlibParameters() async {
    try {
      await _td.send(_tdlibParametersRequest());
    } on TdException catch (e) {
      if (TdWrongEncryptionKeyException.matches(e)) {
        throw TdWrongEncryptionKeyException(e);
      }
      if (!_isIgnorableSetupBadRequest(e)) rethrow;
    }
    _paramsReady = true;
  }

  Future<Map<String, dynamic>> _advancePastSetupStates(Map<String, dynamic> state) async {
    while (true) {
      switch (state['@type'] as String) {
        case 'authorizationStateWaitEncryptionKey':
          final next = _startAuthStateWaiter(skip: _skipSetupStates);
          try {
            try {
              await _td.send({
                '@type': 'checkDatabaseEncryptionKey',
                'encryption_key': databaseEncryptionKey,
              });
            } on TdException catch (e) {
              if (TdWrongEncryptionKeyException.matches(e)) {
                throw TdWrongEncryptionKeyException(e);
              }
              if (!_isIgnorableSetupBadRequest(e)) rethrow;
            }
            state = await next.future;
          } catch (_) {
            _cancelWaiter(next);
            rethrow;
          }
          _clearWaiter(next);
        case 'authorizationStateWaitTdlibParameters':
          final next = _startAuthStateWaiter(skip: _skipTdlibParams);
          try {
            await _sendTdlibParameters();
            state = await next.future;
          } catch (_) {
            _cancelWaiter(next);
            rethrow;
          }
          _clearWaiter(next);
        default:
          return state;
      }
    }
  }

  Map<String, dynamic> _tdlibParametersBody() => {
        'use_test_dc': false,
        'database_directory': databaseDirectory,
        'files_directory': filesDirectory,
        'database_encryption_key': databaseEncryptionKey,
        'use_file_database': true,
        'use_chat_info_database': true,
        'use_message_database': true,
        'use_secret_chats': false,
        'api_id': apiId,
        'api_hash': apiHash,
        'system_language_code': 'vi',
        'device_model': 'TeleVault',
        'system_version': Platform.operatingSystem,
        'application_version': '1.0.0',
      };

  Map<String, dynamic> _tdlibParametersRequest() {
    final body = _tdlibParametersBody();
    if (legacySetTdlibParameters) {
      return {'@type': 'setTdlibParameters', 'parameters': body};
    }
    return {'@type': 'setTdlibParameters', ...body};
  }

  void _emit(AuthState s) {
    if (_disposed || _states.isClosed) return;
    current = s;
    _states.add(s);
  }

  Future<void> _handleAuthState(Map<String, dynamic> st) async {
    switch (st['@type'] as String) {
      case 'authorizationStateWaitPhoneNumber':
        _qrConfirmationLink = null;
        _emit(AuthState.waitPhone);
      case 'authorizationStateWaitCode':
        _qrConfirmationLink = null;
        _emit(AuthState.waitCode);
      case 'authorizationStateWaitPassword':
        _qrConfirmationLink = null;
        _emit(AuthState.waitPassword);
      case 'authorizationStateWaitOtherDeviceConfirmation':
        final link = (st['link'] as String?)?.trim();
        _qrConfirmationLink = (link != null && link.isNotEmpty) ? link : null;
        if (_qrConfirmationLink != null && !_qrConfirmationLinks.isClosed) {
          _qrConfirmationLinks.add(_qrConfirmationLink!);
        }
        _emit(AuthState.waitOtherDeviceConfirmation);
      case 'authorizationStateReady':
        _qrConfirmationLink = null;
        _emit(AuthState.ready);
      case 'authorizationStateClosed':
      case 'authorizationStateLoggingOut':
        _qrConfirmationLink = null;
        _emit(AuthState.loggedOut);
      case 'authorizationStateWaitTdlibParameters':
      case 'authorizationStateWaitEncryptionKey':
        break;
    }
  }

  Future<void> _requireParams() async {
    if (!_paramsReady) throw StateError('TDLib chưa khởi tạo xong');
  }

  Future<void> submitPhone(String phone) async {
    await _requireParams();
    await _td.send({'@type': 'setAuthenticationPhoneNumber', 'phone_number': phone});
  }

  Future<void> submitCode(String code) async {
    await _requireParams();
    await _td.send({'@type': 'checkAuthenticationCode', 'code': code});
  }

  Future<void> submitPassword(String password) async {
    await _requireParams();
    await _td.send({'@type': 'checkAuthenticationPassword', 'password': password});
  }

  /// Requests a QR-code login link from TDLib (used on Android TV).
  Future<void> requestQrCodeAuthentication({
    List<int> otherUserIds = const <int>[],
  }) async {
    await _requireParams();
    await _td.send({
      '@type': 'requestQrCodeAuthentication',
      'other_user_ids': otherUserIds,
    });
  }

  /// Confirms another device's QR login link from an authenticated mobile session.
  Future<Map<String, dynamic>> confirmQrCodeAuthentication(String link) async {
    await _requireParams();
    final trimmed = link.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('QR confirmation link must not be empty');
    }
    return _td.send({
      '@type': 'confirmQrCodeAuthentication',
      'link': trimmed,
    });
  }

  Future<void> logOut() async {
    await _requireParams();
    await _td.send({'@type': 'logOut'});
  }

  Future<void> dispose() async {
    _disposed = true;
    final waiter = _activeWaiter;
    _activeWaiter = null;
    waiter?.cancel();
    await _updatesSub?.cancel();
    _updatesSub = null;
    if (!_states.isClosed) {
      await _states.close();
    }
    if (!_qrConfirmationLinks.isClosed) {
      await _qrConfirmationLinks.close();
    }
  }
}
