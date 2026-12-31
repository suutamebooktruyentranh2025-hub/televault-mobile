import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app_bootstrap.dart';
import '../services/account_manager.dart';
import '../services/index_db.dart';
import '../services/telegram/auth_service.dart' as tg;
import '../services/telegram/bot_pool_store.dart';
import '../services/telegram/bot_upload_pool.dart';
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
  int? draftApiId;
  String? draftApiHash;
  int scannedCount = 0;

  late Bootstrap boot;
  bool _bootInitialized = false;
  bool _bootBusy = false;
  int _bootGeneration = 0;
  String? _previousAccountId;
  String? _pendingAddedAccountId;
  VaultService? vault;
  ChannelService? channel;
  VaultService? _primaryVault;
  ChannelService? _primaryChannel;
  int? _primaryVaultChatId;
  String _primaryVaultTitle = 'TeleVault Storage';
  IndexDb? _activeVaultDb;
  BotPoolStore? botPoolStore;
  BotUploadPool? botUploadPool;
  ({int apiId, String apiHash})? _activeApiCredentials;
  final queue = TransferQueue(independentDirections: true);
  final void Function(IndexDb db)? onSettingsReady;

  IndexDb get accountDb => boot.db;
  IndexDb get activeVaultDb => _activeVaultDb ?? boot.db;
  VaultService? get primaryVault => _primaryVault;
  int? get primaryVaultChatId => _primaryVaultChatId;
  String get primaryVaultTitle => _primaryVaultTitle;
  int? get activeVaultChatId => vault?.chatId;

  BotPoolSnapshot get botPoolSnapshot =>
      botUploadPool?.getSnapshot() ?? BotPoolSnapshot.empty;

  int get enabledUploadBotCount => botPoolSnapshot.enabledBotCount;

  Future<void> setBotPoolEnabled(bool enabled) async {
    final store = botPoolStore;
    if (store == null) return;
    store.setEnabled(enabled);
    _safeNotify();
    await botUploadPool?.syncClients();
    _safeNotify();
  }

  Future<PublicUploadBot> addUploadBot({
    required String token,
    String name = '',
  }) async {
    final store = botPoolStore;
    if (store == null) throw StateError('Bot pool not initialized');
    final wasEmpty = store.getPublicBots().isEmpty;
    final bot = store.addBot(token: token, name: name);
    if (wasEmpty && !store.isEnabled) {
      store.setEnabled(true);
    }
    _safeNotify();
    if (store.isEnabled) {
      unawaited(botUploadPool?.syncClients());
    }
    return bot;
  }

  Future<void> removeUploadBot(String botId) async {
    final store = botPoolStore;
    if (store == null) return;
    store.removeBot(botId);
    await botUploadPool?.stopWorker(botId);
    _safeNotify();
  }

  Future<void> toggleUploadBot(String botId, bool enabled) async {
    final store = botPoolStore;
    if (store == null) return;
    store.toggleBot(botId, enabled);
    _safeNotify();
    await botUploadPool?.syncClients();
    _safeNotify();
  }

  Future<BotTestResult> testUploadBot(String botId, {int? chatId}) async {
    final pool = botUploadPool;
    if (pool == null) {
      return const BotTestResult(ok: false, error: 'Bot pool not initialized');
    }
    final result = await pool.testBot(botId, chatId: chatId ?? activeVaultChatId);
    _safeNotify();
    return result;
  }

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

  bool get canEditTelegramApiCredentials =>
      compileTimeTelegramCredentials() == null;

  List<AccountInfo> get savedAccounts =>
      _bootInitialized ? boot.accountManager.accounts : const [];

  AccountInfo? get activeAccount {
    if (!_bootInitialized) return null;
    final id = boot.accountManager.activeAccountId;
    if (id == null) return null;
    for (final acc in boot.accountManager.accounts) {
      if (acc.id == id) return acc;
    }
    return null;
  }

  bool get canCancelAddAccount =>
      _previousAccountId != null &&
      _bootInitialized &&
      boot.accountManager.accounts.any((a) => a.id == _previousAccountId);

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
    draftApiId = apiId;
    draftApiHash = apiHash;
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
    await _primaryChannel?.dispose();
    if (!identical(channel, _primaryChannel)) {
      await channel?.dispose();
    }
    _primaryChannel = null;
    _primaryVault = null;
    _primaryVaultChatId = null;
    _primaryVaultTitle = 'TeleVault Storage';
    _activeVaultDb = null;
    channel = null;
    vault = null;
    scannedCount = 0;
    syncError = null;

    if (closeBootstrap && _bootInitialized) {
      final pool = botUploadPool;
      botUploadPool = null;
      botPoolStore = null;
      _activeApiCredentials = null;
      await pool?.dispose();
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
    _activeApiCredentials = (apiId: apiId, apiHash: apiHash);
    final rootDir = freshBoot.accountManager.userDataPath;
    if (rootDir.isNotEmpty) {
      botPoolStore = BotPoolStore(rootDir);
      botUploadPool = BotUploadPool(
        store: botPoolStore!,
        rootDataDir: rootDir,
        getApiCredentials: () => _activeApiCredentials,
        legacyTdApi: freshBoot.legacyTdApi,
        createClient: ({required botId, required tdDir, required filesDir}) =>
            freshBoot.td.createSubClient(),
        onChange: _safeNotify,
      );
    }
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
      await _syncActiveSession();
      return;
    }
    _safeNotify();
  }

  /// Retries vault sync when the user is already authenticated with Telegram
  /// (`authState == AuthState.ready`) after a transient sync failure.
  Future<void> retrySync() async {
    if (!_bootInitialized ||
        authState != tg.AuthState.ready ||
        phase == SessionPhase.syncing) {
      return;
    }
    await _syncActiveSession();
  }

  Future<void> _syncActiveSession() async {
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
        botUploadPool: botUploadPool,
      );
      if (botPoolStore?.isEnabled == true) {
        unawaited(botUploadPool?.syncClients());
      }
      _primaryChannel = ch;
      _primaryVault = vault;
      _primaryVaultChatId = chatId;
      _activeVaultDb = boot.db;
      try {
        final chat = await boot.td.send({'@type': 'getChat', 'chat_id': chatId});
        final title = (chat['title'] as String?)?.trim();
        if (title != null && title.isNotEmpty) {
          _primaryVaultTitle = title;
        }
      } catch (_) {
        // Keep default title when getChat is unavailable.
      }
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
      _previousAccountId = null;
      _pendingAddedAccountId = null;
      final activeAccountIdAtSync = boot.accountManager.activeAccountId;
      try {
        final me = await boot.td.send({'@type': 'getMe'});
        if (gen != _syncGeneration || _disposed) return;
        final firstName = (me['first_name'] as String? ?? '').trim();
        final lastName = (me['last_name'] as String? ?? '').trim();
        final fullName = [firstName, lastName].where((s) => s.isNotEmpty).join(' ');
        final usernames = me['usernames'] as Map<String, dynamic>?;
        final editable = (usernames?['editable_username'] as String?) ??
            (me['username'] as String?);
        final clearUser = editable == null || editable.trim().isEmpty;
        if (activeAccountIdAtSync != null && fullName.isNotEmpty) {
          boot.accountManager.addOrUpdateAccount(
            activeAccountIdAtSync,
            name: fullName,
            username: clearUser ? null : editable,
            clearUsername: clearUser,
          );
        }
      } catch (_) {
        if (gen != _syncGeneration || _disposed) return;
        // Keep existing account metadata when getMe is unavailable.
      }
      if (gen != _syncGeneration || _disposed) return;
      authNoticeKey = null;
      phase = SessionPhase.ready;
    } catch (e, st) {
      if (gen != _syncGeneration || _disposed) return;
      syncError = e.toString();
      phase = SessionPhase.auth;
      debugPrint('TeleVault sync failed: $e\n$st');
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
    final upper = s.toUpperCase();
    if (upper.contains('API_ID_INVALID') ||
        upper.contains('API_HASH_INVALID')) {
      return 'auth_api_invalid_hint';
    }
    if (s.contains('406') && upper.contains('UPDATE_APP')) {
      return 'TDLib quá cũ — Telegram không cho đăng nhập.\n'
          'Chạy trong terminal:\n'
          './tool/build_tdlib_macos.sh\n'
          './tool/run_dev.sh';
    }
    return s;
  }

  void activateOwnedVault({
    required VaultService vaultService,
    required ChannelService channelService,
    required IndexDb db,
  }) {
    vault = vaultService;
    channel = channelService;
    _activeVaultDb = db;
    _changesSub?.cancel();
    _changesSub = channelService.changes.stream.listen((_) {
      vault?.resolveConflictsNow();
    });
    _safeNotify();
  }

  void activatePrimaryVault() {
    final pv = _primaryVault;
    final pc = _primaryChannel;
    if (pv == null || pc == null) return;
    vault = pv;
    channel = pc;
    _activeVaultDb = boot.db;
    _changesSub?.cancel();
    _changesSub = pc.changes.stream.listen((_) {
      vault?.resolveConflictsNow();
    });
    _safeNotify();
  }

  Future<void> submitPhone(String v) => _guard(() => boot.auth.submitPhone(v));
  Future<void> submitCode(String v) => _guard(() => boot.auth.submitCode(v));
  Future<void> submitPassword(String v) => _guard(() => boot.auth.submitPassword(v));

  Future<void> beginAddAccount(String defaultName) async {
    if (_bootBusy || !_bootInitialized) return;
    _previousAccountId = boot.accountManager.activeAccountId;
    final newAcc = boot.accountManager.addOrUpdateAccount(null, name: defaultName);
    _pendingAddedAccountId = newAcc.id;
    await switchAccount(newAcc.id, preserveAddAccountState: true);
  }

  Future<void> cancelAddAccount() async {
    if (_bootBusy || !_bootInitialized || _previousAccountId == null) return;
    final prev = _previousAccountId!;
    final pending = _pendingAddedAccountId;
    _previousAccountId = null;
    _pendingAddedAccountId = null;
    await switchAccount(prev);
    if (pending != null && pending != prev && _bootInitialized) {
      boot.accountManager.deleteAccount(pending);
      _safeNotify();
    }
  }

  Future<void> switchAccount(
    String accountId, {
    bool preserveAddAccountState = false,
  }) async {
    if (_bootBusy || !_bootInitialized) return;
    if (boot.accountManager.activeAccountId == accountId) return;

    final pendingToDelete = (!preserveAddAccountState &&
            _pendingAddedAccountId != null &&
            _pendingAddedAccountId != accountId)
        ? _pendingAddedAccountId
        : null;

    final ok = boot.accountManager.setActiveAccount(accountId);
    if (!ok) return;

    if (!preserveAddAccountState) {
      _previousAccountId = null;
      _pendingAddedAccountId = null;
    }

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
      if (pendingToDelete != null && _bootInitialized && !_disposed) {
        boot.accountManager.deleteAccount(pendingToDelete);
        _safeNotify();
      }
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

  Future<void> editTelegramApiCredentials() async {
    if (!canEditTelegramApiCredentials) return;
    final gen = ++_bootGeneration;
    _bootBusy = true;
    try {
      final stored = await _credentialsStore.load();
      draftApiId ??= stored?.apiId;
      draftApiHash ??= stored?.apiHash;
      await _teardownSession(closeBootstrap: true, resetQueue: true);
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
      draftApiId = null;
      draftApiHash = null;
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
