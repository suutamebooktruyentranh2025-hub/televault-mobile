import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

import '../models/vault_entry.dart';
import '../models/video_player_preferences.dart';
import '../services/app_secure_storage.dart';
import '../services/cover_cache_service.dart';
import '../services/crypto/tvenc_key_service.dart';
import '../services/index_db.dart';
import '../services/offline_thumbnail_service.dart';
import '../services/shared_vault_manager.dart';
import '../services/telegram/auth_service.dart' as tg;
import '../services/telegram/channel_service.dart';
import '../services/telegram/td_client.dart';
import '../services/telegram/td_db_key_store.dart';
import '../services/telegram/vault_permissions.dart';
import '../services/tv/device_mode_service.dart';
import '../services/tv/tv_crypto.dart';
import '../services/tv/tv_lan_server.dart';
import '../services/tv/tv_pairing_models.dart';
import '../services/tv/tv_pin_lock_controller.dart';
import '../services/tv/tv_policy_guard.dart';
import '../services/tv/tv_tls_cert.dart';
import '../services/tv/tv_watch_history_store.dart';

enum TvSessionPhase {
  booting,
  unpaired,
  pairing,
  syncing,
  ready,
  error,
}

/// Summary of an accessible vault presented on TV (already filtered by policy).
final class TvAccessibleVault {
  const TvAccessibleVault({
    required this.chatId,
    required this.title,
    required this.isOwner,
    required this.isPrimary,
    required this.accessLevel,
  });

  final int chatId;
  final String title;
  final bool isOwner;
  final bool isPrimary;
  final TvVaultAccessLevel accessLevel;
}

/// Isolated Android TV runtime orchestrator.
///
/// Completely separate from mobile `SessionProvider`:
/// - Never reads compile-time dev credentials
/// - Never creates Telegram vault channels
/// - Never runs upload queues, bot pools, photo backups, or share intents
/// - Runs `TvLanServer` only while app is in foreground
/// - Enforces `TvPolicyGuard` + `TvPinLockController` on every vault access
final class TvSessionProvider extends ChangeNotifier
    implements TvLanServerDelegate {
  TvSessionProvider({
    AppSecureStorage? storage,
    Future<Directory> Function()? supportDirectory,
    this.enableLanServer = true,
    this.allowLoopbackForTests = false,
    DateTime Function()? now,
    Future<String?> Function()? lanHostResolver,
    Future<void> Function({required int apiId, required String apiHash})?
        startTdlibForPairingOverride,
  })  : _storage = storage ?? AppSecureStorage(),
        _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
        _now = now ?? DateTime.now,
        _lanHostResolver = lanHostResolver ?? findLocalLanIpv4Address,
        _startTdlibForPairingOverride = startTdlibForPairingOverride;

  static const String _identityKey = 'televault_tv_identity_v1';
  static const String _policyKey = 'televault_tv_policy_v1';
  static const String _controllerPubKey = 'televault_tv_controller_pub_v1';
  static const String _tvApiCredsKey = 'televault_tv_api_creds_v1';
  static const String _lastOpIdKey = 'televault_tv_last_op_id_v1';
  static const String _themeModeKey = 'televault_tv_theme_mode_v1';
  static const String _subFontKey = 'televault_tv_sub_font_v1';
  static const String _subSizeKey = 'televault_tv_sub_size_v1';
  static const int _tdlibLinkTtlSeconds = 30;

  final AppSecureStorage _storage;
  final Future<Directory> Function() _supportDirectory;
  final bool enableLanServer;
  final bool allowLoopbackForTests;
  final DateTime Function() _now;
  final Future<String?> Function() _lanHostResolver;
  final Future<void> Function({required int apiId, required String apiHash})?
      _startTdlibForPairingOverride;

  TvSessionPhase phase = TvSessionPhase.booting;
  String? errorMessage;

  String _tvDeviceId = '';
  String _tvName = 'TeleVault TV';
  TvTlsIdentity? _tlsIdentity;
  TvEd25519KeyPair? _tvKeyPair;
  String? _authorizedControllerPubKey;
  String? _lastAppliedOperationId;
  String? _tvRootPath;
  String? _lanHost;

  TvLanServer? _lanServer;
  TvPairingQrPayload? activeQr;
  TvIncomingPairingRequest? pendingPairingRequest;

  late TvPinLockController pinLock;
  late TvPolicyGuard policyGuard;
  TvWatchHistoryStore? historyStore;

  TdClient? _td;
  tg.AuthService? _auth;
  StreamSubscription<tg.AuthState>? _authSub;
  StreamSubscription<String>? _qrLinkSub;
  DatabaseFactory? _dbFactory;
  IndexDb? _primaryDb;
  ChannelService? _primaryChannel;
  SharedVaultManager? _sharedVaultManager;
  CoverCacheService? _coverCacheService;
  TvencKeyService? _tvencKeyService;
  OfflineThumbnailService? _offlineThumbnailService;

  int? _accountId;
  int? _primaryVaultChatId;
  String _primaryVaultTitle = 'My Vault';
  int? _activeVaultChatId;
  String _activeVaultTitle = 'My Vault';
  List<VaultEntry> _activeEntries = const <VaultEntry>[];
  List<TvAccessibleVault> _allowedVaults = const <TvAccessibleVault>[];
  List<TvWatchHistoryEntry> _continueWatching = const <TvWatchHistoryEntry>[];
  bool _loadingVault = false;
  String _syncStageMessage = '';
  int _scannedCount = 0;
  bool _foreground = true;
  bool _disposed = false;
  ThemeMode _themeMode = ThemeMode.dark;
  VideoSubtitleFont _subtitleFont = VideoSubtitleFont.system;
  double _subtitleFontSize = 28.0;

  TvTdlibPairState _tdlibPairState =
      const TvTdlibPairState(authState: 'starting');
  int _linkSequence = 0;
  int _pairingBootGeneration = 0;

  /// Emits whenever the active vault is revoked, newly locked, or TV is unlinked.
  /// Active video/image viewers listen and immediately stop & pop.
  final StreamController<int?> _revocationEvents =
      StreamController<int?>.broadcast();
  Stream<int?> get revocationEvents => _revocationEvents.stream;

  @override
  String get tvDeviceId => _tvDeviceId;
  @override
  String get tvName => _tvName;
  @override
  bool get isPaired =>
      _authorizedControllerPubKey != null &&
      _authorizedControllerPubKey!.isNotEmpty &&
      policyGuard.policy != null;
  @override
  bool get isReady => phase == TvSessionPhase.ready;
  @override
  TvVaultPolicy? get currentPolicy => policyGuard.policy;
  @override
  String? get authorizedControllerPublicKey => _authorizedControllerPubKey;
  @override
  TvTdlibPairState get tdlibPairState => _tdlibPairState;

  int? get accountId => _accountId;
  int? get activeVaultChatId => _activeVaultChatId;
  String get activeVaultTitle => _activeVaultTitle;
  List<VaultEntry> get activeEntries => _activeEntries;
  List<TvAccessibleVault> get allowedVaults => _allowedVaults;
  List<TvWatchHistoryEntry> get continueWatching => _continueWatching;
  bool get loadingVault => _loadingVault;
  String get syncStageMessage => _syncStageMessage;
  int get scannedCount => _scannedCount;
  ThemeMode get themeMode => _themeMode;
  bool get isDarkMode => _themeMode != ThemeMode.light;
  VideoSubtitleFont get subtitleFont => _subtitleFont;
  double get subtitleFontSize => _subtitleFontSize;

  Future<void> setSubtitleFont(VideoSubtitleFont font) async {
    _subtitleFont = font;
    _safeNotify();
    await _storage.write(_subFontKey, font.storageKey);
  }

  Future<void> setSubtitleFontSize(double size) async {
    _subtitleFontSize = size;
    _safeNotify();
    await _storage.write(_subSizeKey, size.toString());
  }

  Future<void> toggleThemeMode() async {
    _themeMode =
        _themeMode == ThemeMode.light ? ThemeMode.dark : ThemeMode.light;
    _safeNotify();
    await _storage.write(
      _themeModeKey,
      _themeMode == ThemeMode.light ? 'light' : 'dark',
    );
  }

  @visibleForTesting
  void debugSetSyncProgress({required String stage, required int scanned}) {
    _syncStageMessage = stage;
    _scannedCount = scanned;
    _safeNotify();
  }

  @visibleForTesting
  void debugSetLoadingVaultForTest({
    required bool loading,
    String stage = '',
    int scanned = 0,
  }) {
    _loadingVault = loading;
    _syncStageMessage = stage;
    _scannedCount = scanned;
    _safeNotify();
  }

  @visibleForTesting
  void debugSetActiveVaultForTest({
    required int chatId,
    required String title,
    required List<VaultEntry> entries,
    bool isOwner = true,
    bool isPrimary = false,
    CoverCacheService? coverCacheService,
    OfflineThumbnailService? offlineThumbnailService,
  }) {
    _activeVaultChatId = chatId;
    _activeVaultTitle = title;
    _activeEntries = entries;
    if (coverCacheService != null) {
      _coverCacheService = coverCacheService;
    }
    if (offlineThumbnailService != null) {
      _offlineThumbnailService = offlineThumbnailService;
    }
    _allowedVaults = [
      TvAccessibleVault(
        chatId: chatId,
        title: title,
        isOwner: isOwner,
        isPrimary: isPrimary,
        accessLevel: TvVaultAccessLevel.open,
      ),
    ];
    phase = TvSessionPhase.ready;
    _safeNotify();
  }

  CoverCacheService? get coverCacheService => _coverCacheService;
  OfflineThumbnailService? get offlineThumbnailService =>
      _offlineThumbnailService;
  TdClient? get tdClient => _td;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start() async {
    phase = TvSessionPhase.booting;
    errorMessage = null;
    _safeNotify();

    try {
      final support = await _supportDirectory();
      final savedTheme = await _storage.read(_themeModeKey);
      _themeMode = savedTheme == 'light' ? ThemeMode.light : ThemeMode.dark;
      final savedSubFont = await _storage.read(_subFontKey);
      _subtitleFont = VideoSubtitleFont.fromStorageKey(savedSubFont);
      final savedSubSize = double.tryParse(await _storage.read(_subSizeKey) ?? '');
      if (savedSubSize != null && savedSubSize > 0) {
        _subtitleFontSize = savedSubSize;
      }
      await _loadOrCreateIdentity();

      _tvRootPath = p.join(support.path, 'tv', _tvDeviceId);
      Directory(_tvRootPath!).createSync(recursive: true);

      pinLock = TvPinLockController(
        tvDeviceId: _tvDeviceId,
        storage: _storage,
        now: _now,
      );
      await pinLock.load();

      final savedPolicy = await _loadSavedPolicy();
      policyGuard = TvPolicyGuard(
        pinLock: pinLock,
        initialPolicy: savedPolicy,
      );
      _authorizedControllerPubKey = await _storage.read(_controllerPubKey);
      _lastAppliedOperationId = await _storage.read(_lastOpIdKey);
      historyStore = TvWatchHistoryStore(_tvRootPath!);
      await historyStore!.load();

      if (savedPolicy != null && savedPolicy.tvName.isNotEmpty) {
        _tvName = savedPolicy.tvName;
        _accountId = savedPolicy.accountId;
      }

      if (enableLanServer) {
        await _ensureLanServerRunning();
      }

      if (!isPaired) {
        phase = TvSessionPhase.unpaired;
        await regenerateQr();
        _safeNotify();
        return;
      }

      await _bootPairedTelegramSession();
    } catch (e) {
      errorMessage = e.toString();
      phase = TvSessionPhase.error;
      _safeNotify();
    }
  }

  Future<void> _loadOrCreateIdentity() async {
    final raw = await _storage.read(_identityKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final map = jsonDecode(raw);
        if (map is Map) {
          final id = map['tvDeviceId']?.toString() ?? '';
          final name = map['tvName']?.toString() ?? 'TeleVault TV';
          final tls = TvTlsIdentity.fromJson(map['tls']);
          final kp = TvEd25519KeyPair.fromJson(map['keyPair']);
          if (id.isNotEmpty && tls != null && kp != null) {
            _tvDeviceId = id;
            _tvName = name;
            _tlsIdentity = tls;
            _tvKeyPair = kp;
            return;
          }
        }
      } catch (_) {}
    }
    _tvDeviceId = const Uuid().v4();
    _tvName = 'TeleVault TV';
    _tlsIdentity = await TvTlsIdentity.generate(commonName: 'TeleVault TV');
    _tvKeyPair = await TvCrypto.generateEd25519KeyPair();
    await _storage.write(
      _identityKey,
      jsonEncode(<String, dynamic>{
        'tvDeviceId': _tvDeviceId,
        'tvName': _tvName,
        'tls': _tlsIdentity!.toJson(),
        'keyPair': _tvKeyPair!.toJson(),
      }),
    );
  }

  Future<TvVaultPolicy?> _loadSavedPolicy() async {
    final raw = await _storage.read(_policyKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return TvVaultPolicy.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> _ensureLanServerRunning() async {
    if (!_foreground || _tlsIdentity == null || _tvKeyPair == null) return;
    if (_lanServer != null && _lanServer!.isRunning) return;
    _lanServer = TvLanServer(
      tlsIdentity: _tlsIdentity!,
      tvKeyPair: _tvKeyPair!,
      delegate: this,
      allowLoopbackForTests: allowLoopbackForTests,
      now: _now,
    );
    await _lanServer!.start();
  }

  Future<void> regenerateQr() async {
    _pairingBootGeneration++;
    if (_lanServer == null || !_lanServer!.isRunning) {
      if (enableLanServer) {
        await _ensureLanServerRunning();
      }
    }
    final detected = await _lanHostResolver();
    if (detected != null && detected.isNotEmpty) {
      _lanHost = detected;
    }
    final host = (detected != null && detected.isNotEmpty)
        ? detected
        : (_lanHost ?? '192.168.1.1');
    if (_lanServer != null && _lanServer!.isRunning) {
      activeQr = _lanServer!.generateQrPayload(host: host);
    } else {
      final now = _now();
      activeQr = TvPairingQrPayload(
        version: TvPairingQrPayload.currentVersion,
        host: host,
        port: 0,
        sessionId: TvCrypto.randomTokenBase64Url(12),
        certFingerprint: _tlsIdentity?.sha256Fingerprint ?? '0' * 64,
        challenge: TvCrypto.randomTokenBase64Url(24),
        expiresAtEpochMs: now
            .add(const Duration(seconds: TvPairingQrPayload.defaultTtlSeconds))
            .millisecondsSinceEpoch,
        tvName: _tvName,
      );
    }
    pendingPairingRequest = null;
    _safeNotify();
  }

  void approvePairingRequest() {
    _lanServer?.approvePendingPairing();
    pendingPairingRequest = null;
    phase = TvSessionPhase.pairing;
    _safeNotify();
  }

  void rejectPairingRequest() {
    _pairingBootGeneration++;
    _lanServer?.rejectPendingPairing();
    pendingPairingRequest = null;
    if (!isPaired) {
      phase = TvSessionPhase.unpaired;
    }
    _safeNotify();
  }

  /// Called when app moves between foreground and background.
  void onAppLifecycleState(bool isForeground) {
    _foreground = isForeground;
    if (!isForeground) {
      pinLock.lockAll();
      unawaited(DeviceModeService.setSecureScreen(false));
      if (_lanServer != null) {
        unawaited(_lanServer!.stop());
      }
      _revocationEvents.add(null);
      _safeNotify();
    } else if (enableLanServer) {
      unawaited(_resumeLanServer());
    }
  }

  Future<void> _resumeLanServer() async {
    await _ensureLanServerRunning();
    if (_disposed || !_foreground) return;
    if (!isPaired &&
        (phase == TvSessionPhase.unpaired ||
            phase == TvSessionPhase.pairing)) {
      final server = _lanServer;
      if (server == null ||
          server.activeQr == null ||
          activeQr == null ||
          activeQr!.port != server.boundPort) {
        phase = TvSessionPhase.unpaired;
        await regenerateQr();
      }
    }
  }

  @override
  void onPairingRequest(TvIncomingPairingRequest request) {
    pendingPairingRequest = request;
    _safeNotify();
  }

  @override
  void onPairingCancelled(String sessionId) {
    if (pendingPairingRequest?.sessionId == sessionId) {
      pendingPairingRequest = null;
    }
    if (!isPaired) {
      phase = TvSessionPhase.unpaired;
    }
    _safeNotify();
  }

  @override
  Future<void> onPairingCommit({
    required String controllerPublicKeyBase64,
    required int apiId,
    required String apiHash,
  }) async {
    _authorizedControllerPubKey = controllerPublicKeyBase64;
    await _storage.write(
      _tvApiCredsKey,
      jsonEncode(<String, dynamic>{'apiId': apiId, 'apiHash': apiHash}),
    );
    _linkSequence = 0;
    _tdlibPairState = const TvTdlibPairState(authState: 'starting');
    phase = TvSessionPhase.pairing;
    _safeNotify();

    // Start TDLib asynchronously so POST /pair/commit returns HTTP 200 right
    // away instead of hitting the mobile client's 8s HTTP timeout on cold start.
    final gen = ++_pairingBootGeneration;
    unawaited(_bootTdlibForPairing(gen: gen, apiId: apiId, apiHash: apiHash));
  }

  Future<void> _bootTdlibForPairing({
    required int gen,
    required int apiId,
    required String apiHash,
  }) async {
    if (_disposed || gen != _pairingBootGeneration) return;
    try {
      if (_startTdlibForPairingOverride != null) {
        await _startTdlibForPairingOverride(apiId: apiId, apiHash: apiHash);
      } else {
        await _startTvTdlib(apiId: apiId, apiHash: apiHash);
        if (_disposed || gen != _pairingBootGeneration) return;
        await _auth?.requestQrCodeAuthentication();
      }
    } catch (e) {
      if (_disposed || gen != _pairingBootGeneration) return;
      _tdlibPairState = TvTdlibPairState(
        authState: 'error',
        error: e.toString(),
      );
      _safeNotify();
    }
  }

  @override
  Future<String?> onPairing2faPassword(String password) async {
    final auth = _auth;
    if (auth == null) return 'TDLib chưa sẵn sàng.';
    try {
      await auth.submitPassword(password);
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  @override
  Future<({bool ok, String? error})> onPairingComplete({
    required TvVaultPolicy policy,
    required int expectedAccountId,
  }) async {
    final td = _td;
    if (td == null || _auth?.current != tg.AuthState.ready) {
      return (ok: false, error: 'tdlib_not_ready');
    }
    try {
      final me = await td.send({'@type': 'getMe'});
      final actualId = (me['id'] as num?)?.toInt();
      if (actualId == null || actualId != expectedAccountId) {
        await _rollbackFailedPairing();
        return (ok: false, error: 'account_mismatch');
      }

      // Atomically persist pairing credentials + initial policy.
      final normalizedPolicy = TvVaultPolicy(
        accountId: expectedAccountId,
        tvDeviceId: _tvDeviceId,
        tvName: policy.tvName,
        version: policy.version,
        allowedVaultIds: policy.allowedVaultIds,
        lockedVaultIds: policy.lockedVaultIds,
        pinHash: policy.pinHash,
        updatedAtMs: _now().millisecondsSinceEpoch,
      );
      _accountId = expectedAccountId;
      _tvName = normalizedPolicy.tvName;
      policyGuard.updatePolicy(normalizedPolicy);
      await _storage.write(_controllerPubKey, _authorizedControllerPubKey ?? '');
      await _storage.write(_policyKey, jsonEncode(normalizedPolicy.toJson()));

      // Kick off initial vault discovery & scan asynchronously so the mobile
      // pairing wizard receives HTTP 200 immediately instead of timing out.
      unawaited(_syncAllowedVaultsReadOnly());
      return (ok: true, error: null);
    } catch (e) {
      await _rollbackFailedPairing();
      return (ok: false, error: e.toString());
    }
  }

  Future<void> _rollbackFailedPairing() async {
    _pairingBootGeneration++;
    try {
      await _auth?.logOut();
    } catch (_) {}
    await _closeTdResources();
    _authorizedControllerPubKey = null;
    await _storage.delete(_tvApiCredsKey);
    await _storage.delete(_controllerPubKey);
    await _storage.delete(_policyKey);
    policyGuard.clearPolicy();
    _tdlibPairState = const TvTdlibPairState(authState: 'loggedOut');
    phase = TvSessionPhase.unpaired;
    await regenerateQr();
  }

  Future<void> _startTvTdlib({
    required int apiId,
    required String apiHash,
  }) async {
    await _closeTdResources();
    final tdDir = Directory(p.join(_tvRootPath!, 'td'))
      ..createSync(recursive: true);
    final filesDir = Directory(p.join(tdDir.path, 'files'))
      ..createSync(recursive: true);
    final keyStore = TdDbKeyStore();
    final dbKey = await keyStore.loadOrCreate(tdDir, accountId: 'tv_$_tvDeviceId');

    final td = await TdClient.start(
      activeClientsFilePath: p.join(_tvRootPath!, '.td_active_clients.json'),
    );
    final auth = tg.AuthService(
      td,
      apiId: apiId,
      apiHash: apiHash,
      databaseDirectory: tdDir.path,
      filesDirectory: filesDir.path,
      databaseEncryptionKey: dbKey,
      legacySetTdlibParameters: td.legacySetTdlibParameters,
    );
    _td = td;
    _auth = auth;

    _qrLinkSub = auth.qrConfirmationLinks.listen((link) {
      _linkSequence++;
      _tdlibPairState = TvTdlibPairState(
        authState: 'waitOtherDeviceConfirmation',
        qrLink: link,
        linkSequence: _linkSequence,
        linkExpiresAtEpochMs: _now()
            .add(const Duration(seconds: _tdlibLinkTtlSeconds))
            .millisecondsSinceEpoch,
      );
      _safeNotify();
    });

    _authSub = auth.states.listen((st) {
      switch (st) {
        case tg.AuthState.waitPassword:
          _tdlibPairState = const TvTdlibPairState(authState: 'waitPassword');
        case tg.AuthState.ready:
          _tdlibPairState = const TvTdlibPairState(authState: 'ready');
        case tg.AuthState.loggedOut:
          _tdlibPairState = const TvTdlibPairState(authState: 'loggedOut');
        case tg.AuthState.waitOtherDeviceConfirmation:
          break;
        default:
          break;
      }
      _safeNotify();
    });

    await auth.init();

    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      sqfliteFfiInit();
      _dbFactory = databaseFactoryFfi;
    } else {
      _dbFactory = databaseFactory;
    }
    _primaryDb = await IndexDb.open(
      _dbFactory!,
      p.join(_tvRootPath!, 'primary_index.db'),
    );
    _primaryChannel = ChannelService(td, _primaryDb!);
    _coverCacheService = CoverCacheService(
      td: td,
      cacheRootPath: p.join(_tvRootPath!, 'covers'),
    );
    _tvencKeyService = TvencKeyService(
      storage: _storage,
      accountKeyScope: 'tv_$_tvDeviceId',
    );
    _offlineThumbnailService = OfflineThumbnailService(
      td: td,
      thumbRootDir: p.join(_tvRootPath!, 'offline_thumbnails'),
      keyService: _tvencKeyService!,
      frameCapturer: _captureTvVideoFrame,
      remoteFailureCooldown: const Duration(minutes: 5),
    );
  }

  /// TV-lightweight frame extractor: uses only Android's background
  /// `MediaMetadataRetriever` and never spawns a headless `media_kit` software
  /// `Player` on the TV main thread.
  static Future<Uint8List?> _captureTvVideoFrame(String mediaUri) {
    return OfflineThumbnailService.tryExtractNativeVideoThumbnail(
      mediaUri,
      maxSide: 320,
    );
  }

  Future<void> _bootPairedTelegramSession() async {
    final credsRaw = await _storage.read(_tvApiCredsKey);
    if (credsRaw == null || credsRaw.isEmpty) {
      await _rollbackFailedPairing();
      return;
    }
    final creds = jsonDecode(credsRaw) as Map;
    final apiId = (creds['apiId'] as num?)?.toInt() ?? 0;
    final apiHash = creds['apiHash']?.toString() ?? '';
    if (apiId <= 0 || apiHash.isEmpty) {
      await _rollbackFailedPairing();
      return;
    }
    phase = TvSessionPhase.syncing;
    _safeNotify();
    await _startTvTdlib(apiId: apiId, apiHash: apiHash);
    if (_auth?.current != tg.AuthState.ready) {
      // Session expired/revoked on Telegram — return safely to unpaired QR.
      await onUnlink();
      return;
    }
    final me = await _td!.send({'@type': 'getMe'});
    final actualId = (me['id'] as num?)?.toInt();
    final savedPolicy = policyGuard.policy;
    if (actualId == null ||
        savedPolicy == null ||
        actualId != savedPolicy.accountId) {
      await onUnlink();
      return;
    }
    _accountId = actualId;
    await _syncAllowedVaultsReadOnly();
  }

  /// Read-only vault discovery & initial selection. Never creates a channel.
  Future<void> _syncAllowedVaultsReadOnly() async {
    final td = _td;
    final pChannel = _primaryChannel;
    final pDb = _primaryDb;
    if (td == null || pChannel == null || pDb == null) return;
    final gen = policyGuard.policyGeneration;
    _syncStageMessage = 'Đang tìm danh sách Vault...';
    _scannedCount = 0;
    phase = TvSessionPhase.syncing;
    _safeNotify();

    final primaryId = await pChannel.findPrimaryVaultChatIdReadOnly();
    if (!_isGenCurrent(gen)) return;

    final accessible = <TvAccessibleVault>[];
    final policy = policyGuard.policy;
    if (policy == null) {
      phase = TvSessionPhase.unpaired;
      _safeNotify();
      return;
    }

    if (primaryId != null) {
      _primaryVaultChatId = primaryId;
      try {
        final chat = await td.send({'@type': 'getChat', 'chat_id': primaryId});
        final t = (chat['title'] as String?)?.trim();
        if (t != null && t.isNotEmpty) _primaryVaultTitle = t;
      } catch (_) {}
      if (policy.allowedVaultIds.contains(primaryId)) {
        accessible.add(TvAccessibleVault(
          chatId: primaryId,
          title: _primaryVaultTitle,
          isOwner: true,
          isPrimary: true,
          accessLevel: policy.accessLevelFor(primaryId),
        ));
      }
    }

    _sharedVaultManager = SharedVaultManager(
      td: td,
      ownChatId: primaryId ?? 0,
      userDataPath: _tvRootPath!,
      dbFactory: _dbFactory!,
    );
    await _sharedVaultManager!.discover();
    if (!_isGenCurrent(gen)) return;

    for (final v in _sharedVaultManager!.discoveredVaults) {
      if (!policy.allowedVaultIds.contains(v.chatId)) continue;
      accessible.add(TvAccessibleVault(
        chatId: v.chatId,
        title: v.title,
        isOwner: v.isOwner,
        isPrimary: false,
        accessLevel: policy.accessLevelFor(v.chatId),
      ));
    }

    // Directly resolve any explicitly allowed vault IDs not yet returned by discover().
    final seenIds = accessible.map((v) => v.chatId).toSet();
    for (final allowedId in policy.allowedVaultIds) {
      if (seenIds.contains(allowedId)) continue;
      try {
        final chat = await td.send({'@type': 'getChat', 'chat_id': allowedId});
        final type = chat['type'] as Map<String, dynamic>?;
        if (type?['@type'] != 'chatTypeSupergroup' ||
            type?['is_channel'] != true) {
          continue;
        }
        var isOwner = false;
        try {
          final sg = await td.send({
            '@type': 'getSupergroup',
            'supergroup_id': type!['supergroup_id'],
          });
          final status = sg['status'] as Map<String, dynamic>?;
          if (status != null) {
            if (isRemovedSupergroupStatus(status)) continue;
            isOwner = isCreatorSupergroupStatus(status);
          }
        } catch (_) {}
        final t = (chat['title'] as String?)?.trim();
        accessible.add(TvAccessibleVault(
          chatId: allowedId,
          title: (t != null && t.isNotEmpty) ? t : 'Vault $allowedId',
          isOwner: isOwner,
          isPrimary: allowedId == primaryId,
          accessLevel: policy.accessLevelFor(allowedId),
        ));
        seenIds.add(allowedId);
      } catch (_) {}
    }

    _allowedVaults = accessible;
    final lastId = _accountId != null
        ? await historyStore?.getLastActiveVault(_accountId!)
        : null;
    final chosen = policyGuard.resolveInitialVaultChatId(
      lastActiveChatId: lastId,
      accessibleChatIds: accessible.map((v) => v.chatId).toSet(),
    );

    if (chosen != null) {
      final level = policy.accessLevelFor(chosen);
      final chosenTitle = accessible
          .firstWhere((v) => v.chatId == chosen,
              orElse: () => accessible.first)
          .title;
      if (level == TvVaultAccessLevel.open) {
        _syncStageMessage = 'Đang đồng bộ $chosenTitle...';
        _scannedCount = 0;
        _safeNotify();
        await openVault(chosen);
      } else {
        // Vault is PIN-locked: remember selection, keep entries empty until PIN.
        _activeVaultChatId = chosen;
        _activeVaultTitle = chosenTitle;
        _activeEntries = const <VaultEntry>[];
        _continueWatching = const <TvWatchHistoryEntry>[];
        await DeviceModeService.setSecureScreen(true);
      }
    } else {
      _activeVaultChatId = null;
      _activeEntries = const <VaultEntry>[];
      _continueWatching = const <TvWatchHistoryEntry>[];
      await DeviceModeService.setSecureScreen(false);
    }

    phase = TvSessionPhase.ready;
    _safeNotify();
  }

  bool _isGenCurrent(int gen) => !_disposed && gen == policyGuard.policyGeneration;

  /// Opens a vault ONLY if authorized by [policyGuard].
  /// Returns the [TvAccessDecision] so UI knows whether to open PIN pad.
  Future<TvAccessDecision> openVault(int chatId) async {
    final decision = policyGuard.evaluate(chatId);
    if (decision != TvAccessDecision.allowed) {
      return decision;
    }
    // Switching vault re-locks any previously unlocked locked vault.
    if (_activeVaultChatId != null && _activeVaultChatId != chatId) {
      if (pinLock.unlockedVaultChatId != chatId) {
        pinLock.lockAll();
      }
    }
    final gen = policyGuard.policyGeneration;
    final info = _allowedVaults.where((v) => v.chatId == chatId).firstOrNull;
    _activeVaultChatId = chatId;
    _activeVaultTitle = info?.title ?? 'Vault';
    _loadingVault = true;
    _scannedCount = 0;
    _syncStageMessage = 'Đang đồng bộ $_activeVaultTitle...';
    _activeEntries = const <VaultEntry>[];
    _continueWatching = const <TvWatchHistoryEntry>[];
    _safeNotify();

    final isLocked =
        policyGuard.policy?.accessLevelFor(chatId) == TvVaultAccessLevel.pinLocked;
    await DeviceModeService.setSecureScreen(isLocked);

    try {
      if (chatId == _primaryVaultChatId && _primaryChannel != null && _primaryDb != null) {
        await _primaryChannel!.scanHistory(
          chatId,
          onProgress: (n) {
            if (_isGenCurrent(gen)) {
              _scannedCount = n;
              _safeNotify();
            }
          },
        );
        if (!policyGuard.isResultStillValid(chatId: chatId, generation: gen)) {
          return TvAccessDecision.denied;
        }
        _activeEntries = await _primaryDb!.getAll();
      } else if (_sharedVaultManager != null) {
        await _sharedVaultManager!.scanVault(
          chatId,
          onProgress: (n) {
            if (_isGenCurrent(gen)) {
              _scannedCount = n;
              _safeNotify();
            }
          },
          isCancelled: () =>
              !policyGuard.isResultStillValid(chatId: chatId, generation: gen),
        );
        if (!policyGuard.isResultStillValid(chatId: chatId, generation: gen)) {
          return TvAccessDecision.denied;
        }
        _activeEntries = await _sharedVaultManager!.getAllEntries(chatId);
      }
      if (!policyGuard.isResultStillValid(chatId: chatId, generation: gen)) {
        return TvAccessDecision.denied;
      }
      if (_accountId != null && historyStore != null) {
        await historyStore!.setLastActiveVault(_accountId!, chatId);
        _continueWatching = await historyStore!.getContinueWatching(
          accountId: _accountId!,
          chatId: chatId,
        );
      }
      return TvAccessDecision.allowed;
    } finally {
      if (!_disposed && gen == policyGuard.policyGeneration) {
        _loadingVault = false;
        _safeNotify();
      }
    }
  }

  /// Unlocks a PIN-locked vault and immediately opens it.
  Future<TvPinVerifyResult> unlockAndOpenVault(
    int chatId,
    String candidatePin,
  ) async {
    final result = await pinLock.verifyAndUnlock(
      chatId: chatId,
      candidatePin: candidatePin,
      pinHash: policyGuard.policy?.pinHash,
    );
    if (result.status == TvPinVerifyStatus.unlocked) {
      await openVault(chatId);
    }
    return result;
  }

  /// Saves watch progress only if the vault is still authorized.
  Future<void> saveWatchProgress(TvWatchHistoryEntry entry) async {
    if (policyGuard.evaluate(entry.chatId) != TvAccessDecision.allowed) return;
    await historyStore?.saveProgress(entry);
    if (_activeVaultChatId == entry.chatId && _accountId == entry.accountId) {
      _continueWatching = await historyStore?.getContinueWatching(
            accountId: entry.accountId,
            chatId: entry.chatId,
          ) ??
          const <TvWatchHistoryEntry>[];
      _safeNotify();
    }
  }

  @override
  Future<TvRemoteStatus> onApplyConfig(TvConfigUpdateCommand command) async {
    final current = policyGuard.policy;
    if (current == null) {
      throw StateError('TV is not paired');
    }

    // Idempotent duplicate handling or stale version rejection.
    if (command.operationId == _lastAppliedOperationId ||
        command.version <= current.version) {
      return TvRemoteStatus(
        tvDeviceId: _tvDeviceId,
        tvName: _tvName,
        accountId: current.accountId,
        policyVersion: current.version,
        allowedCount: current.allowedVaultIds.length,
        lockedCount: current.lockedVaultIds.length,
        ready: isReady,
      );
    }

    final pinChanged = command.pinHash != null || command.clearPin;
    final nextPolicy = current.copyWith(
      tvName: command.tvName,
      version: command.version,
      allowedVaultIds: command.allowedVaultIds,
      lockedVaultIds: command.lockedVaultIds,
      pinHash: command.pinHash,
      clearPinHash: command.clearPin,
      updatedAtMs: _now().millisecondsSinceEpoch,
    );

    final revokedIds = policyGuard.updatePolicy(nextPolicy);
    _tvName = nextPolicy.tvName;
    _lastAppliedOperationId = command.operationId;
    await _storage.write(_policyKey, jsonEncode(nextPolicy.toJson()));
    await _storage.write(_lastOpIdKey, command.operationId);

    if (pinChanged) {
      await pinLock.resetForPinChange();
    }

    // Purge local history & cache for revoked vaults.
    for (final revokedId in revokedIds) {
      if (_accountId != null) {
        await historyStore?.purgeVault(accountId: _accountId!, chatId: revokedId);
      }
      _revocationEvents.add(revokedId);
    }

    // Stop active playback if active vault was revoked or newly locked.
    final activeId = _activeVaultChatId;
    if (activeId != null &&
        (revokedIds.contains(activeId) ||
            nextPolicy.accessLevelFor(activeId) != TvVaultAccessLevel.open)) {
      _activeEntries = const <VaultEntry>[];
      _continueWatching = const <TvWatchHistoryEntry>[];
      _revocationEvents.add(activeId);
    }

    await _syncAllowedVaultsReadOnly();
    return TvRemoteStatus(
      tvDeviceId: _tvDeviceId,
      tvName: _tvName,
      accountId: nextPolicy.accountId,
      policyVersion: nextPolicy.version,
      allowedCount: nextPolicy.allowedVaultIds.length,
      lockedCount: nextPolicy.lockedVaultIds.length,
      ready: isReady,
    );
  }

  @override
  Future<TvUnlinkResult> onUnlink() async {
    _pairingBootGeneration++;
    _revocationEvents.add(null);
    pinLock.lockAll();
    policyGuard.clearPolicy();
    _activeEntries = const <VaultEntry>[];
    _continueWatching = const <TvWatchHistoryEntry>[];
    _allowedVaults = const <TvAccessibleVault>[];
    _activeVaultChatId = null;
    await DeviceModeService.setSecureScreen(false);

    bool telegramLoggedOut = false;
    try {
      if (_auth != null) {
        await _auth!.logOut().timeout(const Duration(seconds: 5));
        telegramLoggedOut = true;
      }
    } catch (_) {
      telegramLoggedOut = false;
    }

    await _closeTdResources();

    bool localWiped = false;
    try {
      await historyStore?.clearAll();
      await _storage.delete(_policyKey);
      await _storage.delete(_controllerPubKey);
      await _storage.delete(_tvApiCredsKey);
      await _storage.delete(_lastOpIdKey);
      _authorizedControllerPubKey = null;
      _lastAppliedOperationId = null;
      if (_tvRootPath != null) {
        final root = Directory(_tvRootPath!);
        if (root.existsSync()) {
          await root.delete(recursive: true);
        }
        root.createSync(recursive: true);
      }
      localWiped = true;
    } catch (_) {
      localWiped = false;
    }

    phase = TvSessionPhase.unpaired;
    await regenerateQr();
    return TvUnlinkResult(
      localWiped: localWiped,
      telegramLoggedOut: telegramLoggedOut,
      message: telegramLoggedOut
          ? null
          : 'Không xác nhận được đăng xuất trên Telegram. Hãy kiểm tra mục Thiết bị trong ứng dụng Telegram.',
    );
  }

  /// Remote-only factory reset when the managing phone is lost.
  Future<TvUnlinkResult> factoryResetByRemote() => onUnlink();

  Future<void> _closeTdResources() async {
    await _authSub?.cancel();
    _authSub = null;
    await _qrLinkSub?.cancel();
    _qrLinkSub = null;
    try {
      _offlineThumbnailService?.dispose();
    } catch (_) {}
    _offlineThumbnailService = null;
    _tvencKeyService = null;
    try {
      _coverCacheService?.dispose();
    } catch (_) {}
    _coverCacheService = null;
    try {
      await _sharedVaultManager?.dispose();
    } catch (_) {}
    _sharedVaultManager = null;
    try {
      await _primaryChannel?.dispose();
    } catch (_) {}
    _primaryChannel = null;
    try {
      await _primaryDb?.close();
    } catch (_) {}
    _primaryDb = null;
    try {
      await _auth?.dispose();
    } catch (_) {}
    _auth = null;
    try {
      await _td?.close();
    } catch (_) {}
    _td = null;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_lanServer?.stop());
    unawaited(_closeTdResources());
    unawaited(_revocationEvents.close());
    super.dispose();
  }
}
