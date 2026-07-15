import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../providers/app_update_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/shared_vault_provider.dart';
import '../providers/vault_provider.dart';
import '../services/cache_manager.dart';
import '../services/file_export.dart';
import '../services/file_intake.dart';
import '../services/index_db.dart';
import '../services/shared_vault_manager.dart';
import '../services/transfer_service.dart';
import '../services/vault_service.dart';
import '../settings/app_settings.dart';
import '../utils/entry_name.dart';
import '../utils/trash.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/app_update_banner.dart';
import '../widgets/app_update_modal.dart';
import '../widgets/drive_sidebar.dart';
import '../widgets/drive_top_bar.dart';
import '../widgets/drop_upload_overlay.dart';
import '../widgets/search_results_body.dart';
import '../widgets/text_prompt_dialog.dart';
import '../widgets/upload_activity_panel.dart';
import '../widgets/vault_menu_sheet.dart';
import '../widgets/vault_rescan_dialog.dart';
import 'browser_screen.dart';
import 'preview_screen.dart';
import 'settings_screen.dart';
import 'shared_vault_screen.dart';
import 'tags_screen.dart';
import 'transfers_screen.dart';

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

  StreamSubscription<void>? _channelSub;
  StreamSubscription<List<SharedMediaFile>>? _shareSub;
  StreamSubscription<void>? _queueSub;
  bool _wakelockActive = false;
  bool _updateDialogScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final session = context.read<SessionProvider>();
    _vaultProvider = VaultProvider(session.boot.db);
    _driveUi = DriveUiProvider();

    _sharedVaultManager = SharedVaultManager(
      td: session.boot.td,
      ownChatId: session.vault!.chatId,
      userDataPath: session.boot.auth.databaseDirectory,
      dbFactory: session.boot.dbFactory,
    );
    _sharedVaultProvider = SharedVaultProvider(_sharedVaultManager);

    _vaultProvider.refresh();
    _channelSub = session.channel!.changes.stream.listen((_) => _vaultProvider.refresh());
    _queueSub = session.queue.changes.stream.listen((_) {
      _syncWakelock(session.queue.hasActiveTasks);
    });
    _syncWakelock(session.queue.hasActiveTasks);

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
      unawaited(context.read<AppUpdateProvider?>()?.maybeCheckUpdateAfterResume());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _channelSub?.cancel();
    _shareSub?.cancel();
    _queueSub?.cancel();
    _sharedVaultProvider.dispose();
    unawaited(_sharedVaultManager.dispose());
    _vaultProvider.dispose();
    _driveUi.dispose();
    unawaited(_setWakelock(false));
    super.dispose();
  }

  Future<void> _enqueueUploads(List<(String, String)> picked) async {
    if (picked.isEmpty) return;
    final session = context.read<SessionProvider>();
    var queued = 0;
    for (final (local, dest) in picked) {
      if (!mounted) return;
      final vault = session.vault;
      if (vault == null) return;
      final digest = await sha256.bind(File(local).openRead()).first;
      final dup = await vault.checkDuplicate(digest.toString());
      if (dup != null) {
        if (!mounted) {
          unawaited(cleanupStagedFile(local));
          return;
        }
        final settings = context.read<AppSettingsProvider>();
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(settings.t('dup_upload_message', {'path': dup.path})),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(settings.t('dup_skip'))),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(settings.t('dup_upload'))),
            ],
          ),
        );
        if (go != true) {
          unawaited(cleanupStagedFile(local));
          continue;
        }
      }
      final activeVault = session.vault;
      if (!mounted || activeVault == null) {
        unawaited(cleanupStagedFile(local));
        return;
      }
      activeVault.enqueueUpload(File(local), dest);
      queued++;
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
      final picked = await pickFiles(_vaultProvider.currentFolder);
      await _enqueueUploads(picked);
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
      final picked = await pickDirectory(_vaultProvider.currentFolder);
      await _enqueueUploads(picked);
    } on PlatformException catch (e) {
      if (!mounted) return;
      final settings = context.read<AppSettingsProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('picker_error', {'error': e.message ?? e.code}))),
      );
    }
  }

  Future<void> _createFolderInCurrent() async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    final parent = _vaultProvider.currentFolder;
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
      await session.vault!.createFolder('$parent$name/');
      await _vaultProvider.refresh();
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
        {'path': _vaultProvider.currentFolder},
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
    final vp = _vaultProvider;
    final session = context.read<SessionProvider>();
    final vault = session.vault!;
    var queued = 0;
    try {
      for (final xfile in detail.files) {
        final f = File(xfile.path);
        if (f.statSync().type == FileSystemEntityType.directory) {
          for (final sub in Directory(xfile.path).listSync(recursive: true).whereType<File>()) {
            final dest = destPathFor(sub.path, pickedRoot: xfile.path, destFolder: vp.currentFolder);
            final staged = await stageLocalFile(sub.path);
            vault.enqueueUpload(File(staged), dest);
            queued++;
          }
        } else {
          final dest = destPathFor(xfile.path, destFolder: vp.currentFolder);
          final staged = await stageLocalFile(xfile.path);
          vault.enqueueUpload(File(staged), dest);
          queued++;
        }
      }
    } on FileSystemException catch (e) {
      if (!mounted) return;
      final settings = context.read<AppSettingsProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('read_file_error', {'error': e.message}))),
      );
      return;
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
        db: session.boot.db,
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
      final msg = result.failed == 0
          ? settings.t('save_folder_ok', {'saved': '${result.saved}', 'dest': result.destRoot})
          : settings.t('save_folder_partial', {
              'saved': '${result.saved}',
              'failed': '${result.failed}',
              'dest': result.destRoot,
            });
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
    );
    if (sharedVault == null) return;
    await _saveFileFrom(e, vault: sharedVault);
  }

  Future<void> _saveFileFrom(
    VaultEntry e, {
    required VaultService vault,
  }) async {
    final session = context.read<SessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    if (!mounted) return;
    try {
      final dest = await exportVaultEntry(
        db: session.boot.db,
        vault: vault,
        entry: e,
        onDownloading: (task, done) async {
          if (!mounted) return;
          var dialogOpen = true;
          BuildContext? dialogCtx;
          showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (ctx) {
              dialogCtx = ctx;
              return AlertDialog(
                title: Text(settings.t('downloading_title', {'name': e.name})),
                content: StreamBuilder<double>(
                  stream: task.progress,
                  builder: (_, s) => LinearProgressIndicator(value: s.data),
                ),
              );
            },
          ).whenComplete(() {
            dialogOpen = false;
            dialogCtx = null;
          });
          try {
            await done;
          } finally {
            final ctx = dialogCtx;
            if (dialogOpen && ctx != null && ctx.mounted) {
              dialogOpen = false;
              dialogCtx = null;
              Navigator.of(ctx).pop();
            }
          }
        },
      );
      if (!mounted || dest == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('saved_to', {'dest': dest}))),
      );
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('save_file_fail', {'error': '$err'}))),
      );
    }
  }

  Future<void> _pushPreview(VaultEntry e, String localPath, {required IndexDb entryDb}) async {
    final session = context.read<SessionProvider>();
    await entryDb.touchLastUsed(e.messageId);
    final limit = await session.boot.db.getCacheLimitBytes();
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
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PreviewScreen(entry: e, localPath: localPath)),
    );
  }

  /// Click file — ảnh/text mở preview trực tiếp; loại khác chỉ mở nếu đã cache.
  Future<void> _openFile(VaultEntry e) async {
    if (isDirectPreviewable(e.name)) {
      await _previewFile(e);
      return;
    }
    final session = context.read<SessionProvider>();
    final vault = session.vault!;
    final localPath = e.localPath ?? await vault.readLocalPath(e.messageId);
    if (localPath != null && File(localPath).existsSync()) {
      await _pushPreview(e, localPath, entryDb: session.boot.db);
      return;
    }
    if (!mounted) return;
    final settings = context.read<AppSettingsProvider>();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(settings.t('file_not_cached'))),
    );
  }

  /// Menu «Xem trước» — tải về cache rồi mở preview.
  Future<void> _previewFile(VaultEntry e) {
    final session = context.read<SessionProvider>();
    return _previewFileFrom(e, vault: session.vault!, entryDb: session.boot.db);
  }

  Future<void> _previewSharedFile(int chatId, VaultEntry e) async {
    final session = context.read<SessionProvider>();
    final sharedVault = _sharedVaultManager.vaultServiceFor(
      chatId,
      session.queue,
      legacyTdApi: session.boot.legacyTdApi,
    );
    final sharedDb = _sharedVaultManager.dbFor(chatId);
    if (sharedVault == null || sharedDb == null) return;
    await _previewFileFrom(e, vault: sharedVault, entryDb: sharedDb);
  }

  Future<void> _previewFileFrom(
    VaultEntry e, {
    required VaultService vault,
    required IndexDb entryDb,
  }) async {
    final settings = context.read<AppSettingsProvider>();
    var localPath = e.localPath ?? await vault.readLocalPath(e.messageId);
    if (localPath == null || !File(localPath).existsSync()) {
      final (task, done) = vault.enqueueDownload(e);
      if (!mounted) return;
      var dialogOpen = true;
      BuildContext? dialogCtx;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          dialogCtx = ctx;
          return AlertDialog(
            title: Text(settings.t('downloading_title', {'name': e.name})),
            content: StreamBuilder<double>(
              stream: task.progress,
              builder: (_, s) => LinearProgressIndicator(value: s.data),
            ),
          );
        },
      ).whenComplete(() {
        dialogOpen = false;
        dialogCtx = null;
      });
      try {
        await done;
      } finally {
        final ctx = dialogCtx;
        if (dialogOpen && ctx != null && ctx.mounted) {
          dialogOpen = false;
          dialogCtx = null;
          Navigator.of(ctx).pop();
        }
      }
      if (!mounted) return;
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
    await _pushPreview(e, localPath, entryDb: entryDb);
  }

  Widget _mainContent() {
    return Consumer2<DriveUiProvider, VaultProvider>(
      builder: (context, ui, vp, _) {
        if (ui.isSearching) {
          final effectiveSearchScope = (ui.section == DriveSection.vault &&
                  vp.scope == BrowseScope.folders)
              ? ui.searchScope
              : VaultSearchScope.allVault;
          return SearchResultsBody(
            query: ui.searchQuery,
            searchScope: effectiveSearchScope,
            currentFolder: vp.currentFolder,
            onOpenFile: _openFile,
            onPreviewFile: _previewFile,
            onSaveFile: _saveFile,
          );
        }
        return switch (ui.section) {
          DriveSection.vault => BrowserScreen(
              onOpenFile: _openFile,
              onPreviewFile: _previewFile,
              onSaveFile: _saveFile,
              onSaveFolder: _saveFolder,
              onCreateFolderInCurrent: _createFolderInCurrent,
              onUploadFiles: _uploadFiles,
              onUploadFolder: _uploadFolder,
            ),
          DriveSection.tags => const TagsScreen(showHeader: false),
          DriveSection.sharedVaults => SharedVaultScreen(
              showHeader: false,
              onDownload: _saveSharedFile,
              onPreview: _previewSharedFile,
            ),
          DriveSection.transfers =>
            const TransfersScreen(showAppBar: false, showHeader: false),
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
    if (ui.section == DriveSection.vault && isTrashOrInTrash(vp.currentFolder)) {
      return AppTabSettings.tabTrash;
    }
    if (ui.section == DriveSection.settings) return AppTabSettings.tabSettings;
    return AppTabSettings.tabVault;
  }

  void _onTabSelected(String tabId, DriveUiProvider ui, VaultProvider vp) {
    ui.clearSearch();
    ui.clearSelection();
    switch (tabId) {
      case AppTabSettings.tabVault:
        ui.setSection(DriveSection.vault);
        vp.goTo('/');
      case AppTabSettings.tabShared:
        ui.setSection(DriveSection.sharedVaults);
      case AppTabSettings.tabTags:
        ui.setSection(DriveSection.tags);
      case AppTabSettings.tabTrash:
        ui.setSection(DriveSection.vault);
        vp.goTo(kTrashFolder);
      case AppTabSettings.tabTransfers:
        ui.setSection(DriveSection.transfers);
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
      AppTabSettings.tabVault =>
        selected ? Icons.folder_rounded : Icons.folder_outlined,
      AppTabSettings.tabShared =>
        selected ? Icons.people_rounded : Icons.people_outline,
      AppTabSettings.tabTags =>
        selected ? Icons.label_rounded : Icons.label_outline,
      AppTabSettings.tabTrash =>
        selected ? Icons.delete_rounded : Icons.delete_outline,
      AppTabSettings.tabSettings =>
        selected ? Icons.settings_rounded : Icons.settings_outlined,
      _ => selected ? Icons.folder_rounded : Icons.folder_outlined,
    });
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _vaultProvider),
        ChangeNotifierProvider.value(value: _driveUi),
        ChangeNotifierProvider.value(value: _sharedVaultProvider),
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
          final showFab = !wide &&
              ui.section == DriveSection.vault &&
              !ui.isSearching &&
              !isTrashOrInTrash(vp.currentFolder) &&
              ui.selectedMessageIds.isEmpty;

          final canPopRoute = !ui.isSearching &&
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
              if (ui.selectedMessageIds.isNotEmpty) {
                ui.clearSelection();
              } else if (ui.isSearching) {
                ui.clearSearch();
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
            child: Scaffold(
              drawer: (!wide && !compact)
                  ? DriveSidebarDrawer(onNewPressed: _showNewActionSheet)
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
              floatingActionButton: showFab
                  ? FloatingActionButton(
                      tooltip: s['nav_new']!,
                      onPressed: _showNewActionSheet,
                      child: const Icon(Icons.add),
                    )
                  : null,
              body: DropTarget(
                onDragEntered: (_) => _driveUi.setDragHover(true),
                onDragExited: (_) => _driveUi.setDragHover(false),
                onDragDone: _handleDrop,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (wide) DriveSidebar(onNewPressed: _showNewActionSheet),
                    Expanded(
                      child: Stack(
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Builder(
                                builder: (ctx) {
                                  void openTransfers() {
                                    _driveUi.clearSearch();
                                    _driveUi.clearSelection();
                                    _driveUi.setSection(DriveSection.transfers);
                                  }

                                  return DriveTopBar(
                                    showCompactMenuButton: compact,
                                    onCompactMenuPressed: () => showVaultMenuSheet(
                                      ctx,
                                      onOpenTransfers: openTransfers,
                                      onNewPressed: _showNewActionSheet,
                                    ),
                                    showMenuButton: !compact && !wide,
                                    onMenuPressed: () =>
                                        Scaffold.of(ctx).openDrawer(),
                                    onTransfersPressed: compact
                                        ? openTransfers
                                        : _driveUi.toggleUploadPanel,
                                    onRescanPressed: () =>
                                        showVaultRescanDialog(
                                      ctx,
                                      _vaultProvider,
                                    ),
                                  );
                                },
                              ),
                              if (updater != null && updater.shouldShowBanner)
                                AppUpdateBannerStrip(updater: updater),
                              Expanded(child: _mainContent()),
                            ],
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
          );
        },
      ),
    );
  }
}
