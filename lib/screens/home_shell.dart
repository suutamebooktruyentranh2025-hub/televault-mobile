import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:collection/collection.dart' show compareNatural;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/offline_file_record.dart';
import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../models/video_overlay_controller.dart';
import '../providers/app_settings_provider.dart';
import '../providers/app_update_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/shared_vault_provider.dart';
import '../providers/vault_provider.dart';
import '../services/app_secure_storage.dart';
import '../services/cache_manager.dart';
import '../services/cover_cache_service.dart';
import '../services/crypto/encrypted_video_proxy_server.dart';
import '../services/crypto/tvenc_format.dart';
import '../services/crypto/tvenc_key_service.dart';
import '../services/file_export.dart';
import '../services/file_intake.dart';
import '../services/index_db.dart';
import '../services/offline_download_service.dart';
import '../services/offline_thumbnail_service.dart';
import '../services/readers/external_subtitle_loader.dart';
import '../services/shared_vault_manager.dart';
import '../services/telegram/channel_service.dart';
import '../services/telegram/video_source.dart';
import '../services/transfer_service.dart';
import '../services/vault_service.dart';
import '../models/youtube_sync_models.dart';
import '../services/youtube/media_muxer_platform.dart';
import '../services/youtube/native_yt_dlp_engine.dart';
import '../services/youtube/youtube_engine.dart';
import '../services/youtube/youtube_sync_service.dart';
import '../settings/app_settings.dart';
import '../utils/cover_picker.dart';
import '../utils/entry_name.dart';
import '../utils/file_viewer_kind.dart';
import '../utils/random_filename.dart';
import '../utils/trash.dart';
import '../utils/video_subtitle_discovery.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/app_update_banner.dart';
import '../widgets/app_update_modal.dart';
import '../widgets/cover_prefetch_progress_bar.dart';
import '../widgets/crypto/encrypted_upload_dialog.dart';
import '../widgets/crypto/vault_passphrase_dialog.dart';
import '../widgets/drive_sidebar.dart';
import '../widgets/drive_top_bar.dart';
import '../widgets/drop_upload_overlay.dart';
import '../widgets/readers/youtube_video_sheet_host.dart';
import '../widgets/search_results_body.dart';
import '../widgets/text_prompt_dialog.dart';
import '../widgets/upload_activity_panel.dart';
import '../widgets/vault_menu_sheet.dart';
import '../widgets/vault_rescan_dialog.dart';
import '../widgets/vault_search_history.dart';
import '../widgets/vault_transfer_progress_bar.dart';
import 'browser_screen.dart';
import 'downloads_screen.dart';
import 'preview_screen.dart';
import 'readers/cbz_reader_screen.dart';
import 'readers/ebook_reader_screen.dart';
import 'readers/video_player_screen.dart';
import 'settings_screen.dart';
import 'shared_vault_screen.dart';
import 'tags_screen.dart';
import 'transfers_screen.dart';
import 'youtube_sync_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  late final VaultProvider _vaultProvider;
  late final DriveUiProvider _driveUi;
  late final SharedVaultManager _sharedVaultManager;
  late final SharedVaultProvider _sharedVaultProvider;
  late final CoverCacheService _coverCacheService;
  late final OfflineDownloadService _offlineService;
  late final OfflineThumbnailService _offlineThumbService;
  late final TvencKeyService _tvencKeyService;
  late final YoutubeSyncService _youtubeSyncService;
  final VideoOverlayController _videoOverlay = VideoOverlayController();
  int _videoSessionSeq = 0;

  StreamSubscription<void>? _channelSub;
  StreamSubscription<List<SharedMediaFile>>? _shareSub;
  StreamSubscription<void>? _queueSub;
  bool _wakelockActive = false;
  bool _updateDialogScheduled = false;
  bool _tvencUnlocked = false;
  int _switchGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final session = context.read<SessionProvider>();
    _vaultProvider = VaultProvider(
      session.activeVaultDb,
      activeChatId: session.activeVaultChatId,
      activeVaultTitle: session.primaryVaultTitle,
    );
    _driveUi = DriveUiProvider();

    _sharedVaultManager = SharedVaultManager(
      td: session.boot.td,
      ownChatId: session.primaryVaultChatId ?? session.vault!.chatId,
      userDataPath: session.boot.auth.databaseDirectory,
      dbFactory: session.boot.dbFactory,
    );
    _sharedVaultProvider = SharedVaultProvider(
      _sharedVaultManager,
      accountDb: session.accountDb,
    );
    _coverCacheService = CoverCacheService(
      td: session.boot.td,
      cacheRootPath: p.join(session.boot.auth.databaseDirectory, 'covers'),
    );
    _offlineService = OfflineDownloadService(
      accountDb: session.accountDb,
      offlineRootDir: p.join(
        session.boot.auth.databaseDirectory,
        'offline_downloads',
      ),
    );
    _tvencKeyService = TvencKeyService(
      storage: AppSecureStorage(),
      accountKeyScope: '${session.primaryVaultChatId ?? 0}',
      defaultPolicy: TvencAutoLockPolicy.after5Min,
    );
    _tvencKeyService.sessionRevision.addListener(_refreshTvencLockState);
    unawaited(_refreshTvencLockState());
    _youtubeSyncService = YoutubeSyncService(
      accountDb: session.accountDb,
      engine: Platform.isAndroid
          ? NativeYtDlpEngine.android()
          : YoutubeExplodeEngine(),
      muxer: const MethodChannelMediaMuxer(),
      stagingRootProvider: () async => Directory(
        p.join(session.boot.auth.databaseDirectory, 'youtube_staging'),
      ),
      resolveVault: (chatId) async {
        if (chatId == session.primaryVaultChatId) {
          return session.primaryVault ?? session.vault;
        }
        if (chatId == session.activeVaultChatId) {
          return session.vault;
        }
        final owned = await _sharedVaultManager.openOwnedVault(
          chatId,
          session.queue,
          legacyTdApi: session.boot.legacyTdApi,
          botUploadPool: session.botUploadPool,
        );
        if (owned != null) return owned.vault;
        return _sharedVaultManager.ensureWritableSharedVault(
          chatId,
          session.queue,
          legacyTdApi: session.boot.legacyTdApi,
          botUploadPool: session.botUploadPool,
        );
      },
      resolveMasterSecret: (chatId) async {
        if (!mounted) return null;
        final ok = await ensureVaultPassphraseConfigured(
          context,
          keyService: _tvencKeyService,
          primaryChatId: chatId,
        );
        if (!ok || !mounted) return null;
        return _tvencKeyService.tryResolveMasterSecretForChat(chatId);
      },
      enableWakelock: Platform.isAndroid || Platform.isIOS,
    );
    unawaited(_youtubeSyncService.init());
    _offlineThumbService = OfflineThumbnailService(
      imageCache: PaintingBinding.instance.imageCache,
      td: session.boot.td,
      thumbRootDir: p.join(
        session.boot.auth.databaseDirectory,
        'offline_thumbnails',
      ),
      keyService: _tvencKeyService,
    );
    unawaited(_offlineService.refresh());

    _vaultProvider.refresh();
    _channelSub = session.channel!.changes.stream.listen((_) => _vaultProvider.refresh());
    _queueSub = session.queue.changes.stream.listen((_) {
      _syncWakelock(session.queue.hasActiveTasks);
    });
    _syncWakelock(session.queue.hasActiveTasks);
    unawaited(_restoreLastActiveVault());

    if (Platform.isAndroid || Platform.isIOS) {
      _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen((files) {
        unawaited(_handleIncomingSharedFiles(session, files));
      });
      unawaited(
        ReceiveSharingIntent.instance
            .getInitialMedia()
            .then((files) => _handleIncomingSharedFiles(session, files))
            .catchError((_) {}),
      );
    }
  }

  Future<void> _handleIncomingSharedFiles(
    SessionProvider session,
    List<SharedMediaFile> files,
  ) async {
    final vault = session.vault;
    if (vault == null || files.isEmpty) return;
    for (final f in files) {
      try {
        final staged = await stageLocalFile(f.path);
        final dest = destPathFor(f.path, destFolder: '/');
        vault.enqueueUpload(File(staged), dest);
      } catch (_) {}
    }
  }

  void _syncWakelock(bool active) {
    if (_wakelockActive == active) return;
    _wakelockActive = active;
    unawaited(_setWakelock(active));
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_tvencKeyService.onAppResumed());
      unawaited(context.read<AppUpdateProvider?>()?.maybeCheckUpdateAfterResume());
      if (mounted) {
        final session = context.read<SessionProvider?>();
        if (session != null && session.hasBoot) {
          unawaited(
            session.boot.td
                .send({
                  '@type': 'setNetworkType',
                  'type': {'@type': 'networkTypeOther'},
                })
                .then<void>((_) {}, onError: (_) {}),
          );
        }
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_tvencKeyService.onAppBackgrounded());
    }
  }

  Future<void> _refreshTvencLockState() async {
    _videoOverlay.handleVaultLockEpoch(_tvencKeyService.lockEpoch);
    bool unlocked = false;
    try {
      unlocked = await _tvencKeyService.isUnlocked();
    } catch (_) {
      unlocked = false;
    }
    if (!mounted || unlocked == _tvencUnlocked) return;
    setState(() => _tvencUnlocked = unlocked);
  }

  Future<void> _toggleVaultLock() async {
    final s = context.read<AppSettingsProvider>().labels;
    if (_tvencUnlocked) {
      await _tvencKeyService.lockDevice();
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(s['tvenc_settings_locked_snack']!),
        ),
      );
      return;
    }
    final session = context.read<SessionProvider>();
    final chatId =
        session.activeVaultChatId ?? session.primaryVaultChatId ?? 0;
    final ok = await ensureVaultPassphraseConfigured(
      context,
      keyService: _tvencKeyService,
      primaryChatId: chatId,
    );
    if (!mounted || !ok) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(s['tvenc_vault_unlocked_snack']!),
      ),
    );
  }

  @override
  void dispose() {
    _closeStream?.call();
    WidgetsBinding.instance.removeObserver(this);
    _channelSub?.cancel();
    _shareSub?.cancel();
    _queueSub?.cancel();
    _tvencKeyService.sessionRevision.removeListener(_refreshTvencLockState);
    _sharedVaultProvider.dispose();
    _coverCacheService.dispose();
    _offlineService.dispose();
    _offlineThumbService.dispose();
    _tvencKeyService.dispose();
    _youtubeSyncService.dispose();
    _videoOverlay.dispose();
    unawaited(_sharedVaultManager.dispose());
    _vaultProvider.dispose();
    _driveUi.dispose();
    unawaited(_setWakelock(false));
    super.dispose();
  }

  List<SharedVaultInfo> _ownedVaults(
    SessionProvider session,
    SharedVaultProvider sv,
  ) {
    final primaryId = session.primaryVaultChatId ?? session.activeVaultChatId;
    return [
      if (primaryId != null)
        SharedVaultInfo(
          primaryId,
          session.primaryVaultTitle,
          canWrite: true,
          isOwner: true,
        ),
      ...sv.ownedExtraVaults,
    ];
  }

  List<YoutubeVaultOption> _youtubeVaultOptions(
    SessionProvider session,
    SharedVaultProvider sv,
  ) {
    final seen = <int>{};
    final out = <YoutubeVaultOption>[];
    for (final v in _ownedVaults(session, sv)) {
      if (seen.add(v.chatId)) {
        out.add(YoutubeVaultOption(
          chatId: v.chatId,
          title: v.title,
          isShared: false,
        ));
      }
    }
    for (final v in sv.vaults.where((v) => v.canWrite)) {
      if (seen.add(v.chatId)) {
        out.add(YoutubeVaultOption(
          chatId: v.chatId,
          title: v.title,
          isShared: true,
        ));
      }
    }
    return out;
  }

  Future<void> _openYoutubeFolder(int targetChatId, String folderPath) async {
    final normalized = normalizeYoutubeDestFolder(folderPath);
    FocusManager.instance.primaryFocus?.unfocus();
    _driveUi.clearSearch();
    _driveUi.clearSelection();
    if (_sharedVaultProvider.vaults.any((v) => v.chatId == targetChatId)) {
      _driveUi.setSection(DriveSection.sharedVaults);
      await _sharedVaultProvider.openVault(targetChatId);
      if (!mounted) return;
      await _sharedVaultProvider.goTo(normalized);
      await _sharedVaultProvider.refreshActiveVault();
      return;
    }
    final session = context.read<SessionProvider>();
    if (targetChatId != 0 && targetChatId != session.activeVaultChatId) {
      await _switchOwnedVault(targetChatId);
      if (!mounted) return;
    }
    _driveUi.setSection(DriveSection.vault);
    await _vaultProvider.goTo(normalized);
  }

  void _bindActiveChannelListener(SessionProvider session) {
    _channelSub?.cancel();
    final ch = session.channel;
    if (ch != null) {
      _channelSub = ch.changes.stream.listen((_) => _vaultProvider.refresh());
    }
  }

  void _prepareVaultSwitch() {
    FocusManager.instance.primaryFocus?.unfocus();
    _driveUi.resetForVaultSwitch();
  }

  Future<void> _restoreLastActiveVault() async {
    final session = context.read<SessionProvider>();
    final savedChatId = await session.accountDb.getLastActiveVaultChatId();
    if (!mounted ||
        savedChatId == null ||
        savedChatId == session.primaryVaultChatId ||
        _switchGeneration != 0) {
      return;
    }
    await _sharedVaultProvider.ensureDiscovered();
    if (!mounted || _switchGeneration != 0) return;
    final stillOwned = _sharedVaultProvider.ownedExtraVaults
        .any((v) => v.chatId == savedChatId);
    if (!stillOwned) return;
    await _switchOwnedVault(savedChatId, persist: false);
  }

  Future<void> _switchOwnedVault(int chatId, {bool persist = true}) async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    if (chatId == session.activeVaultChatId &&
        (chatId == session.primaryVaultChatId || _vaultProvider.syncing)) {
      _prepareVaultSwitch();
      return;
    }
    final gen = ++_switchGeneration;
    try {
      if (chatId == session.primaryVaultChatId) {
        _prepareVaultSwitch();
        session.activatePrimaryVault();
        _bindActiveChannelListener(session);
        if (persist) {
          unawaited(session.accountDb.setLastActiveVaultChatId(chatId));
        }
        await _vaultProvider.switchVault(
          session.accountDb,
          chatId: chatId,
          title: session.primaryVaultTitle,
        );
      } else {
        final owned = await _sharedVaultManager.openOwnedVault(
          chatId,
          session.queue,
          legacyTdApi: session.boot.legacyTdApi,
          botUploadPool: session.botUploadPool,
        );
        if (!mounted || gen != _switchGeneration) return;
        if (owned == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                settings.t('action_failed', {'error': 'Vault not available'}),
              ),
            ),
          );
          return;
        }
        final title = _sharedVaultProvider.ownedExtraVaults
                .where((v) => v.chatId == chatId)
                .firstOrNull
                ?.title ??
            'Vault $chatId';
        _prepareVaultSwitch();
        session.activateOwnedVault(
          vaultService: owned.vault,
          channelService: owned.channel,
          db: owned.db,
        );
        _bindActiveChannelListener(session);
        if (persist) {
          unawaited(session.accountDb.setLastActiveVaultChatId(chatId));
        }
        await _vaultProvider.switchVault(
          owned.db,
          chatId: chatId,
          title: title,
        );
        if (!mounted || gen != _switchGeneration) return;
        if (owned.needsScan) {
          unawaited(_syncOwnedVaultInBackground(chatId, gen));
        }
      }
    } catch (e) {
      if (!mounted || gen != _switchGeneration) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('action_failed', {'error': '$e'}))),
      );
    }
  }

  Future<void> _syncOwnedVaultInBackground(int chatId, int gen) async {
    final settings = context.read<AppSettingsProvider>();
    _vaultProvider.setSyncing(true, scanned: 0);
    var lastRefresh = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      await _sharedVaultManager.scanVault(
        chatId,
        onProgress: (n) {
          if (!mounted || gen != _switchGeneration) return;
          _vaultProvider.setSyncing(true, scanned: n);
          final now = DateTime.now();
          if (_vaultProvider.allEntries.isEmpty ||
              now.difference(lastRefresh).inMilliseconds >= 300) {
            lastRefresh = now;
            unawaited(_vaultProvider.refresh());
          }
        },
      );
      if (!mounted || gen != _switchGeneration) return;
      await _vaultProvider.refresh();
      _vaultProvider.setSyncing(false);
    } catch (e) {
      if (!mounted || gen != _switchGeneration) return;
      _vaultProvider.setSyncing(false, error: '$e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('action_failed', {'error': '$e'}))),
      );
    } finally {
      if (mounted && gen == _switchGeneration && _vaultProvider.syncing) {
        _vaultProvider.setSyncing(false);
      }
    }
  }

  Future<void> _createOwnedVault() async {
    final settings = context.read<AppSettingsProvider>();
    final name = await showTextPromptDialog(
      context,
      title: settings.t('vault_create_title'),
      validator: (v) {
        final key = validateVaultEntryName(v);
        return key == null ? null : settings.t(key);
      },
    );
    if (!mounted || name == null || name.trim().isEmpty) return;
    try {
      final created = await _sharedVaultProvider.createOwnedVault(name.trim());
      if (!mounted) return;
      await _switchOwnedVault(created.chatId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            settings.t('vault_created_snack', {'name': created.title}),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('action_failed', {'error': '$e'}))),
      );
    }
  }

  bool get _isInWritableSharedVault =>
      _driveUi.section == DriveSection.sharedVaults &&
      _sharedVaultProvider.activeVault?.canWrite == true;

  Future<VaultService?> _activeUploadVault() async {
    final session = context.read<SessionProvider>();
    if (_driveUi.section == DriveSection.sharedVaults) {
      final active = _sharedVaultProvider.activeVault;
      if (active == null || !active.canWrite) return null;
      return _sharedVaultManager.ensureWritableSharedVault(
        active.chatId,
        session.queue,
        legacyTdApi: session.boot.legacyTdApi,
        botUploadPool: session.botUploadPool,
      );
    }
    return session.vault;
  }

  String get _activeUploadFolder => _driveUi.section == DriveSection.sharedVaults
      ? _sharedVaultProvider.currentFolder
      : _vaultProvider.currentFolder;

  bool _isUnencryptedVideoName(String pathOrName) {
    final lower = pathOrName.toLowerCase();
    if (lower.endsWith('.tvenc')) return false;
    return viewerKindOf(pathOrName) == ViewerKind.video;
  }

  Future<({bool encrypt, bool randomizeNames, Uint8List? masterSecret})?>
      _promptUploadOptions(
    List<(String local, String dest)> items, {
    required VaultService vault,
  }) async {
    if (!mounted) return null;

    var totalBytes = 0;
    var videoCount = 0;
    final fileNames = <String>[];
    for (final (local, dest) in items) {
      fileNames.add(dest.substring(dest.lastIndexOf('/') + 1));
      if (_isUnencryptedVideoName(dest)) videoCount++;
      try {
        totalBytes += await File(local).length();
      } catch (_) {}
    }
    if (!mounted) return null;

    final options = await showUploadOptionsDialog(
      context,
      fileNames: fileNames,
      videoCount: videoCount,
      totalBytes: totalBytes,
      destFolder: _activeUploadFolder,
    );
    if (options == null) return null;
    final shouldEncrypt = options.encryptVideos && videoCount > 0;
    if (!shouldEncrypt) {
      return (
        encrypt: false,
        randomizeNames: options.randomizeNames,
        masterSecret: null,
      );
    }

    if (!mounted) return null;
    final ok = await ensureVaultPassphraseConfigured(
      context,
      keyService: _tvencKeyService,
      primaryChatId: vault.chatId,
    );
    if (!ok || !mounted) return null;

    final masterSecret =
        await _tvencKeyService.tryResolveMasterSecretForChat(vault.chatId);
    if (masterSecret == null) return null;
    return (
      encrypt: true,
      randomizeNames: options.randomizeNames,
      masterSecret: masterSecret,
    );
  }

  Future<void> _enqueueUploads(
    List<(String, String)> picked, {
    VaultService? targetVault,
  }) async {
    if (picked.isEmpty) return;
    final session = context.read<SessionProvider>();
    final initialVault = targetVault ?? session.vault;
    if (initialVault == null) return;

    final decision = await _promptUploadOptions(
      picked,
      vault: initialVault,
    );
    if (decision == null) {
      for (final (local, _) in picked) {
        unawaited(cleanupStagedFile(local));
      }
      return;
    }

    final masterSecret = decision.masterSecret;
    final usedPaths = <String>{};
    var queued = 0;
    try {
      for (final (local, rawDest) in picked) {
        if (!mounted) return;
        final dest = decision.randomizeNames
            ? generateRandomVaultPath(rawDest, usedPaths: usedPaths)
            : rawDest;
        final vault = targetVault ?? session.vault;
        if (vault == null) return;
        final shouldEncrypt =
            decision.encrypt && _isUnencryptedVideoName(dest);
        String? fileSha;
        if (!shouldEncrypt) {
          fileSha = await computeFileSha256(local);
          final dup = await vault.checkDuplicate(fileSha);
          if (dup != null) {
            if (!mounted) {
              unawaited(cleanupStagedFile(local));
              return;
            }
            final settings = context.read<AppSettingsProvider>();
            final go = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                content:
                    Text(settings.t('dup_upload_message', {'path': dup.path})),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(settings.t('dup_skip')),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(settings.t('dup_upload')),
                  ),
                ],
              ),
            );
            if (go != true) {
              unawaited(cleanupStagedFile(local));
              continue;
            }
          }
        }
        final activeVault = targetVault ?? session.vault;
        if (!mounted || activeVault == null) {
          unawaited(cleanupStagedFile(local));
          return;
        }
        if (shouldEncrypt && masterSecret != null) {
          activeVault.enqueueEncryptedUpload(
            File(local),
            dest,
            masterSecret: masterSecret,
          );
        } else {
          activeVault.enqueueUpload(
            File(local),
            dest,
            precomputedSha256: fileSha,
          );
        }
        queued++;
      }
    } finally {
      masterSecret?.fillRange(0, masterSecret.length, 0);
    }
    if (queued > 0 && mounted) {
      final settings = context.read<AppSettingsProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('upload_queued_snack_panel', {'count': '$queued'}))),
      );
    }
  }

  Future<void> _uploadFiles() async {
    try {
      final targetVault = await _activeUploadVault();
      if (targetVault == null || !mounted) return;
      final picked = await _tvencKeyService.runWithoutAutoLock(
        () => pickFiles(_activeUploadFolder),
      );
      await _enqueueUploads(picked, targetVault: targetVault);
    } on PlatformException catch (e) {
      if (!mounted) return;
      final settings = context.read<AppSettingsProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('picker_error', {'error': e.message ?? e.code}))),
      );
    }
  }

  Future<void> _uploadFolder() async {
    try {
      final targetVault = await _activeUploadVault();
      if (targetVault == null || !mounted) return;
      final picked = await _tvencKeyService.runWithoutAutoLock(
        () => pickDirectory(_activeUploadFolder),
      );
      await _enqueueUploads(picked, targetVault: targetVault);
    } on PlatformException catch (e) {
      if (!mounted) return;
      final settings = context.read<AppSettingsProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('picker_error', {'error': e.message ?? e.code}))),
      );
    }
  }

  Future<void> _createFolderInCurrent() async {
    final settings = context.read<AppSettingsProvider>();
    final inShared = _driveUi.section == DriveSection.sharedVaults;
    final targetVault = await _activeUploadVault();
    if (targetVault == null || !mounted) return;
    final parent = _activeUploadFolder;
    final name = await showTextPromptDialog(
      context,
      title: settings.t('new_folder_title'),
      validator: (v) {
        final key = validateVaultEntryName(v);
        return key == null ? null : settings.t(key);
      },
    );
    if (!mounted || name == null || name.isEmpty) return;
    try {
      await targetVault.createFolder('$parent$name/');
      if (inShared) {
        await _sharedVaultProvider.refreshActiveVault();
      } else {
        await _vaultProvider.refresh();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('action_failed', {'error': '$e'}))),
      );
    }
  }

  Future<void> _showNewActionSheet() async {
    final settings = context.read<AppSettingsProvider>();
    final s = settings.labels;
    final picked = await showAppOptionsSheet<String>(
      context,
      title: s['nav_new']!,
      subtitle: settings.t(
        'new_action_subtitle',
        {'path': _activeUploadFolder},
      ),
      options: [
        AppSheetOption<String>(
          value: 'new_folder',
          icon: Icons.create_new_folder_outlined,
          label: s['ctx_new_folder']!,
        ),
        AppSheetOption<String>(
          value: 'upload_file',
          icon: Icons.upload_file_outlined,
          label: s['ctx_upload_file']!,
        ),
        AppSheetOption<String>(
          value: 'upload_folder',
          icon: Icons.drive_folder_upload_outlined,
          label: s['ctx_upload_folder']!,
        ),
      ],
    );
    if (!mounted || picked == null) return;
    switch (picked) {
      case 'new_folder':
        unawaited(_createFolderInCurrent());
      case 'upload_file':
        unawaited(_uploadFiles());
      case 'upload_folder':
        unawaited(_uploadFolder());
    }
  }

  Future<void> _handleDrop(DropDoneDetails detail) async {
    _driveUi.setDragHover(false);
    if (_driveUi.section == DriveSection.sharedVaults && !_isInWritableSharedVault) {
      return;
    }
    final vault = await _activeUploadVault();
    if (vault == null || !mounted) return;
    final destFolder = _activeUploadFolder;
    final stagedItems = <(String, String)>[];
    var queued = 0;
    try {
      for (final xfile in detail.files) {
        final f = File(xfile.path);
        if (f.statSync().type == FileSystemEntityType.directory) {
          for (final sub in Directory(xfile.path).listSync(recursive: true).whereType<File>()) {
            final dest = destPathFor(sub.path, pickedRoot: xfile.path, destFolder: destFolder);
            final staged = await stageLocalFile(sub.path);
            stagedItems.add((staged, dest));
          }
        } else {
          final dest = destPathFor(xfile.path, destFolder: destFolder);
          final staged = await stageLocalFile(xfile.path);
          stagedItems.add((staged, dest));
        }
      }
    } on FileSystemException catch (e) {
      for (final (local, _) in stagedItems) {
        unawaited(cleanupStagedFile(local));
      }
      if (!mounted) return;
      final settings = context.read<AppSettingsProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('read_file_error', {'error': e.message}))),
      );
      return;
    }
    if (stagedItems.isEmpty || !mounted) {
      for (final (local, _) in stagedItems) {
        unawaited(cleanupStagedFile(local));
      }
      return;
    }
    final decision = await _promptUploadOptions(
      stagedItems,
      vault: vault,
    );
    if (decision == null) {
      for (final (local, _) in stagedItems) {
        unawaited(cleanupStagedFile(local));
      }
      return;
    }
    final masterSecret = decision.masterSecret;
    final usedPaths = <String>{};
    try {
      for (final (staged, rawDest) in stagedItems) {
        final dest = decision.randomizeNames
            ? generateRandomVaultPath(rawDest, usedPaths: usedPaths)
            : rawDest;
        if (decision.encrypt &&
            masterSecret != null &&
            _isUnencryptedVideoName(dest)) {
          vault.enqueueEncryptedUpload(
            File(staged),
            dest,
            masterSecret: masterSecret,
          );
        } else {
          vault.enqueueUpload(File(staged), dest);
        }
        queued++;
      }
    } finally {
      masterSecret?.fillRange(0, masterSecret.length, 0);
    }
    if (queued > 0 && mounted) {
      final settings = context.read<AppSettingsProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('upload_queued_snack', {'count': '$queued'}))),
      );
    }
  }

  Future<void> _saveFolder(String folderPath) async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    final vault = session.vault!;
    final folderName = folderExportName(folderPath);
    if (!mounted) return;

    final controller = FolderExportController(vault.queue);
    final progress = ValueNotifier<String>(settings.t('save_folder_preparing'));
    var dialogOpen = true;
    BuildContext? dialogCtx;
    void closeDialog() {
      if (!dialogOpen) return;
      dialogOpen = false;
      final ctx = dialogCtx;
      dialogCtx = null;
      if (ctx != null && ctx.mounted) {
        Navigator.of(ctx).pop();
      }
    }

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        dialogCtx = ctx;
        return ValueListenableBuilder(
          valueListenable: progress,
          builder: (_, msg, __) => AlertDialog(
            title: Text(settings.t('save_folder_title', {'name': folderName})),
            actions: [
              TextButton(
                onPressed: controller.cancel,
                child: Text(settings.t('action_cancel')),
              ),
            ],
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 12),
                Text(msg, textAlign: TextAlign.center),
              ],
            ),
          ),
        );
      },
    ).whenComplete(() {
      dialogOpen = false;
      dialogCtx = null;
      progress.dispose();
    });

    try {
      final result = await exportVaultFolder(
        controller: controller,
        db: session.accountDb,
        vault: vault,
        folderPrefix: folderPath,
        onProgress: (current, total, name) {
          if (dialogOpen) progress.value = '$current/$total — $name';
        },
        onDownloading: (task, done) async {
          if (dialogOpen) {
            progress.value = settings.t('save_folder_downloading', {'name': task.label});
          }
          await done;
        },
      );
      closeDialog();
      if (!mounted || result == null) return;
      final msg = result.failed == 0 && result.cancelled == 0
          ? settings.t('save_folder_ok', {'saved': '${result.saved}', 'dest': result.destRoot})
          : (result.failed == 0 && result.cancelled > 0
              ? settings.t('save_folder_cancelled', {
                  'saved': '${result.saved}',
                  'cancelled': '${result.cancelled}',
                })
              : settings.t('save_folder_partial', {
                  'saved': '${result.saved}',
                  'failed': '${result.failed}',
                  'dest': result.destRoot,
                }));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (err) {
      closeDialog();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('save_folder_fail', {'error': '$err'}))),
      );
    } finally {
      closeDialog();
    }
  }

  Future<void> _saveFile(VaultEntry e) {
    final session = context.read<SessionProvider>();
    return _saveFileFrom(e, vault: session.vault!);
  }

  Future<void> _saveSharedFile(int chatId, VaultEntry e) async {
    final session = context.read<SessionProvider>();
    final sharedVault = _sharedVaultManager.vaultServiceFor(
      chatId,
      session.queue,
      legacyTdApi: session.boot.legacyTdApi,
      botUploadPool: session.botUploadPool,
    );
    if (sharedVault == null) return;
    await _saveFileFrom(e, vault: sharedVault);
  }

  Future<void> _showDownloadProgress(TransferTask task, Future<void> done) async {
    if (!mounted) return done;
    final settings = context.read<AppSettingsProvider>();
    final queue = context.read<SessionProvider>().queue;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: Text(settings.t('downloading_title', {'name': task.label})),
        content: StreamBuilder<double>(
          stream: task.progress,
          initialData: task.lastProgress > 0 ? task.lastProgress : null,
          builder: (_, s) => LinearProgressIndicator(value: s.data),
        ),
        actions: [
          TextButton(
            onPressed: () => queue.cancel(task.id),
            child: Text(settings.t('action_cancel')),
          ),
        ],
      ),
    );
    unawaited(navigator.push(route));
    try {
      await done;
    } finally {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    }
  }

  Future<void> _saveFileFrom(
    VaultEntry e, {
    required VaultService vault,
  }) async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    if (!mounted) return;

    try {
      String? dest;
      if (e.isEncrypted) {
        final mode = await showModalBottomSheet<EncryptedExportMode>(
          context: context,
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      settings.t('tvenc_export_sheet_title'),
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.lock_open_rounded),
                  title: Text(settings.t('tvenc_export_decrypted_title')),
                  subtitle: Text(
                    settings.t(
                      'tvenc_export_decrypted_subtitle',
                      {'name': e.displayName},
                    ),
                  ),
                  onTap: () => Navigator.pop(
                    ctx,
                    EncryptedExportMode.decryptedOriginal,
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.enhanced_encryption_outlined),
                  title: Text(settings.t('tvenc_export_raw_title')),
                  subtitle: Text(settings.t('tvenc_export_raw_subtitle')),
                  onTap: () => Navigator.pop(
                    ctx,
                    EncryptedExportMode.rawEncryptedBackup,
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
        if (mode == null || !mounted) return;

        Uint8List? fileAesKey;
        try {
          if (mode == EncryptedExportMode.decryptedOriginal) {
            var localPath = e.localPath ?? await vault.readLocalPath(e.messageId);
            if (localPath == null || !File(localPath).existsSync()) {
              final (task, done) = vault.enqueueDownload(e);
              await _showDownloadProgress(task, done);
              task.throwIfCancelled();
              localPath = await vault.readLocalPath(e.messageId);
            }
            if (localPath == null || !File(localPath).existsSync()) {
              throw StateError('Không tải được ${e.name}');
            }
            final derived = await _resolveFileKeyForEncryptedFile(localPath);
            if (derived == null || !mounted) return;
            fileAesKey = derived.aesKeyBytes;
          }
          dest = await exportEncryptedVaultEntry(
            db: session.accountDb,
            vault: vault,
            entry: e,
            mode: mode,
            fileAesKey: fileAesKey,
            onDownloading: _showDownloadProgress,
          );
        } finally {
          fileAesKey?.fillRange(0, fileAesKey.length, 0);
        }
      } else {
        dest = await exportVaultEntry(
          db: session.accountDb,
          vault: vault,
          entry: e,
          onDownloading: _showDownloadProgress,
        );
      }
      if (!mounted || dest == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('saved_to', {'dest': dest}))),
      );
    } on TransferCancelledException {
      return;
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('save_file_fail', {'error': '$err'}))),
      );
    }
  }

  Future<void> _pushPreview(
    VaultEntry e,
    String localPath, {
    required IndexDb entryDb,
    VaultService? vault,
    int? chatId,
  }) async {
    final session = context.read<SessionProvider>();
    final activeChatId =
        chatId ?? session.activeVaultChatId ?? session.primaryVaultChatId ?? 0;
    final progressDb = session.accountDb;
    await entryDb.touchLastUsed(e.messageId);
    final limit = await session.accountDb.getCacheLimitBytes();
    final cached = await entryDb.getCached();
    for (final victim in pickEvictions(cached, limitBytes: limit, protectedIds: {e.messageId})) {
      await entryDb.setLocalPath(victim.messageId, null);
      final victimPath = victim.localPath;
      if (victimPath != null && p.basename(victimPath).startsWith('televault_assembled_')) {
        try {
          final f = File(victimPath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      if (victim.tdFileId != null) {
        await session.boot.td.send({'@type': 'deleteFile', 'file_id': victim.tdFileId});
      }
    }
    if (!mounted) return;
    _navigateToViewer(
      chatId: activeChatId,
      entry: e,
      localPath: localPath,
      progressDb: progressDb,
      vault: vault,
      entryDb: entryDb,
    );
  }

  List<VaultEntry> _collectSiblingVideos(
    VaultEntry current,
    List<VaultEntry> allEntries,
  ) {
    final parent = canonicalVaultPath(current.parent);
    final byId = <int, VaultEntry>{};
    for (final e in allEntries) {
      if (e.isDir) continue;
      if (canonicalVaultPath(e.parent) != parent) continue;
      if (viewerKindOf(e.displayName, isEncryptedVideo: e.isEncrypted) !=
          ViewerKind.video) {
        continue;
      }
      byId[e.messageId] = e;
    }
    byId[current.messageId] = current;
    final list = byId.values.toList()
      ..sort(
        (a, b) => compareNatural(
          a.displayName.toLowerCase(),
          b.displayName.toLowerCase(),
        ),
      );
    return list;
  }

  Future<
      ({
        List<ExternalSubtitleCandidate> candidates,
        ExternalSubtitleLoader loader,
        List<VaultEntry> siblingVideos,
      })> _prepareExternalSubtitles({
    required int chatId,
    required VaultEntry entry,
    VaultService? vault,
    IndexDb? entryDb,
  }) async {
    var vaultEntries = const <VaultEntry>[];
    if (entryDb != null) {
      try {
        vaultEntries = await entryDb.getAll();
      } catch (e) {
        debugPrint('[ExternalSub] vault scan failed: $e');
      }
    }
    final offlineRecords = _offlineService.items
        .map((item) => item.file)
        .where((file) => file.chatId == chatId)
        .toList(growable: false);
    final preferredLanguage = mounted
        ? context.read<AppSettingsProvider>().locale.name
        : 'vi';
    final candidates = discoverExternalSubtitles(
      videoEntry: entry,
      vaultEntries: vaultEntries,
      offlineRecords: offlineRecords,
      preferredLanguage: preferredLanguage,
    );
    final siblingVideos = _collectSiblingVideos(entry, vaultEntries);
    final loader = ExternalSubtitleLoader(
      chatId: chatId,
      vault: vault,
      offlineService: _offlineService,
      tvencKeyService: _tvencKeyService,
    );
    return (
      candidates: candidates,
      loader: loader,
      siblingVideos: siblingVideos,
    );
  }

  Future<TvencDerivedFileKey?> _resolveFileKeyForEncryptedFile(
    String localPath,
  ) async {
    final raf = await File(localPath).open(mode: FileMode.read);
    final TvencHeader header;
    try {
      header = await TvencCipher.readHeader(raf);
    } finally {
      await raf.close();
    }
    return _resolveVideoKey(header);
  }

  Future<TvencDerivedFileKey?> _resolveVideoKey(TvencHeader header) async {
    final derived = await _tvencKeyService.tryResolveFileKeyForHeader(header);
    if (derived != null) return derived;
    if (!mounted) return null;
    return showUnlockEncryptedVideoDialog(
      context,
      keyService: _tvencKeyService,
      header: header,
    );
  }

  Future<void> _openEncryptedVideo({
    required int chatId,
    required VaultEntry entry,
    required String localPath,
    required IndexDb progressDb,
    VaultService? vault,
    IndexDb? entryDb,
    String? displayTitle,
  }) async {
    final settings = context.read<AppSettingsProvider>();
    Uint8List? fileAesKey;
    ExternalSubtitleLoader? subtitleLoader;
    EncryptedVideoSession? proxySession;
    try {
      final derived = await _resolveFileKeyForEncryptedFile(localPath);
      if (derived == null || !mounted) return;
      fileAesKey = derived.aesKeyBytes;
      proxySession = await EncryptedVideoProxyServer.startSession(
        encryptedFile: File(localPath),
        fileAesKey: fileAesKey,
      );
      fileAesKey.fillRange(0, fileAesKey.length, 0);
      fileAesKey = null;
      if (!mounted) {
        await proxySession.dispose();
        return;
      }
      final subs = await _prepareExternalSubtitles(
        chatId: chatId,
        entry: entry,
        vault: vault,
        entryDb: entryDb,
      );
      subtitleLoader = subs.loader;
      if (!mounted) {
        await subtitleLoader.dispose();
        await proxySession.dispose();
        return;
      }
      final activeProxy = proxySession;
      final activeSubLoader = subtitleLoader;
      final lockEpoch = _tvencKeyService.lockEpoch;
      proxySession = null;
      subtitleLoader = null;
      _videoOverlay.open(
        ActiveVideoSession(
          sessionId: 'enc:${chatId}_${entry.messageId}_${++_videoSessionSeq}',
          chatId: chatId,
          entry: entry,
          mediaUri: activeProxy.streamUri.toString(),
          localSourcePath: localPath,
          displayTitle: displayTitle ?? entry.displayName,
          externalSubtitles: subs.candidates,
          onLoadExternalSubtitle: activeSubLoader.resolveToLocalFile,
          siblingVideos: subs.siblingVideos,
          onSelectSiblingVideo: (next) {
            if (vault != null && entryDb != null) {
              unawaited(
                _previewFileFrom(
                  next,
                  vault: vault,
                  entryDb: entryDb,
                  chatId: chatId,
                ),
              );
            } else {
              unawaited(_openFile(next));
            }
          },
          unlockedAtLockEpoch: lockEpoch,
          onDisposeAsync: () async {
            await Future.wait([
              activeSubLoader.dispose(),
              activeProxy.dispose(),
            ]);
          },
          onClosed: () {
            if (mounted) {
              unawaited(
                _ensureOfflineThumbnailAfterPlayback(chatId, entry.messageId),
              );
            }
          },
        ),
        initialMode: VideoPresentationMode.expanded,
      );
    } catch (err) {
      await subtitleLoader?.dispose();
      await proxySession?.dispose();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('action_failed', {'error': '$err'}))),
      );
    } finally {
      fileAesKey?.fillRange(0, fileAesKey.length, 0);
    }
  }

  Future<void> _ensureOfflineThumbnailAfterPlayback(
    int chatId,
    int messageId,
  ) async {
    await _offlineService.refresh();
    if (!mounted) return;
    final match = _offlineService.items
        .where((e) => e.file.chatId == chatId && e.file.messageId == messageId)
        .firstOrNull;
    if (match == null) return;
    final file = match.file;
    if (file.kind != ViewerKind.video) return;
    if (file.isEncrypted && !_offlineThumbService.isVaultUnlocked) return;
    final cached = _offlineThumbService.getCachedBytes(
      file,
      isVaultUnlocked: _offlineThumbService.isVaultUnlocked,
    );
    if (cached != null && cached.isNotEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!mounted) return;
    unawaited(_offlineThumbService.requestThumbnail(file));
  }

  Future<void> _openLocalVideo({
    required int chatId,
    required VaultEntry entry,
    required String localPath,
    required IndexDb progressDb,
    VaultService? vault,
    IndexDb? entryDb,
    String? displayTitle,
  }) async {
    final subs = await _prepareExternalSubtitles(
      chatId: chatId,
      entry: entry,
      vault: vault,
      entryDb: entryDb,
    );
    if (!mounted) {
      await subs.loader.dispose();
      return;
    }
    _videoOverlay.open(
      ActiveVideoSession(
        sessionId: 'local:${chatId}_${entry.messageId}_${++_videoSessionSeq}',
        chatId: chatId,
        entry: entry,
        mediaUri: Uri.file(localPath).toString(),
        localSourcePath: localPath,
        displayTitle: displayTitle ?? entry.displayName,
        externalSubtitles: subs.candidates,
        onLoadExternalSubtitle: subs.loader.resolveToLocalFile,
        siblingVideos: subs.siblingVideos,
        onSelectSiblingVideo: (next) {
          if (vault != null && entryDb != null) {
            unawaited(
              _previewFileFrom(
                next,
                vault: vault,
                entryDb: entryDb,
                chatId: chatId,
              ),
            );
          } else {
            unawaited(_openFile(next));
          }
        },
        onDisposeAsync: subs.loader.dispose,
        onClosed: () {
          if (mounted) {
            unawaited(
              _ensureOfflineThumbnailAfterPlayback(chatId, entry.messageId),
            );
          }
        },
      ),
      initialMode: VideoPresentationMode.expanded,
    );
  }

  void _navigateToViewer({
    required int chatId,
    required VaultEntry entry,
    required String localPath,
    required IndexDb progressDb,
    VaultService? vault,
    IndexDb? entryDb,
    String? displayTitle,
  }) {
    if (entry.isEncrypted) {
      unawaited(
        _openEncryptedVideo(
          chatId: chatId,
          entry: entry,
          localPath: localPath,
          progressDb: progressDb,
          vault: vault,
          entryDb: entryDb,
          displayTitle: displayTitle,
        ),
      );
      return;
    }
    final kind = viewerKindOf(entry.name);
    if (kind == ViewerKind.video) {
      unawaited(
        _openLocalVideo(
          chatId: chatId,
          entry: entry,
          localPath: localPath,
          progressDb: progressDb,
          vault: vault,
          entryDb: entryDb,
          displayTitle: displayTitle,
        ),
      );
      return;
    }
    final Widget screen = switch (kind) {
      ViewerKind.comic => CbzReaderScreen(
          chatId: chatId,
          entry: entry,
          localPath: localPath,
          progressDb: progressDb,
        ),
      ViewerKind.ebook => EbookReaderScreen(
          chatId: chatId,
          entry: entry,
          localPath: localPath,
          progressDb: progressDb,
        ),
      _ => PreviewScreen(
          entry: entry,
          localPath: localPath,
          chatId: chatId,
          progressDb: progressDb,
        ),
    };
    Navigator.push(context, MaterialPageRoute(builder: (_) => screen)).whenComplete(
      () {
        if (!mounted) return;
        unawaited(_offlineService.refresh());
      },
    );
  }

  void _openOfflineItem(OfflineFileWithProgress item) {
    final session = context.read<SessionProvider>();
    final file = item.file;
    VaultEncryptionMeta? enc;
    if (file.isEncrypted || file.vaultPath.toLowerCase().endsWith('.tvenc')) {
      final base = file.vaultPath.toLowerCase().endsWith('.tvenc')
          ? file.vaultPath.substring(0, file.vaultPath.length - '.tvenc'.length)
          : file.vaultPath;
      final dot = base.lastIndexOf('.');
      final ext = (dot > 0 && dot < base.length - 1)
          ? base.substring(dot + 1).toLowerCase()
          : 'mp4';
      enc = VaultEncryptionMeta(origExt: ext);
    }
    final entry = VaultEntry(
      messageId: file.messageId,
      path: file.vaultPath,
      size: file.size,
      mtime: file.downloadedAt,
      sha256: file.sha256,
      localPath: file.offlinePath,
      enc: enc,
    );
    final matchesActiveVault = session.activeVaultChatId == file.chatId;
    _navigateToViewer(
      chatId: file.chatId,
      entry: entry,
      localPath: file.offlinePath,
      progressDb: session.accountDb,
      vault: matchesActiveVault ? session.vault : null,
      entryDb: matchesActiveVault ? session.activeVaultDb : null,
      displayTitle: file.displayName,
    );
  }

  Future<void> _pinFileOffline(VaultEntry e) async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    final vault = session.vault;
    final chatId = session.activeVaultChatId;
    if (vault == null || chatId == null || !mounted) return;
    try {
      await _offlineService.pinEntryOffline(
        vault: vault,
        chatId: chatId,
        vaultTitle: _vaultProvider.activeVaultTitle,
        entry: e,
        isEncrypted: e.isEncrypted,
        displayNameOverride: e.displayName,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(settings.t('offline_pinned_snack', {'name': e.name})),
        ),
      );
    } on TransferCancelledException {
      return;
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('action_failed', {'error': '$err'}))),
      );
    }
  }

  Future<void> _unpinFileOffline(VaultEntry e) async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    final chatId = session.activeVaultChatId;
    if (chatId == null) return;
    await _offlineService.removeOfflineCopy(chatId, e.messageId);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(settings.t('offline_unpinned_snack', {'name': e.name})),
      ),
    );
  }

  Future<void> _pinFolderOffline(String folderPath) async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    final vault = session.vault;
    final chatId = session.activeVaultChatId;
    if (vault == null || chatId == null || !mounted) return;
    try {
      final result = await _offlineService.pinFolderOffline(
        vault: vault,
        chatId: chatId,
        vaultTitle: _vaultProvider.activeVaultTitle,
        folderPrefix: folderPath,
      );
      if (!mounted) return;
      final message = result.pinned == 0 && result.failed == 0
          ? settings.t('offline_folder_pin_empty')
          : result.failed == 0
          ? settings.t('offline_folder_pinned_snack', {
              'pinned': '${result.pinned}',
            })
          : settings.t('offline_folder_pinned_partial', {
              'pinned': '${result.pinned}',
              'failed': '${result.failed}',
            });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('action_failed', {'error': '$err'}))),
      );
    }
  }

  void _openTransfersTab() {
    FocusManager.instance.primaryFocus?.unfocus();
    _driveUi.clearSearch();
    _driveUi.clearSelection();
    _driveUi.setSection(DriveSection.transfers);
  }

  void _startStreamDownloadInTransfersTab(
    VaultEntry entry,
    VaultService vault,
  ) {
    final (_, done) = vault.enqueueDownload(entry);
    unawaited(done.then<void>((_) {}, onError: (_) {}));
    _openTransfersTab();
  }

  VoidCallback? _closeStream;
  bool _openingStream = false;

  Future<StreamRecovery?> _streamVideo(
    VaultEntry entry, VaultService vault, IndexDb entryDb, IndexDb accountDb,
  ) async {
    TelegramVideoSource? source;
    EncryptedVideoSession? proxy;
    ExternalSubtitleLoader? subtitleLoader;
    Uint8List? key;
    final revision = _tvencKeyService.sessionRevision;
    int? unlockedAt;
    final navigator = Navigator.of(context);
    final settings = context.read<AppSettingsProvider>();
    MaterialPageRoute<StreamRecovery>? route;
    var closed = false;
    void stop() {
      closed = true;
      unawaited(subtitleLoader?.dispose());
      unawaited(proxy?.dispose());
      unawaited(source?.dispose());
    }
    void onLock() {
      if (unlockedAt != null && unlockedAt != _tvencKeyService.lockEpoch) {
        stop();
        final current = route;
        if (current != null && current.isActive) navigator.removeRoute(current);
      }
    }
    // Keep slow encrypted header requests cancellable before the player opens.
    DialogRoute<void>? loading;
    final delay = Timer(const Duration(milliseconds: 300), () {
      if (closed || !mounted) return;
      final dialog = DialogRoute<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: const LinearProgressIndicator(),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(settings.t('action_cancel')),
            ),
          ],
        ),
      );
      loading = dialog;
      unawaited(navigator.push(dialog).then((_) {
        if (loading == dialog) stop();
      }));
    });
    void hideLoading() {
      delay.cancel();
      final dialog = loading;
      loading = null;
      if (dialog != null && dialog.isActive) navigator.removeRoute(dialog);
    }

    _closeStream = stop;
    revision.addListener(onLock);
    unawaited(_offlineThumbService.cancelActiveRemotePreview());
    try {
      final limit = await accountDb.getCacheLimitBytes();
      // TDLib includes partial files from other vaults and earlier sessions.
      var native = 0;
      try {
        final stats = await vault.td.send({'@type': 'getStorageStatisticsFast'});
        native = stats['files_size'] as int? ?? 0;
      } catch (_) {
        // Continue with the indexed size on older clients.
      }
      final indexed = (await entryDb.getCached()).fold<int>(0, (n, f) => n + f.size);
      final used = native > indexed ? native : indexed;
      if (closed || !mounted) return null;
      final parts = entry.parts;
      final minStreamWindow =
          limit < 8 * 1024 * 1024 ? limit : 8 * 1024 * 1024;
      final streamBudget =
          (limit - used).clamp(minStreamWindow, 64 * 1024 * 1024);
      source = TelegramVideoSource(
        td: vault.td,
        size: entry.size,
        cacheBudget: streamBudget,
        parts: parts != null && parts.isNotEmpty ? parts : [
          VaultFilePart(messageId: entry.messageId, offset: 0, size: entry.size),
        ],
        resolve: (messageId) async {
          Object? lastError;
          for (var attempt = 1; attempt <= 3; attempt++) {
            try {
              final message = await vault.td.send({
                '@type': 'getMessage',
                'chat_id': vault.chatId,
                'message_id': messageId,
              });
              final id = vault.channel.tdFileIdFromMessage(message);
              if (id != null) return id;
              lastError = const FormatException('Missing video document');
            } catch (e) {
              lastError = e;
            }
            if (attempt < 3) {
              await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
            }
          }
          throw lastError ?? const FormatException('Missing video document');
        },
      );
      if (entry.isEncrypted) {
        final header = await TvencCipher.readHeaderFrom(source.read);
        if (!mounted || closed) return null;
        hideLoading();
        final derived = await _resolveVideoKey(header);
        key = derived?.aesKeyBytes;
        if (key == null || !mounted || closed) return null;
        unlockedAt = _tvencKeyService.lockEpoch;
      }
      proxy = await EncryptedVideoProxyServer.startStream(
        name: entry.displayName, size: entry.size, read: source.read, fileAesKey: key,
      );
      key?.fillRange(0, key.length, 0);
      key = null;
      if (!mounted || closed) return null;
      final subs = await _prepareExternalSubtitles(
        chatId: vault.chatId,
        entry: entry,
        vault: vault,
        entryDb: entryDb,
      );
      subtitleLoader = subs.loader;
      if (!mounted || closed) return null;
      hideLoading();
      final uri = proxy.streamUri.toString();
      final activeProxy = proxy;
      final activeSource = source;
      final activeSubLoader = subtitleLoader;
      final activeUnlockedAt = unlockedAt;
      // Transfer ownership to VideoOverlayController so the stream remains live
      // while switching between mini, expanded, and fullscreen modes.
      proxy = null;
      source = null;
      subtitleLoader = null;
      _videoOverlay.open(
        ActiveVideoSession(
          sessionId: 'stream:${vault.chatId}_${entry.messageId}_${++_videoSessionSeq}',
          chatId: vault.chatId,
          entry: entry,
          mediaUri: uri,
          streaming: true,
          displayTitle: entry.displayName,
          externalSubtitles: subs.candidates,
          onLoadExternalSubtitle: activeSubLoader.resolveToLocalFile,
          siblingVideos: subs.siblingVideos,
          onSelectSiblingVideo: (next) => unawaited(
            _previewFileFrom(
              next,
              vault: vault,
              entryDb: entryDb,
              chatId: vault.chatId,
            ),
          ),
          unlockedAtLockEpoch: activeUnlockedAt,
          onDisposeAsync: () async {
            await Future.wait([
              activeSubLoader.dispose(),
              activeProxy.dispose(),
              activeSource.dispose(),
            ]);
          },
          onStreamRecovery: (action) => handleStreamRecoveryAction(
            action: action,
            closeOverlay: _videoOverlay.close,
            onRetry: () async {
              if (!mounted) return;
              unawaited(
                _previewFileFrom(
                  entry,
                  vault: vault,
                  entryDb: entryDb,
                  chatId: vault.chatId,
                ),
              );
            },
            onEnqueueDownload: () async {
              if (!mounted) return;
              final (_, done) = vault.enqueueDownload(entry);
              unawaited(done.then<void>((_) {}, onError: (_) {}));
            },
            onOpenTransfers: () {
              if (!mounted) return;
              _openTransfersTab();
            },
          ),
        ),
        initialMode: VideoPresentationMode.expanded,
      );
      return null;
    } catch (e) {
      debugPrint('[VideoStream] Failed ${entry.name}: $e');
      hideLoading();
      key?.fillRange(0, key.length, 0);
      if (!mounted || closed) return null;
      stop();
      return await showDialog<StreamRecovery>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(settings.t('reader_video_error_title')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(settings.t('action_cancel'))),
            TextButton(onPressed: () => Navigator.pop(ctx, StreamRecovery.retry), child: Text(settings.t('transfer_retry'))),
            TextButton(onPressed: () => Navigator.pop(ctx, StreamRecovery.download), child: Text(settings.t('action_download'))),
          ],
        ),
      );
    } finally {
      hideLoading();
      revision.removeListener(onLock);
      _closeStream = null;
      key?.fillRange(0, key.length, 0);
      await Future.wait([
        if (subtitleLoader != null) subtitleLoader.dispose(),
        if (proxy != null) proxy.dispose(),
        if (source != null) source.dispose(),
      ]);
    }
  }

  Future<void> _openFile(VaultEntry e) => _previewFile(e);

  /// Prefer complete offline and cached files before streaming video.
  Future<void> _previewFile(VaultEntry e) {
    final session = context.read<SessionProvider>();
    return _previewFileFrom(
      e,
      vault: session.vault!,
      entryDb: session.activeVaultDb,
      chatId: session.activeVaultChatId,
    );
  }

  Future<void> _previewSharedFile(int chatId, VaultEntry e) async {
    final session = context.read<SessionProvider>();
    final sharedVault = _sharedVaultManager.vaultServiceFor(
      chatId,
      session.queue,
      legacyTdApi: session.boot.legacyTdApi,
      botUploadPool: session.botUploadPool,
    );
    final sharedDb = _sharedVaultManager.dbFor(chatId);
    if (sharedVault == null || sharedDb == null) return;
    await _previewFileFrom(
      e,
      vault: sharedVault,
      entryDb: sharedDb,
      chatId: chatId,
    );
  }

  Future<void> _previewFileFrom(
    VaultEntry e, {
    required VaultService vault,
    required IndexDb entryDb,
    int? chatId,
  }) async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    final effectiveChatId =
        chatId ?? session.activeVaultChatId ?? session.primaryVaultChatId;
    if (effectiveChatId != null) {
      final offlinePath = await _offlineService.resolveExistingOfflinePath(
        effectiveChatId,
        e.messageId,
      );
      if (offlinePath != null && mounted) {
        _navigateToViewer(
          chatId: effectiveChatId,
          entry: e,
          localPath: offlinePath,
          progressDb: session.accountDb,
          vault: vault,
          entryDb: entryDb,
        );
        return;
      }
    }
    var localPath = e.localPath ?? await vault.readLocalPath(e.messageId);
    if (localPath == null || !File(localPath).existsSync()) {
      if (!mounted) return;
      if (e.size > 0 && (e.isEncrypted || isStreamableVideo(e.name))) {
        if (_openingStream) return;
        _openingStream = true;
        StreamRecovery? selectedAction;
        try {
          while (mounted) {
            final action = await _streamVideo(e, vault, entryDb, session.accountDb);
            if (action == null || !mounted) return;
            if (action == StreamRecovery.download) {
              selectedAction = action;
              break;
            }
          }
        } finally {
          _openingStream = false;
        }
        if (selectedAction == StreamRecovery.download && mounted) {
          _startStreamDownloadInTransfersTab(e, vault);
          return;
        }
      }
      if (!mounted) return;
      final (task, done) = vault.enqueueDownload(e);
      if (!mounted) return;
      await _showDownloadProgress(task, done);
      if (!mounted || task.status == TransferStatus.cancelled) return;
      if (task.status == TransferStatus.failed) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(settings.t('download_failed', {'error': '${task.error ?? ''}'}))),
        );
        return;
      }
      localPath = await vault.readLocalPath(e.messageId);
      if (localPath == null || !File(localPath).existsSync()) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(settings.t('download_failed', {'error': e.name}))),
          );
        }
        return;
      }
    }
    await _pushPreview(
      e,
      localPath,
      entryDb: entryDb,
      vault: vault,
      chatId: effectiveChatId,
    );
  }

  Future<void> _handlePrefetchCovers() async {
    if (_coverCacheService.isPrefetching) return;
    final settings = context.read<AppSettingsProvider>();
    final session = context.read<SessionProvider>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(settings.t('cover_prefetch_button')),
        content: Text(settings.t('cover_prefetch_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(settings.t('action_cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(settings.t('cover_prefetch_button')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final isShared = _driveUi.section == DriveSection.sharedVaults &&
        _sharedVaultProvider.activeVaultId != null;
    final chatId =
        isShared ? _sharedVaultProvider.activeVaultId : session.activeVaultChatId;
    if (chatId == null) return;

    final entries =
        isShared ? _sharedVaultProvider.allEntries : _vaultProvider.allEntries;
    final targets = collectVaultCoverTargets(entries);
    if (targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('cover_prefetch_empty'))),
      );
      return;
    }

    try {
      final summary = await _coverCacheService.prefetchCovers(
        chatId: chatId,
        targets: targets,
      );
      if (!mounted) return;
      final message = summary.cancelled
          ? settings.t('cover_prefetch_cancelled', {
              'processed': '${summary.processed}',
              'total': '${summary.total}',
            })
          : settings.t('cover_prefetch_done', {
              'downloaded': '${summary.downloaded}',
              'cached': '${summary.cached}',
              'failed': '${summary.failed}',
            });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
      if (summary.downloaded > 0) {
        if (isShared) {
          await _sharedVaultProvider.refreshActiveVault();
        } else {
          await _vaultProvider.refresh();
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(settings.t('cover_prefetch_error', {'error': '$e'})),
        ),
      );
    }
  }

  void _closeSearch() {
    FocusManager.instance.primaryFocus?.unfocus();
    final origin = _driveUi.searchOrigin;
    _driveUi.closeSearch();
    if (origin != null) {
      _vaultProvider.goTo(origin.folder);
      _vaultProvider.setScope(origin.scope);
    }
  }

  Widget _mainContent() {
    return Consumer2<DriveUiProvider, VaultProvider>(
      builder: (context, ui, vp, _) {
        final session = context.watch<SessionProvider>();
        final vaultSearch = ui.section == DriveSection.vault &&
            !isTrashOrInTrash(vp.currentFolder);
        if (vaultSearch && ui.searchOpen && !ui.isSearching) {
          return VaultSearchHistory(db: session.accountDb);
        }
        if (ui.isSearching) {
          final inTrash = ui.section == DriveSection.vault &&
              isTrashOrInTrash(vp.currentFolder);
          final foldersOnly = vaultSearch && ui.searchFoldersOnly;
          return SearchResultsBody(
            // A refresh replaces allEntries, including after a manual rescan.
            key: vaultSearch
                ? ValueKey((ui.searchQuery, foldersOnly, ObjectKey(vp.allEntries)))
                : null,
            query: ui.searchQuery,
            vaultSearch: vaultSearch,
            searchScope: VaultSearchScope.allVault,
            foldersOnly: foldersOnly,
            inTrash: inTrash,
            currentFolder: vp.currentFolder,
            onOpenFile: _openFile,
            onPreviewFile: _previewFile,
            onSaveFile: _saveFile,
            onPinOffline: _pinFileOffline,
            onUnpinOffline: _unpinFileOffline,
            onOpenFolder: (folderPath) {
              FocusManager.instance.primaryFocus?.unfocus();
              unawaited(rememberSearch(session.accountDb, ui.searchQuery));
              ui.openFolderFromSearch(folderPath, vp.currentFolder, vp.scope);
              _vaultProvider.goTo(folderPath);
            },
          );
        }
        return switch (ui.section) {
          DriveSection.vault => BrowserScreen(
              onOpenFile: _openFile,
              onPreviewFile: _previewFile,
              onSaveFile: _saveFile,
              onSaveFolder: _saveFolder,
              onPinOffline: _pinFileOffline,
              onUnpinOffline: _unpinFileOffline,
              onPinFolderOffline: _pinFolderOffline,
              onCreateFolderInCurrent: _createFolderInCurrent,
              onUploadFiles: _uploadFiles,
              onUploadFolder: _uploadFolder,
              vaultUnlocked: _tvencUnlocked,
              onToggleVaultLock: !isTrashOrInTrash(vp.currentFolder)
                  ? () => unawaited(_toggleVaultLock())
                  : null,
            ),
          DriveSection.tags => const TagsScreen(showHeader: false),
          DriveSection.sharedVaults => SharedVaultScreen(
              showHeader: false,
              onDownload: _saveSharedFile,
              onPreview: _previewSharedFile,
              onCreateFolder: _createFolderInCurrent,
              onUploadFiles: _uploadFiles,
              onUploadFolder: _uploadFolder,
            ),
          DriveSection.transfers =>
            const TransfersScreen(showAppBar: false, showHeader: false),
          DriveSection.downloads => DownloadsScreen(
              onOpenItem: _openOfflineItem,
            ),
          DriveSection.youtube => YoutubeSyncScreen(
              syncService: _youtubeSyncService,
              vaultOptions: _youtubeVaultOptions(
                session,
                context.watch<SharedVaultProvider>(),
              ),
              defaultChatId:
                  session.activeVaultChatId ?? session.primaryVaultChatId ?? 0,
              onOpenFolder: (chatId, folderPath) =>
                  unawaited(_openYoutubeFolder(chatId, folderPath)),
              showHeader: false,
            ),
          DriveSection.settings =>
            const SettingsScreen(showAppBar: false, showHeader: false),
        };
      },
    );
  }

  String _activeTabId(DriveUiProvider ui, VaultProvider vp) {
    if (ui.section == DriveSection.sharedVaults) return AppTabSettings.tabShared;
    if (ui.section == DriveSection.tags) return AppTabSettings.tabTags;
    if (ui.section == DriveSection.transfers) return AppTabSettings.tabTransfers;
    if (ui.section == DriveSection.downloads) return AppTabSettings.tabDownloads;
    if (ui.section == DriveSection.youtube) return AppTabSettings.tabYoutube;
    if (ui.section == DriveSection.vault && isTrashOrInTrash(vp.currentFolder)) {
      return AppTabSettings.tabTrash;
    }
    if (ui.section == DriveSection.settings) return AppTabSettings.tabSettings;
    return AppTabSettings.tabVault;
  }

  void _onTabSelected(String tabId, DriveUiProvider ui, VaultProvider vp) {
    FocusManager.instance.primaryFocus?.unfocus();
    ui.clearSearch();
    ui.clearSelection();
    switch (tabId) {
      case AppTabSettings.tabVault:
        final alreadyInVault =
            ui.section == DriveSection.vault && !isTrashOrInTrash(vp.currentFolder);
        ui.setSection(DriveSection.vault);
        if (alreadyInVault || isTrashOrInTrash(vp.currentFolder)) {
          vp.goTo('/');
        }
      case AppTabSettings.tabShared:
        ui.setSection(DriveSection.sharedVaults);
      case AppTabSettings.tabTags:
        ui.setSection(DriveSection.tags);
      case AppTabSettings.tabTrash:
        ui.setSection(DriveSection.vault);
        vp.goTo(kTrashFolder);
      case AppTabSettings.tabTransfers:
        ui.setSection(DriveSection.transfers);
      case AppTabSettings.tabDownloads:
        ui.setSection(DriveSection.downloads);
      case AppTabSettings.tabYoutube:
        ui.setSection(DriveSection.youtube);
      case AppTabSettings.tabSettings:
        ui.setSection(DriveSection.settings);
    }
  }

  Widget _buildNavIcon(
    String tabId, {
    required bool selected,
    required TransferQueue queue,
  }) {
    if (tabId == AppTabSettings.tabTransfers) {
      return StreamBuilder<void>(
        stream: queue.changes.stream,
        builder: (context, _) {
          final activeCount = queue.tasks
              .where(
                (t) =>
                    t.status == TransferStatus.queued ||
                    t.status == TransferStatus.running,
              )
              .length;
          return Badge(
            isLabelVisible: activeCount > 0,
            label: Text('$activeCount'),
            child: const Icon(Icons.swap_vert_rounded),
          );
        },
      );
    }
    return Icon(switch (tabId) {
      AppTabSettings.tabDownloads =>
        selected ? Icons.offline_pin_rounded : Icons.offline_pin_outlined,
      AppTabSettings.tabYoutube =>
        selected ? Icons.ondemand_video_rounded : Icons.ondemand_video_outlined,
      AppTabSettings.tabVault =>
        selected ? Icons.home_rounded : Icons.home_outlined,
      AppTabSettings.tabShared =>
        selected ? Icons.people_rounded : Icons.people_outline,
      AppTabSettings.tabTags =>
        selected ? Icons.label_rounded : Icons.label_outline,
      AppTabSettings.tabTrash =>
        selected ? Icons.delete_rounded : Icons.delete_outline,
      AppTabSettings.tabSettings =>
        selected ? Icons.settings_rounded : Icons.settings_outlined,
      _ => selected ? Icons.home_rounded : Icons.home_outlined,
    });
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _vaultProvider),
        ChangeNotifierProvider.value(value: _driveUi),
        ChangeNotifierProvider.value(value: _sharedVaultProvider),
        ChangeNotifierProvider.value(value: _offlineService),
        ChangeNotifierProvider.value(value: _offlineThumbService),
        Provider<CoverCacheService>.value(value: _coverCacheService),
        Provider<TvencKeyService>.value(value: _tvencKeyService),
      ],
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final compact = width < 600;
          final wide = width >= 840;
          final ui = context.watch<DriveUiProvider>();
          final vp = context.watch<VaultProvider>();
          final sv = context.watch<SharedVaultProvider>();
          final settings = context.watch<AppSettingsProvider>();
          final s = settings.labels;
          final visibleTabIds =
              AppTabSettings.normalizeVisibleTabIds(settings.visibleTabIds);
          final queue = context.read<SessionProvider>().queue;
          final updater = context.watch<AppUpdateProvider?>();
          if (updater != null &&
              updater.announcementDialogPending &&
              !updater.modalOpen &&
              !_updateDialogScheduled) {
            _updateDialogScheduled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) async {
              _updateDialogScheduled = false;
              if (!mounted || !context.mounted) return;
              if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
              if (updater.modalOpen || !updater.announcementDialogPending) return;
              final snapshot = updater.lastResult;
              if (snapshot == null || !snapshot.hasUpdate) {
                updater.consumeAnnouncementDialogPending();
                return;
              }
              updater.consumeAnnouncementDialogPending();
              updater.setModalOpen(true);
              final currentSettings = context.read<AppSettingsProvider>();
              try {
                await showAppUpdateModal(
                  context: context,
                  result: snapshot,
                  labels: currentSettings.labels,
                  isVietnamese: currentSettings.locale.name == 'vi',
                  onSkipVersion: updater.skipUpdateVersion,
                  onRemindLater: updater.acknowledgeUpdateAnnouncement,
                );
              } finally {
                updater.setModalOpen(false);
              }
            });
          }
          final theme = Theme.of(context);
          final cs = theme.colorScheme;
          final isDark = theme.brightness == Brightness.dark;
          final session = context.watch<SessionProvider>();
          final ownedVaults = _ownedVaults(session, sv);
          final isWritableShared = ui.section == DriveSection.sharedVaults &&
              sv.activeVault?.canWrite == true;
          final canUploadHere = (ui.section == DriveSection.vault &&
                  !isTrashOrInTrash(vp.currentFolder)) ||
              isWritableShared;
          final showNewAction = !wide &&
              ((ui.section == DriveSection.vault &&
                      !ui.searchOpen &&
                      ui.resultFolder == null &&
                      !isTrashOrInTrash(vp.currentFolder) &&
                      ui.selectedMessageIds.isEmpty) ||
                  (isWritableShared && !ui.searchOpen));

          final inResultFolder = ui.section == DriveSection.vault &&
              vp.scope == BrowseScope.folders && vp.currentFolder == ui.resultFolder;
          return ListenableBuilder(
            listenable: _videoOverlay,
            builder: (context, _) {
              final canPopRoute = !_videoOverlay.capturesBack &&
                  !ui.searchOpen && !inResultFolder &&
                  ui.selectedMessageIds.isEmpty &&
                  !(ui.section == DriveSection.vault &&
                      vp.scope == BrowseScope.folders &&
                      vp.currentFolder != '/' &&
                      vp.currentFolder != kTrashFolder) &&
                  !(ui.section == DriveSection.sharedVaults &&
                      sv.activeVaultId != null);

              return PopScope(
                canPop: canPopRoute,
            onPopInvokedWithResult: (bool didPop, Object? _) {
              if (didPop) return;
              if (_videoOverlay.handleBack()) return;
              if (ui.selectedMessageIds.isNotEmpty) {
                ui.clearSelection();
              } else if (ui.searchOpen) {
                if (ui.section == DriveSection.vault &&
                    !isTrashOrInTrash(vp.currentFolder)) {
                  _closeSearch();
                } else {
                  ui.clearSearch();
                }
              } else if (inResultFolder) {
                ui.openSearch();
              } else if (ui.section == DriveSection.vault &&
                  vp.scope == BrowseScope.folders &&
                  vp.currentFolder != '/' &&
                  vp.currentFolder != kTrashFolder) {
                vp.goUp();
              } else if (ui.section == DriveSection.sharedVaults &&
                  sv.activeVaultId != null) {
                if (sv.currentFolder != '/') {
                  sv.goUp();
                } else {
                  sv.closeVault();
                }
              }
            },
            child: Stack(
              children: [
                Scaffold(
              drawer: (!wide && !compact)
                  ? DriveSidebarDrawer(
                      ownedVaults: ownedVaults,
                      activeOwnedVaultId: session.activeVaultChatId,
                      onSelectOwnedVault: _switchOwnedVault,
                      onCreateOwnedVault: _createOwnedVault,
                    )
                  : null,
              bottomNavigationBar: compact
                  ? ClipRect(
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: cs.surface.withValues(
                              alpha: isDark ? 0.88 : 0.94,
                            ),
                            border: Border(
                              top: BorderSide(
                                color: cs.outlineVariant.withValues(alpha: 0.35),
                              ),
                            ),
                          ),
                          child: NavigationBar(
                            backgroundColor: Colors.transparent,
                            surfaceTintColor: Colors.transparent,
                            elevation: 0,
                            selectedIndex: () {
                              final idx = visibleTabIds
                                  .indexOf(_activeTabId(ui, vp));
                              return idx < 0 ? 0 : idx;
                            }(),
                            onDestinationSelected: (idx) =>
                                _onTabSelected(visibleTabIds[idx], ui, vp),
                            destinations: [
                              for (final tabId in visibleTabIds)
                                NavigationDestination(
                                  key: ValueKey<String>('nav-dest-$tabId'),
                                  icon: _buildNavIcon(
                                    tabId,
                                    selected: false,
                                    queue: queue,
                                  ),
                                  selectedIcon: _buildNavIcon(
                                    tabId,
                                    selected: true,
                                    queue: queue,
                                  ),
                                  label:
                                      AppTabSettings.resolveTabLabel(tabId, s),
                                ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : null,
              body: DropTarget(
                onDragEntered: (_) {
                  if (canUploadHere) _driveUi.setDragHover(true);
                },
                onDragExited: (_) => _driveUi.setDragHover(false),
                onDragDone: _handleDrop,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (wide)
                      DriveSidebar(
                        ownedVaults: ownedVaults,
                        activeOwnedVaultId: session.activeVaultChatId,
                        onSelectOwnedVault: _switchOwnedVault,
                        onCreateOwnedVault: _createOwnedVault,
                      ),
                    Expanded(
                      child: Stack(
                        children: [
                          SafeArea(
                            bottom: false,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                StreamBuilder<CoverPrefetchProgress>(
                                  stream: _coverCacheService.prefetchProgress.stream,
                                  initialData: _coverCacheService.currentPrefetch,
                                  builder: (ctx, snap) {
                                    final progress = snap.data;
                                    final running = progress?.running == true;
                                    final openTransfers = _openTransfersTab;

                                    final hideTopBarForMobileSelection = compact &&
                                        ui.section == DriveSection.vault &&
                                        !ui.isSearching &&
                                        ui.selectedMessageIds.isNotEmpty &&
                                        vp.listing.files.any(
                                          (e) => ui.isSelected(e.messageId),
                                        );

                                    return Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        if (!hideTopBarForMobileSelection)
                                          DriveTopBar(
                                          onCloseSearch: _closeSearch,
                                          ownedVaults: ownedVaults,
                                          onSelectOwnedVault: _switchOwnedVault,
                                          showCompactMenuButton: compact,
                                          onCompactMenuPressed: () => showVaultMenuSheet(
                                            ctx,
                                            onOpenTransfers: openTransfers,
                                            ownedVaults: ownedVaults,
                                            activeOwnedVaultId: session.activeVaultChatId,
                                            onSelectOwnedVault: _switchOwnedVault,
                                            onCreateOwnedVault: _createOwnedVault,
                                          ),
                                          showMenuButton: !compact && !wide,
                                          onMenuPressed: () =>
                                              Scaffold.of(ctx).openDrawer(),
                                          onRescanPressed: () =>
                                              showVaultRescanDialog(
                                            ctx,
                                            _vaultProvider,
                                          ),
                                          onPrefetchCoversPressed: _handlePrefetchCovers,
                                          prefetchCoversRunning: running,
                                          onNewActionPressed: showNewAction
                                              ? _showNewActionSheet
                                              : null,
                                        ),
                                        if (_activeTabId(ui, vp) == AppTabSettings.tabVault)
                                          VaultTransferProgressBar(
                                            queue: queue,
                                            onOpen: openTransfers,
                                          ),
                                        CoverPrefetchProgressBar(
                                          progress: progress,
                                          onCancel: _coverCacheService.cancelPrefetch,
                                        ),
                                      ],
                                    );
                                  },
                                ),
                                if (updater != null && updater.shouldShowBanner)
                                  AppUpdateBannerStrip(updater: updater),
                                Expanded(child: _mainContent()),
                              ],
                            ),
                          ),
                          if (!compact)
                            const Positioned(
                              right: 16,
                              bottom: 16,
                              child: UploadActivityPanel(),
                            ),
                          const DropUploadOverlay(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
                ),
                ListenableBuilder(
                  listenable: _videoOverlay,
                  builder: (context, _) {
                    final active = _videoOverlay.activeSession;
                    if (active == null) return const SizedBox.shrink();
                    final mode = _videoOverlay.mode;
                    return YouTubeVideoSheetHost(
                      mode: mode,
                      compact: compact,
                      onMinimize: _videoOverlay.minimize,
                      onExpand: _videoOverlay.expand,
                      onEnterFullscreen: _videoOverlay.enterFullscreen,
                      onExitFullscreen: _videoOverlay.exitFullscreen,
                      builder: (context, expandProgress, onDragUpdate, onDragEnd) {
                        return VideoPlayerScreen(
                          key: ValueKey<String>(active.sessionId),
                          chatId: active.chatId,
                          entry: active.entry,
                          mediaUri: active.mediaUri,
                          streaming: active.streaming,
                          localSourcePath: active.localSourcePath,
                          thumbnailService: _offlineThumbService,
                          progressDb: session.accountDb,
                          displayTitle: active.displayTitle,
                          externalSubtitles: active.externalSubtitles,
                          onLoadExternalSubtitle: active.onLoadExternalSubtitle,
                          siblingVideos: active.siblingVideos,
                          onSelectSiblingVideo: active.onSelectSiblingVideo,
                          presentationMode: mode,
                          expandProgress: expandProgress,
                          onPresentationDragUpdate: onDragUpdate,
                          onPresentationDragEnd: onDragEnd,
                          onMinimize: _videoOverlay.minimize,
                          onExpand: _videoOverlay.expand,
                          onEnterFullscreen: _videoOverlay.enterFullscreen,
                          onExitFullscreen: _videoOverlay.exitFullscreen,
                          onClose: () => unawaited(_videoOverlay.close()),
                          onStreamRecovery: active.onStreamRecovery != null
                              ? (a) => unawaited(active.onStreamRecovery!(a))
                              : null,
                        );
                      },
                    );
                  },
                ),
              ],
            ),
              );
            },
          );
        },
      ),
    );
  }
}
