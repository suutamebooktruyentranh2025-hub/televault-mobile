import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app_bootstrap.dart';
import '../services/index_db.dart';
import '../services/telegram/auth_service.dart' as tg;
import '../services/telegram/channel_service.dart';
import '../services/telegram/td_client.dart';
import '../services/telegram/telegram_api_credentials_store.dart';
import '../services/transfer_service.dart';
import '../services/vault_service.dart';

enum SessionPhase {
  booting,
  telegramApiSetup,
  telegramBooting,
  auth,
  syncing,
  ready,
}

typedef SessionBootstrapper = Future<Bootstrap> Function({
  required int apiId,
  required String apiHash,
});

class SessionProvider extends ChangeNotifier {
  SessionPhase phase = SessionPhase.booting;
  tg.AuthState authState = tg.AuthState.starting;
  String? authError;
  String? bootError;
  bool bootErrorIsEncryptionKey = false;
  String? authNoticeKey;
  String? syncError;
  String? telegramApiError;
  int scannedCount = 0;

  late Bootstrap boot;
  bool _bootInitialized = false;
  bool _bootBusy = false;
  int _bootGeneration = 0;
  VaultService? vault;
  ChannelService? channel;
  final queue = TransferQueue();
  final void Function(IndexDb db)? onSettingsReady;

  final TelegramApiCredentialsStore _credentialsStore;
  final SessionBootstrapper _bootstrapper;
  final Future<void> Function() _resetTdSession;

  SessionProvider({
    this.onSettingsReady,
    TelegramApiCredentialsStore? credentialsStore,
    SessionBootstrapper? bootstrapper,
    Future<void> Function()? resetTdSession,
  })  : _credentialsStore = credentialsStore ?? TelegramApiCredentialsStore(),
        _bootstrapper = bootstrapper ?? bootstrap,
        _resetTdSession = resetTdSession ?? resetActiveTdSession;

  int _syncGeneration = 0;
  StreamSubscription<void>? _changesSub;
  StreamSubscription<tg.AuthState>? _authSub;
  bool _disposed = false;

  bool get hasBoot => _bootInitialized;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  bool _isEncryptionKeyError(Object e) {
    if (e is tg.TdWrongEncryptionKeyException) return true;
    if (e is TdException) return tg.TdWrongEncryptionKeyException.matches(e);
    return e.toString().toLowerCase().contains('wrong database encryption key');
  }

  void _captureBootError(Object e) {
    bootError = e.toString();
    bootErrorIsEncryptionKey = _isEncryptionKeyError(e);
    phase = SessionPhase.auth;
    _safeNotify();
  }

  Future<void> _closeBoot(Bootstrap b) async {
    await shutdownTd(b.td, b.auth);
    try {
      await b.db.close();
    } catch (_) {}
  }

  Future<void> start() async {
    if (_bootBusy) return;
    _bootBusy = true;
    final gen = ++_bootGeneration;
    try {
      await _startWithStoredOrDevCredentials(gen);
    } catch (e) {
      if (gen == _bootGeneration && !_disposed) _captureBootError(e);
    } finally {
      if (gen == _bootGeneration) _bootBusy = false;
    }
  }

  Future<void> retryStart() async {
    if (_bootBusy) return;
    bootError = null;
    bootErrorIsEncryptionKey = false;
    authNoticeKey = null;
    phase = SessionPhase.telegramBooting;
    _safeNotify();
    await start();
  }

  Future<void> resetLocalTdSessionAndRetry() async {
    if (_bootBusy) return;
    _bootBusy = true;
    final gen = ++_bootGeneration;
    try {
      bootError = null;
      bootErrorIsEncryptionKey = false;
      authNoticeKey = null;
      phase = SessionPhase.telegramBooting;
      _safeNotify();

      await _teardownSession(closeBootstrap: true, resetQueue: true);
      if (gen != _bootGeneration || _disposed) return;
      await _resetTdSession();
      if (gen != _bootGeneration || _disposed) return;
      await _startWithStoredOrDevCredentials(gen);
    } catch (e) {
      if (gen == _bootGeneration && !_disposed) _captureBootError(e);
    } finally {
      if (gen == _bootGeneration) _bootBusy = false;
    }
  }

  Future<void> _startWithStoredOrDevCredentials(int gen) async {
    final devCreds = compileTimeTelegramCredentials();
    if (devCreds != null) {
      await _bootstrapTelegram(
        apiId: devCreds.apiId,
        apiHash: devCreds.apiHash,
        gen: gen,
      );
      return;
    }
    await _continueAfterAppStart(gen);
  }

  Future<void> submitTelegramApiCredentials({
    required int apiId,
    required String apiHash,
  }) async {
    if (_bootBusy) return;
    telegramApiError = null;
    if (apiId <= 0 || apiHash.isEmpty) {
      telegramApiError = 'telegram_api_invalid';
      _safeNotify();
      return;
    }

    _bootBusy = true;
    final gen = ++_bootGeneration;
    try {
      await _credentialsStore.save(apiId: apiId, apiHash: apiHash);
      if (gen != _bootGeneration || _disposed) return;
      await _bootstrapTelegram(apiId: apiId, apiHash: apiHash, gen: gen);
    } catch (e) {
      if (gen != _bootGeneration || _disposed) return;
      if (_isEncryptionKeyError(e)) {
        _captureBootError(e);
        return;
      }
      telegramApiError = e.toString();
      phase = SessionPhase.telegramApiSetup;
      _safeNotify();
    } finally {
      if (gen == _bootGeneration) _bootBusy = false;
    }
  }

  Future<void> _continueAfterAppStart(int gen) async {
    final stored = await _credentialsStore.load();
    if (gen != _bootGeneration || _disposed) return;
    if (stored != null) {
      await _bootstrapTelegram(
        apiId: stored.apiId,
        apiHash: stored.apiHash,
        gen: gen,
      );
      return;
    }

    phase = SessionPhase.telegramApiSetup;
    telegramApiError = null;
    _safeNotify();
  }

  Future<void> _teardownSession({
    bool closeBootstrap = false,
    bool resetQueue = false,
  }) async {
    _syncGeneration++;
    if (resetQueue || closeBootstrap) {
      queue.reset();
    }
    await _changesSub?.cancel();
    _changesSub = null;
    await channel?.dispose();
    channel = null;
    vault = null;
    scannedCount = 0;
    syncError = null;

    if (closeBootstrap && _bootInitialized) {
      final prevBoot = boot;
      _bootInitialized = false;
      await _authSub?.cancel();
      _authSub = null;
      await _closeBoot(prevBoot);
    }
  }

  Future<void> _bootstrapTelegram({
    required int apiId,
    required String apiHash,
    required int gen,
  }) async {
    await _teardownSession(closeBootstrap: true, resetQueue: true);
    if (gen != _bootGeneration || _disposed) return;
    phase = SessionPhase.telegramBooting;
    bootError = null;
    bootErrorIsEncryptionKey = false;
    authNoticeKey = null;
    telegramApiError = null;
    _safeNotify();

    final freshBoot = await _bootstrapper(apiId: apiId, apiHash: apiHash);
    if (gen != _bootGeneration || _disposed) {
      await _closeBoot(freshBoot);
      return;
    }
    final maxConcurrent = await freshBoot.db.getMaxConcurrentTransfers();
    if (gen != _bootGeneration || _disposed) {
      await _closeBoot(freshBoot);
      return;
    }
    boot = freshBoot;
    _bootInitialized = true;
    if (freshBoot.recoveredFromEncryptionKeyMismatch) {
      authNoticeKey = 'tdlib_session_recovered_notice';
    }
    queue.maxConcurrent = maxConcurrent;
    onSettingsReady?.call(boot.db);
    await _authSub?.cancel();
    _authSub = boot.auth.states.listen(_onAuth);
    phase = SessionPhase.auth;
    _safeNotify();
    if (boot.auth.current != tg.AuthState.starting) {
      await _onAuth(boot.auth.current);
    }
  }

  Future<void> _onAuth(tg.AuthState s) async {
    authState = s;
    if (s == tg.AuthState.loggedOut) {
      await _teardownSession(closeBootstrap: false, resetQueue: true);
      phase = SessionPhase.auth;
      _safeNotify();
      return;
    }
    if (s == tg.AuthState.ready) {
      await _teardownSession(closeBootstrap: false);
      final gen = _syncGeneration;
      phase = SessionPhase.syncing;
      _safeNotify();
      try {
        final ch = ChannelService(boot.td, boot.db);
        final chatId = await ch.resolveVaultChatId();
        if (gen != _syncGeneration || _disposed) {
          await ch.dispose();
          return;
        }
        ch.listenUpdates(chatId);
        await boot.db.deleteTemporaryMessageIds();
        if (gen != _syncGeneration || _disposed) {
          await ch.dispose();
          return;
        }
        await ch.scanHistory(chatId, onProgress: (n) {
          if (gen != _syncGeneration || _disposed) return;
          scannedCount = n;
          _safeNotify();
        });
        if (gen != _syncGeneration || _disposed) {
          await ch.dispose();
          return;
        }
        channel = ch;
        vault = VaultService(
          td: boot.td,
          db: boot.db,
          channel: ch,
          queue: queue,
          chatId: chatId,
          legacyTdApi: boot.legacyTdApi,
        );
        await vault!.resumePendingJournal();
        if (gen != _syncGeneration || _disposed) return;
        await vault!.resolveConflictsNow();
        if (gen != _syncGeneration || _disposed) return;
        final autoResume = await boot.db.getAutoResumeTransfers();
        await vault!.restorePendingTransfers(autoStart: autoResume);
        if (gen != _syncGeneration || _disposed) return;
        _changesSub = ch.changes.stream.listen((_) {
          vault?.resolveConflictsNow();
        });
        authNoticeKey = null;
        phase = SessionPhase.ready;
      } catch (e, st) {
        if (gen != _syncGeneration || _disposed) return;
        syncError = e.toString();
        phase = SessionPhase.auth;
        debugPrint('TeleVault sync failed: $e\n$st');
      }
    }
    _safeNotify();
  }

  Future<void> _guard(Future<void> Function() f) async {
    try {
      authError = null;
      authNoticeKey = null;
      await f();
    } catch (e) {
      authError = _formatAuthError(e);
    }
    _safeNotify();
  }

  String _formatAuthError(Object e) {
    final s = e.toString();
    if (s.contains('406') && s.toUpperCase().contains('UPDATE_APP')) {
      return 'TDLib quá cũ — Telegram không cho đăng nhập.\n'
          'Chạy trong terminal:\n'
          './tool/build_tdlib_macos.sh\n'
          './tool/run_dev.sh';
    }
    return s;
  }

  Future<void> submitPhone(String v) => _guard(() => boot.auth.submitPhone(v));
  Future<void> submitCode(String v) => _guard(() => boot.auth.submitCode(v));
  Future<void> submitPassword(String v) => _guard(() => boot.auth.submitPassword(v));

  Future<void> switchAccount(String accountId) async {
    if (_bootBusy || !_bootInitialized) return;
    if (boot.accountManager.activeAccountId == accountId) return;

    final ok = boot.accountManager.setActiveAccount(accountId);
    if (!ok) return;

    _bootBusy = true;
    final gen = ++_bootGeneration;
    try {
      await _teardownSession(closeBootstrap: true, resetQueue: true);
      if (gen != _bootGeneration || _disposed) return;
      phase = SessionPhase.telegramBooting;
      bootError = null;
      bootErrorIsEncryptionKey = false;
      authNoticeKey = null;
      _safeNotify();

      await _startWithStoredOrDevCredentials(gen);
    } catch (e) {
      if (gen == _bootGeneration && !_disposed) _captureBootError(e);
    } finally {
      if (gen == _bootGeneration) _bootBusy = false;
    }
  }

  Future<void> signOutTelegram() async {
    if (_bootBusy) return;
    _bootBusy = true;
    final gen = ++_bootGeneration;
    try {
      if (_bootInitialized &&
          (phase == SessionPhase.ready || phase == SessionPhase.syncing)) {
        try {
          await boot.auth.logOut();
        } catch (_) {}
      }
      await _teardownSession(closeBootstrap: true, resetQueue: true);
      if (gen != _bootGeneration || _disposed) return;
      authState = tg.AuthState.starting;
      authError = null;
      bootError = null;
      bootErrorIsEncryptionKey = false;
      authNoticeKey = null;
      await _startWithStoredOrDevCredentials(gen);
    } catch (e) {
      if (gen == _bootGeneration && !_disposed) _captureBootError(e);
    } finally {
      if (gen == _bootGeneration) _bootBusy = false;
    }
  }

  Future<void> signOutAll() async {
    final gen = ++_bootGeneration;
    _bootBusy = true;
    try {
      try {
        if (_bootInitialized &&
            (phase == SessionPhase.ready ||
                phase == SessionPhase.syncing ||
                phase == SessionPhase.auth)) {
          await boot.auth.logOut();
        }
      } catch (_) {}
      await _teardownSession(closeBootstrap: true, resetQueue: true);
      await _credentialsStore.clear();
      if (gen != _bootGeneration || _disposed) return;
      authState = tg.AuthState.starting;
      authError = null;
      bootError = null;
      bootErrorIsEncryptionKey = false;
      authNoticeKey = null;
      telegramApiError = null;
      phase = SessionPhase.telegramApiSetup;
      _safeNotify();
    } finally {
      if (gen == _bootGeneration) _bootBusy = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _bootGeneration++;
    unawaited(_teardownSession(closeBootstrap: true, resetQueue: true));
    queue.dispose();
    super.dispose();
  }
}
