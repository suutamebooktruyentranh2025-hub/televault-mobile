import 'dart:math' as math;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/vault_provider.dart';
import '../services/cover_cache_service.dart';
import '../services/offline_download_service.dart';
import '../services/telegram/td_client.dart';
import '../services/vault_service.dart';
import '../utils/cover_picker.dart';
import '../utils/entry_name.dart';
import '../utils/trash.dart';
import '../widgets/app_breakpoints.dart';
import '../widgets/app_skeleton.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/browse_scope_dropdown.dart';
import '../widgets/drive_breadcrumb.dart';
import '../widgets/floating_selection_bar.dart';
import '../widgets/folder_tag_editor_dialog.dart';
import '../widgets/mobile_selection_bar.dart';
import '../widgets/paginated_vault_grid.dart';
import '../widgets/text_prompt_dialog.dart';
import '../widgets/vault_browser_views.dart';
import '../widgets/vault_context_menu.dart';
import '../widgets/vault_folder_picker.dart';
import '../widgets/vault_menu_items.dart';

class BrowserScreen extends StatefulWidget {
  final void Function(VaultEntry entry) onOpenFile;
  final void Function(VaultEntry entry) onPreviewFile;
  final Future<void> Function(VaultEntry entry) onSaveFile;
  final void Function(String folderPath) onSaveFolder;
  final Future<void> Function(VaultEntry entry)? onPinOffline;
  final Future<void> Function(VaultEntry entry)? onUnpinOffline;
  final Future<void> Function(String folderPath)? onPinFolderOffline;
  final VoidCallback onCreateFolderInCurrent;
  final VoidCallback onUploadFiles;
  final VoidCallback onUploadFolder;
  final bool? vaultUnlocked;
  final VoidCallback? onToggleVaultLock;

  const BrowserScreen({
    super.key,
    required this.onOpenFile,
    required this.onPreviewFile,
    required this.onSaveFile,
    required this.onSaveFolder,
    this.onPinOffline,
    this.onUnpinOffline,
    this.onPinFolderOffline,
    required this.onCreateFolderInCurrent,
    required this.onUploadFiles,
    required this.onUploadFolder,
    this.vaultUnlocked,
    this.onToggleVaultLock,
  });

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  String? _lastFolder;
  BrowseScope? _lastScope;
  VaultViewMode? _lastViewMode;
  bool _chromeCollapsed = false;

  bool _onScrollUpdate(ScrollUpdateNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final delta = notification.scrollDelta ?? 0;
    final pixels = notification.metrics.pixels;
    if (delta > 4 && pixels > 36 && !_chromeCollapsed) {
      setState(() => _chromeCollapsed = true);
    } else if ((delta < -4 || pixels <= 12) && _chromeCollapsed) {
      setState(() => _chromeCollapsed = false);
    }
    return false;
  }

  Widget _collapsibleChrome({required bool enabled, required Widget child}) {
    if (!enabled) return child;
    return ClipRect(
      child: AnimatedAlign(
        alignment: Alignment.topCenter,
        heightFactor: _chromeCollapsed ? 0.0 : 1.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        child: child,
      ),
    );
  }

  void _onContextAction(VaultContextAction action) {
    switch (action) {
      case VaultContextAction.newFolder:
        widget.onCreateFolderInCurrent();
      case VaultContextAction.uploadFile:
        widget.onUploadFiles();
      case VaultContextAction.uploadFolder:
        widget.onUploadFolder();
    }
  }

  Future<String?> _prompt(BuildContext context, String title, {String initial = ''}) {
    final settings = context.read<AppSettingsProvider>();
    return showTextPromptDialog(
      context,
      title: title,
      initial: initial,
      validator: (v) {
        final key = validateVaultEntryName(v);
        return key == null ? null : settings.t(key);
      },
    );
  }

  Future<bool> _confirm(String message, {String? okLabel}) async {
    if (!mounted) return false;
    final s = context.read<AppSettingsProvider>().labels;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(message),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s['action_cancel']!)),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(okLabel ?? s['action_delete']!),
              ),
            ],
          ),
        ) ??
        false;
  }

  void _showError(Object error) {
    if (!mounted) return;
    final settings = context.read<AppSettingsProvider>();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(settings.t('action_failed', {'error': '$error'}))),
    );
  }

  List<VaultEntry> _selectedEntries(VaultProvider vp, DriveUiProvider ui) {
    final byId = {for (final e in vp.listing.files) e.messageId: e};
    return ui.selectedMessageIds.map((id) => byId[id]).whereType<VaultEntry>().toList();
  }

  List<VaultEntry> _targetsForAction(VaultEntry anchor, VaultProvider vp, DriveUiProvider ui) {
    final selected = _selectedEntries(vp, ui);
    if (selected.isEmpty || !ui.isSelected(anchor.messageId)) return [anchor];
    return selected;
  }

  void _handleFileTap(
    VaultEntry entry,
    List<VaultEntry> visibleFiles, {
    required bool compact,
  }) {
    final ui = context.read<DriveUiProvider>();
    if (compact) {
      if (ui.selectedMessageIds.isNotEmpty || isInTrash(entry.path)) {
        ui.toggleSelected(entry.messageId);
      } else {
        widget.onOpenFile(entry);
      }
      return;
    }
    if (vaultRangeSelectModifierPressed() && ui.lastSelectedMessageId != null) {
      ui.selectRange(
        visibleFiles.map((e) => e.messageId).toList(),
        ui.lastSelectedMessageId!,
        entry.messageId,
      );
    } else if (vaultMultiSelectModifierPressed() || ui.selectedMessageIds.length > 1) {
      ui.toggleSelected(entry.messageId);
    } else {
      ui.selectOnly(entry.messageId);
    }
  }

  void _handleFileLongPress(VaultEntry entry, {required bool compact}) {
    if (compact) {
      unawaited(HapticFeedback.selectionClick());
    }
    context.read<DriveUiProvider>().toggleSelected(entry.messageId);
  }

  Future<void> _showFileContextMenu(
    BuildContext context,
    VaultEntry entry,
    TapUpDetails details,
    List<VaultEntry> visibleFiles,
  ) async {
    final ui = context.read<DriveUiProvider>();
    final vp = context.read<VaultProvider>();
    if (!ui.isSelected(entry.messageId)) {
      ui.selectOnly(entry.messageId);
    }
    final targets = _targetsForAction(entry, vp, ui);
    final inTrash = targets.every((e) => isInTrash(e.path));
    bool allPinned = false;
    try {
      final offline = context.read<OfflineDownloadService>();
      final chatId = context.read<SessionProvider>().activeVaultChatId;
      if (chatId != null && targets.isNotEmpty) {
        allPinned = targets.every((e) => offline.isPinned(chatId, e.messageId));
      }
    } catch (_) {}
    final action = await showVaultFileContextMenu(
      context,
      globalPosition: details.globalPosition,
      inTrash: inTrash,
      selectionCount: targets.length,
      isPinnedOffline: allPinned,
    );
    if (action == null || !context.mounted) return;
    try {
      switch (action) {
        case VaultFileContextAction.pinOffline:
          if (widget.onPinOffline != null) {
            for (final e in targets) {
              await widget.onPinOffline!(e);
            }
          }
        case VaultFileContextAction.unpinOffline:
          if (widget.onUnpinOffline != null) {
            for (final e in targets) {
              await widget.onUnpinOffline!(e);
            }
          }
        case VaultFileContextAction.download:
          for (final e in targets) {
            await widget.onSaveFile(e);
          }
        case VaultFileContextAction.move:
          await _moveFiles(context, targets);
        case VaultFileContextAction.restore:
          await _restoreFiles(context, targets);
        case VaultFileContextAction.delete:
          await _deleteFiles(context, targets);
      }
      if (context.mounted) {
        ui.clearSelection();
        await vp.refresh();
      }
    } catch (e) {
      _showError(e);
    }
  }

  Future<void> _moveFiles(BuildContext context, List<VaultEntry> entries) async {
    if (entries.isEmpty) return;
    final vault = context.read<SessionProvider>().vault!;
    final folder = await pickVaultFolder(
      context,
      db: context.read<SessionProvider>().activeVaultDb,
      initial: entries.first.parent,
    );
    if (folder == null) return;
    for (final e in entries) {
      await vault.renameFile(e.messageId, '$folder${e.name}');
    }
  }

  Future<void> _moveFolder(BuildContext context, String folderPath) async {
    final vault = context.read<SessionProvider>().vault!;
    final settings = context.read<AppSettingsProvider>();
    final destParent = await pickVaultFolder(
      context,
      db: context.read<SessionProvider>().activeVaultDb,
      initial: '/',
      excludeFolder: folderPath,
    );
    if (destParent == null || !context.mounted) return;
    try {
      await vault.moveFolder(folderPath, destParent);
    } on FolderMoveException {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(settings.t('move_folder_invalid'))),
      );
    } on TdException catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${settings.t('action_move')}: ${e.message}')),
      );
    }
  }

  Future<void> _restoreFiles(BuildContext context, List<VaultEntry> entries) async {
    if (entries.isEmpty) return;
    final vault = context.read<SessionProvider>().vault!;
    await vault.restoreEntries(entries.map((e) => e.messageId).toList());
  }

  Future<void> _deleteFiles(BuildContext context, List<VaultEntry> entries) async {
    if (entries.isEmpty || !context.mounted) return;
    final vault = context.read<SessionProvider>().vault!;
    final settings = context.read<AppSettingsProvider>();
    final inTrash = entries.every((e) => isInTrash(e.path));
    final label = entries.length == 1 ? '"${entries.first.name}"' : '${entries.length} file';
    final ok = inTrash
        ? await _confirm(settings.t('confirm_delete_file_forever', {'label': label}),
            okLabel: settings.t('action_delete_forever'))
        : await _confirm(settings.t('confirm_trash_file', {'label': label}),
            okLabel: settings.t('action_trash'));
    if (!ok || !mounted) return;
    await vault.deleteFilesOrTrash(entries);
  }

  Future<void> _onFileAction(BuildContext context, VaultEntry e, String action) async {
    final session = context.read<SessionProvider>();
    final vp = context.read<VaultProvider>();
    final ui = context.read<DriveUiProvider>();
    final settings = context.read<AppSettingsProvider>();
    try {
      switch (action) {
        case 'restore':
          await _restoreFiles(context, [e]);
        case 'rename':
          final name = await _prompt(context, settings.t('prompt_new_name'), initial: e.name);
          final vault = session.vault;
          if (mounted && vault != null && name != null && name.isNotEmpty) {
            await vault.renameFile(e.messageId, '${e.parent}$name');
          }
        case 'move':
          await _moveFiles(context, [e]);
        case 'delete':
          await _deleteFiles(context, [e]);
        case 'preview':
          widget.onPreviewFile(e);
        case 'pin_offline':
          if (widget.onPinOffline != null) await widget.onPinOffline!(e);
        case 'unpin_offline':
          if (widget.onUnpinOffline != null) await widget.onUnpinOffline!(e);
        case 'save':
          await widget.onSaveFile(e);
      }
      if (mounted) {
        ui.clearSelection();
        await vp.refresh();
      }
    } catch (err) {
      _showError(err);
    }
  }

  Future<void> _onFolderAction(BuildContext context, String folderPath, String action) async {
    final session = context.read<SessionProvider>();
    final vp = context.read<VaultProvider>();
    final ui = context.read<DriveUiProvider>();
    final settings = context.read<AppSettingsProvider>();
    final name = folderPath.substring(0, folderPath.length - 1).split('/').last;
    final parentPath = folderPath.substring(0, folderPath.length - name.length - 1);
    final inTrash = isTrashFolder(folderPath) || isInTrash(folderPath);
    try {
      switch (action) {
        case 'restore':
          final vault = session.vault;
          if (vault != null) await vault.restoreFolder(folderPath);
        case 'rename':
          final newName = await _prompt(context, settings.t('prompt_new_folder_name'), initial: name);
          final vault = session.vault;
          if (mounted && vault != null && newName != null && newName.isNotEmpty) {
            await vault.renameFolder(folderPath, '$parentPath$newName/');
          }
        case 'move':
          await _moveFolder(context, folderPath);
        case 'delete':
          final ok = inTrash
              ? await _confirm(settings.t('confirm_delete_folder_forever', {'name': name}),
                  okLabel: settings.t('action_delete_forever'))
              : await _confirm(settings.t('confirm_trash_folder', {'name': name}),
                  okLabel: settings.t('action_trash'));
          final vault = session.vault;
          if (ok && mounted && vault != null) await vault.deleteFolder(folderPath);
        case 'tags':
          final db = session.activeVaultDb;
          final index = await db.folderTagsIndex();
          final current = index[folderPath] ?? const <String>[];
          final known = await db.allTagNames();
          if (!context.mounted) return;
          final tags = await showFolderTagEditorDialog(
            context,
            folderName: name,
            initialTags: current,
            knownTags: known,
          );
          final vault = session.vault;
          if (tags != null && mounted && vault != null) {
            await vault.setFolderTags(folderPath, tags);
          }
        case 'save':
          widget.onSaveFolder(folderPath);
        case 'pin_folder_offline':
          if (widget.onPinFolderOffline != null) {
            await widget.onPinFolderOffline!(folderPath);
          }
      }
      if (mounted) {
        ui.clearSelection();
        await vp.refresh();
      }
    } catch (err) {
      _showError(err);
    }
  }

  Widget _folderMenu(
    BuildContext context,
    String folderPath, {
    bool overlay = false,
  }) {
    final inTrash = isTrashFolder(folderPath) || isInTrash(folderPath);
    final s = context.read<AppSettingsProvider>().labels;
    return VaultMenuButton<String>(
      title: folderPath.split('/').lastWhere((part) => part.isNotEmpty, orElse: () => folderPath),
      padding: overlay ? EdgeInsets.zero : const EdgeInsets.all(8.0),
      constraints: overlay ? const BoxConstraints(minWidth: 28, minHeight: 28) : null,
      style: overlay
          ? IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap)
          : null,
      icon: Icon(
        Icons.more_vert_rounded,
        size: overlay ? 16 : 20,
        color: overlay ? Colors.white : null,
      ),
      onSelected: (a) => _onFolderAction(context, folderPath, a),
      itemBuilder: (_) => inTrash
          ? [
              AppSheetOption<String>(
                value: 'restore',
                icon: Icons.restore_from_trash_outlined,
                label: s['action_restore']!,
              ),
              AppSheetOption<String>(
                value: 'delete',
                icon: Icons.delete_forever_outlined,
                label: s['action_delete_forever']!,
              ),
            ]
          : [
              AppSheetOption<String>(
                value: 'save',
                icon: Icons.download_outlined,
                label: s['action_save_folder']!,
              ),
              if (widget.onPinFolderOffline != null)
                AppSheetOption<String>(
                  value: 'pin_folder_offline',
                  icon: Icons.offline_pin_outlined,
                  label: s['action_pin_folder_offline']!,
                ),
              AppSheetOption<String>(
                value: 'tags',
                icon: Icons.label_outline,
                label: s['action_tags']!,
              ),
              AppSheetOption<String>(
                value: 'rename',
                icon: Icons.drive_file_rename_outline,
                label: s['action_rename']!,
              ),
              AppSheetOption<String>(
                value: 'move',
                icon: Icons.drive_file_move_outline,
                label: s['action_move']!,
              ),
              AppSheetOption<String>(
                value: 'delete',
                icon: Icons.delete_outline,
                label: s['action_trash']!,
              ),
            ],
    );
  }

  Widget _floatingSelectionBar(BuildContext context, DriveUiProvider ui, VaultProvider vp) {
    if (ui.selectedMessageIds.isEmpty) return const SizedBox.shrink();
    final selected = _selectedEntries(vp, ui);
    if (selected.isEmpty) return const SizedBox.shrink();
    final inTrash = selected.every((e) => isInTrash(e.path));

    return FloatingSelectionBar(
      count: selected.length,
      inTrash: inTrash,
      onClear: ui.clearSelection,
      onRestore: inTrash
          ? () async {
              try {
                await _restoreFiles(context, selected);
                if (mounted) {
                  ui.clearSelection();
                  await vp.refresh();
                }
              } catch (e) {
                _showError(e);
              }
            }
          : null,
      onDeleteForever: inTrash
          ? () async {
              try {
                await _deleteFiles(context, selected);
                if (mounted) {
                  ui.clearSelection();
                  await vp.refresh();
                }
              } catch (e) {
                _showError(e);
              }
            }
          : null,
      onDownload: inTrash
          ? null
          : () async {
              try {
                for (final e in selected) {
                  await widget.onSaveFile(e);
                }
              } catch (e) {
                _showError(e);
              }
            },
      onMove: inTrash
          ? null
          : () async {
              try {
                await _moveFiles(context, selected);
                if (mounted) {
                  ui.clearSelection();
                  await vp.refresh();
                }
              } catch (e) {
                _showError(e);
              }
            },
      onTrash: inTrash
          ? null
          : () async {
              try {
                await _deleteFiles(context, selected);
                if (mounted) {
                  ui.clearSelection();
                  await vp.refresh();
                }
              } catch (e) {
                _showError(e);
              }
            },
    );
  }

  Future<void> _confirmEmptyTrash(
    BuildContext context,
    VaultProvider vp,
    DriveUiProvider ui,
    int trashCount,
  ) async {
    final settings = context.read<AppSettingsProvider>();
    final s = settings.labels;
    final cs = Theme.of(context).colorScheme;
    final vault = context.read<SessionProvider>().vault;
    if (vault == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s['trash_empty_all_title']!),
        content: Text(
          settings.t('trash_empty_all_confirm', {'count': '$trashCount'}),
        ),
        actions: [
          TextButton(
            key: const ValueKey('trash-empty-cancel-btn'),
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s['action_cancel']!),
          ),
          FilledButton(
            key: const ValueKey('trash-empty-confirm-btn'),
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s['action_delete_forever']!),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final deleted = await vault.emptyTrash();
      if (!context.mounted) return;
      ui.clearSelection();
      await vp.refresh();
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            settings.t('trash_emptied_snack', {'count': '$deleted'}),
          ),
        ),
      );
    } catch (e) {
      _showError(e);
    }
  }

  Widget _emptyState(BuildContext context, VaultProvider vp, Map<String, String> s) {
    final inTrash = isTrashOrInTrash(vp.currentFolder);
    return AppEmptyState(
      icon: inTrash ? Icons.delete_outline_rounded : Icons.folder_open_rounded,
      title: inTrash ? s['empty_trash']! : s['empty_folder']!,
      subtitle: inTrash ? null : s['empty_folder_hint'],
      action: inTrash
          ? null
          : FilledButton.tonalIcon(
              onPressed: widget.onUploadFiles,
              icon: const Icon(Icons.upload_file_outlined, size: 18),
              label: Text(s['ctx_upload_file']!),
            ),
    );
  }

  Widget? _vaultLockButton(BuildContext context, Map<String, String> s) {
    final unlocked = widget.vaultUnlocked;
    final onToggle = widget.onToggleVaultLock;
    if (unlocked == null || onToggle == null) return null;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return IconButton(
      key: const ValueKey<String>('header-vault-lock-btn'),
      style: IconButton.styleFrom(
        minimumSize: const Size(36, 36),
        fixedSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: unlocked
            ? AppUiTokens.softPrimaryFill(cs, theme.brightness)
            : null,
        foregroundColor: unlocked ? cs.primary : cs.onSurfaceVariant,
      ),
      tooltip: unlocked
          ? (s['tvenc_vault_lock_tooltip'] ?? 'Lock encrypted vault')
          : (s['tvenc_vault_unlock_tooltip'] ?? 'Unlock encrypted vault'),
      icon: Icon(
        unlocked ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
        size: 19,
      ),
      onPressed: onToggle,
    );
  }

  Widget _sortToolbar(
    BuildContext context,
    DriveUiProvider ui,
    Map<String, String> s,
    int totalCount,
  ) {
    final inTrash = isTrashOrInTrash(context.read<VaultProvider>().currentFolder);
    final scope = inTrash || ui.resultFolder != null ? null : const BrowseScopeDropdown();
    final lockButton = inTrash ? null : _vaultLockButton(context, s);
    if (AppBreakpoints.isCompact(context)) {
      return VaultCompactSortBar(
        scopeSelector: scope,
        totalCount: totalCount,
        sortField: ui.sortField,
        sortDirection: ui.sortDirection,
        onSort: ui.setSort,
        onSortDirection: ui.setSortDirection,
        labels: s,
        trailing: lockButton,
      );
    }
    return VaultListHeader(
      scopeSelector: scope,
      sortField: ui.sortField,
      sortDirection: ui.sortDirection,
      onSort: ui.setSort,
      labels: s,
      trailing: lockButton,
    );
  }

  Widget _emptyBody(
    BuildContext context,
    VaultProvider vp,
    DriveUiProvider ui,
    Map<String, String> s,
  ) {
    final body = vp.syncing ? const AppListSkeleton() : _emptyState(context, vp, s);
    if (isTrashOrInTrash(vp.currentFolder)) return body;
    // Keep scope switching available even if this view has no results.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sortToolbar(context, ui, s, 0),
        const Divider(height: 1),
        Expanded(child: body),
      ],
    );
  }

  PageStorageKey _browseKey(VaultProvider vp, DriveUiProvider ui) =>
      PageStorageKey((vp.activeChatId, vp.scope, vp.currentFolder, ui.viewMode));

  Widget _listBody(BuildContext context, VaultProvider vp, DriveUiProvider ui) {
    final s = context.watch<AppSettingsProvider>().labels;
    final compact = AppBreakpoints.isCompact(context);
    if (vp.scope == BrowseScope.stories) {
      final stories = vp.sortedStories(ui.sortField, ui.sortDirection);
      if (stories.isEmpty) {
        return _emptyBody(context, vp, ui, s);
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _collapsibleChrome(
            enabled: compact,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _sortToolbar(context, ui, s, stories.length),
                const Divider(height: 1),
              ],
            ),
          ),
          Expanded(
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: _onScrollUpdate,
              child: ListView.builder(
                key: _browseKey(vp, ui),
                padding: EdgeInsets.only(
                  bottom: (!compact && ui.selectedMessageIds.isNotEmpty) ? 80 : 16,
                ),
                itemCount: stories.length,
                itemBuilder: (context, i) {
                  final story = stories[i];
                  return VaultFolderListRow(
                    name: story.name,
                    counts: folderItemCount(story, s),
                    subtitle: story.subtext.isNotEmpty ? story.subtext : null,
                    mtime: story.mtime,
                    size: story.size,
                    onOpen: () {
                      ui.clearSelection();
                      vp.goTo(story.path);
                    },
                    trailing: _folderMenu(context, story.path),
                  );
                },
              ),
            ),
          ),
        ],
      );
    }

    final listing = vp.sortedListing(ui.sortField, ui.sortDirection);
    if (listing.folders.isEmpty && listing.files.isEmpty) {
      return _emptyBody(context, vp, ui, s);
    }
    final defaultDate = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final totalCount = listing.folders.length + listing.files.length;
    int? activeChatId;
    try {
      activeChatId = context.read<SessionProvider>().activeVaultChatId;
    } catch (_) {
      activeChatId = vp.activeChatId;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _collapsibleChrome(
          enabled: compact,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sortToolbar(context, ui, s, totalCount),
              const Divider(height: 1),
            ],
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: _onScrollUpdate,
            child: ListView.builder(
              key: _browseKey(vp, ui),
              padding: EdgeInsets.only(
                bottom: (!compact && ui.selectedMessageIds.isNotEmpty) ? 80 : 16,
              ),
              itemCount: totalCount,
              itemBuilder: (context, i) {
                if (i < listing.folders.length) {
                  final name = listing.folders[i];
                  final folderPath = '${vp.currentFolder}$name/';
                  final stats = vp.folderStats[name];
                  return VaultFolderListRow(
                    name: name,
                    counts: folderItemCount(stats, s),
                    mtime: stats?.mtime ?? defaultDate,
                    size: stats?.size ?? 0,
                    onOpen: () {
                      ui.clearSelection();
                      vp.goTo(folderPath);
                    },
                    trailing: _folderMenu(context, folderPath),
                  );
                }
                final entry = listing.files[i - listing.folders.length];
                return VaultFileListRow(
                  entry: entry,
                  chatId: activeChatId,
                  selected: ui.isSelected(entry.messageId),
                  selectionMode: ui.selectedMessageIds.isNotEmpty,
                  onTap: () => _handleFileTap(entry, listing.files, compact: compact),
                  onDoubleTap: compact
                      ? null
                      : (isInTrash(entry.path) ? () {} : () => widget.onOpenFile(entry)),
                  onLongPress: () => _handleFileLongPress(entry, compact: compact),
                  onSecondaryTapUp: (d) => _showFileContextMenu(context, entry, d, listing.files),
                  onAction: (a) => _onFileAction(context, entry, a),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _gridBody(BuildContext context, VaultProvider vp, DriveUiProvider ui) {
    final covers = vp.gridCovers;
    return FutureBuilder<Map<String, FolderCoverMeta>>(
      key: ObjectKey(covers),
      future: covers,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        return _gridContent(context, vp, ui, snapshot.data ?? const {});
      },
    );
  }

  Widget _gridContent(BuildContext context, VaultProvider vp, DriveUiProvider ui,
      Map<String, FolderCoverMeta> covers) {
    final s = context.watch<AppSettingsProvider>().labels;
    final compact = AppBreakpoints.isCompact(context);
    final hPad = AppBreakpoints.horizontalInset(context);
    final scaled = MediaQuery.textScalerOf(context).scale(14);
    int? activeChatId;
    try {
      activeChatId = context.read<SessionProvider>().activeVaultChatId;
    } catch (_) {
      activeChatId = vp.activeChatId;
    }
    CoverCacheService? coverService;
    try {
      coverService = context.read<CoverCacheService>();
    } catch (_) {}

    if (vp.scope == BrowseScope.stories) {
      final stories = vp.sortedStories(ui.sortField, ui.sortDirection);
      if (stories.isEmpty) {
        return _emptyBody(context, vp, ui, s);
      }
      final storyCovers = covers;
      final hasCovers = storyCovers.values.any((m) => m.hasCover || m.hasFormats);
      final gridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: compact ? 176.0 : 180.0,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        mainAxisExtent: hasCovers
            ? math.max(198.0, 152.0 + scaled * 2.8)
            : math.max(144.0, 104.0 + scaled * 2.8),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _collapsibleChrome(
            enabled: compact,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _sortToolbar(context, ui, s, stories.length),
                const Divider(height: 1),
              ],
            ),
          ),
          Expanded(
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: _onScrollUpdate,
              child: PaginatedVaultGrid(
                resetKey: (vp.activeChatId, vp.scope, ui.sortField, ui.sortDirection),
                totalCount: stories.length,
                padding: EdgeInsets.fromLTRB(
                  hPad,
                  10,
                  hPad,
                  ui.selectedMessageIds.isNotEmpty ? 80 : 16,
                ),
                gridDelegate: gridDelegate,
                labels: s,
                onPageChanged: (_) {
                  if (_chromeCollapsed) setState(() => _chromeCollapsed = false);
                },
                itemBuilder: (_, i) {
                  final story = stories[i];
                  final meta = storyCovers[story.path];
                  final isOverlay =
                      (meta?.coverMessageId != null) ||
                      (meta?.formats.isNotEmpty ?? false);
                  return VaultFolderGridTile(
                    name: story.name,
                    counts: folderItemCount(story, s),
                    subtitle: story.subtext.isNotEmpty ? story.subtext : null,
                    chatId: activeChatId,
                    coverMessageId: meta?.coverMessageId,
                    coverLocalPath: meta?.coverLocalPath,
                    formats: meta?.formats ?? const [],
                    coverService: coverService,
                    onOpen: () {
                      ui.clearSelection();
                      vp.goTo(story.path);
                    },
                    menu: _folderMenu(context, story.path, overlay: isOverlay),
                  );
                },
              ),
            ),
          ),
        ],
      );
    }

    final listing = vp.sortedListing(ui.sortField, ui.sortDirection);
    if (listing.folders.isEmpty && listing.files.isEmpty) {
      return _emptyBody(context, vp, ui, s);
    }
    final subfolderCovers = covers;
    final hasCovers = subfolderCovers.values.any((m) => m.hasCover || m.hasFormats);
    final gridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: compact ? 176.0 : 180.0,
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      mainAxisExtent: hasCovers
          ? math.max(198.0, 152.0 + scaled * 2.8)
          : math.max(144.0, 104.0 + scaled * 2.8),
    );
    final totalCount = listing.folders.length + listing.files.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _collapsibleChrome(
          enabled: compact,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sortToolbar(context, ui, s, totalCount),
              const Divider(height: 1),
            ],
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: _onScrollUpdate,
            child: PaginatedVaultGrid(
              resetKey: (
                vp.activeChatId,
                vp.scope,
                vp.currentFolder,
                ui.sortField,
                ui.sortDirection,
              ),
              totalCount: totalCount,
              padding: EdgeInsets.fromLTRB(
                hPad,
                10,
                hPad,
                (!compact && ui.selectedMessageIds.isNotEmpty) ? 80 : 16,
              ),
              gridDelegate: gridDelegate,
              labels: s,
              onPageChanged: (_) {
                if (_chromeCollapsed) setState(() => _chromeCollapsed = false);
              },
              itemBuilder: (_, i) {
                if (i < listing.folders.length) {
                  final name = listing.folders[i];
                  final folderPath = '${vp.currentFolder}$name/';
                  final meta = subfolderCovers[name];
                  final isOverlay =
                      (meta?.coverMessageId != null) ||
                      (meta?.formats.isNotEmpty ?? false);
                  return VaultFolderGridTile(
                    name: name,
                    counts: folderItemCount(vp.folderStats[name], s),
                    chatId: activeChatId,
                    coverMessageId: meta?.coverMessageId,
                    coverLocalPath: meta?.coverLocalPath,
                    formats: meta?.formats ?? const [],
                    coverService: coverService,
                    onOpen: () {
                      ui.clearSelection();
                      vp.goTo(folderPath);
                    },
                    menu: _folderMenu(context, folderPath, overlay: isOverlay),
                  );
                }
                final entry = listing.files[i - listing.folders.length];
                return VaultFileGridTile(
                  entry: entry,
                  chatId: activeChatId,
                  coverService: coverService,
                  selected: ui.isSelected(entry.messageId),
                  selectionMode: ui.selectedMessageIds.isNotEmpty,
                  onTap: () => _handleFileTap(entry, listing.files, compact: compact),
                  onDoubleTap: compact
                      ? null
                      : (isInTrash(entry.path) ? () {} : () => widget.onOpenFile(entry)),
                  onLongPress: () => _handleFileLongPress(entry, compact: compact),
                  onSecondaryTapUp: (d) => _showFileContextMenu(context, entry, d, listing.files),
                  onAction: (a) => _onFileAction(context, entry, a),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final vp = context.watch<VaultProvider>();
    final ui = context.watch<DriveUiProvider>();
    final viewMode = ui.viewMode;
    final showBreadcrumb =
        vp.scope == BrowseScope.folders && (vp.currentFolder != '/' || ui.resultFolder == '/');

    if (_lastFolder != vp.currentFolder) {
      _lastFolder = vp.currentFolder;
      _chromeCollapsed = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.read<DriveUiProvider>().clearSelection();
      });
    }
    if (_lastScope != vp.scope || _lastViewMode != viewMode) {
      _lastScope = vp.scope;
      _lastViewMode = viewMode;
      _chromeCollapsed = false;
    }

    final compact = AppBreakpoints.isCompact(context);
    final selected = ui.selectedMessageIds.isNotEmpty
        ? _selectedEntries(vp, ui)
        : const <VaultEntry>[];
    final inMobileSelection = compact && selected.isNotEmpty;
    final visibleFiles = inMobileSelection ? vp.listing.files : const <VaultEntry>[];
    final allVisibleSelected = inMobileSelection &&
        visibleFiles.isNotEmpty &&
        visibleFiles.every((e) => ui.isSelected(e.messageId));
    final selectionInTrash =
        inMobileSelection && selected.every((e) => isInTrash(e.path));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (inMobileSelection)
          MobileSelectionBar(
            count: selected.length,
            allSelected: allVisibleSelected,
            inTrash: selectionInTrash,
            onClear: ui.clearSelection,
            onToggleSelectAll: () {
              if (allVisibleSelected) {
                ui.clearSelection();
              } else {
                ui.selectAll(visibleFiles.map((e) => e.messageId));
              }
            },
            onRestore: selectionInTrash
                ? () async {
                    try {
                      await _restoreFiles(context, selected);
                      if (mounted) {
                        ui.clearSelection();
                        await vp.refresh();
                      }
                    } catch (e) {
                      _showError(e);
                    }
                  }
                : null,
            onDeleteForever: selectionInTrash
                ? () async {
                    try {
                      await _deleteFiles(context, selected);
                      if (mounted) {
                        ui.clearSelection();
                        await vp.refresh();
                      }
                    } catch (e) {
                      _showError(e);
                    }
                  }
                : null,
            onMove: selectionInTrash
                ? null
                : () async {
                    try {
                      await _moveFiles(context, selected);
                      if (mounted) {
                        ui.clearSelection();
                        await vp.refresh();
                      }
                    } catch (e) {
                      _showError(e);
                    }
                  },
            onTrash: selectionInTrash
                ? null
                : () async {
                    try {
                      await _deleteFiles(context, selected);
                      if (mounted) {
                        ui.clearSelection();
                        await vp.refresh();
                      }
                    } catch (e) {
                      _showError(e);
                    }
                  },
            onDownload: selectionInTrash
                ? null
                : () async {
                    try {
                      for (final e in selected) {
                        await widget.onSaveFile(e);
                      }
                    } catch (e) {
                      _showError(e);
                    }
                  },
            onPinOffline: (!selectionInTrash && widget.onPinOffline != null)
                ? () async {
                    try {
                      for (final e in selected) {
                        await widget.onPinOffline!(e);
                      }
                    } catch (e) {
                      _showError(e);
                    }
                  }
                : null,
          ),
        if (showBreadcrumb)
          _collapsibleChrome(
            enabled: compact,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Material(
                  color: Theme.of(context).colorScheme.surface,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: AppUiTokens.subHeaderHeight,
                    ),
                    child: DriveBreadcrumb(
                      onSelectPath: (path) {
                        final result = ui.resultFolder;
                        if (result != null && !path.startsWith(result)) ui.closeSearch();
                        vp.goTo(path);
                      },
                      onBackToResults: vp.currentFolder == ui.resultFolder
                          ? ui.openSearch
                          : null,
                    ),
                  ),
                ),
                const Divider(height: 1),
              ],
            ),
          ),
        if (vp.syncing) ...[
          const LinearProgressIndicator(minHeight: 2),
          Builder(
            builder: (ctx) {
              final theme = Theme.of(ctx);
              final cs = theme.colorScheme;
              final s = ctx.watch<AppSettingsProvider>().labels;
              final statusText = vp.scannedCount > 0
                  ? '${s['syncing']!} (${vp.scannedCount} ${s['sync_items']!})'
                  : s['syncing']!;
              return Material(
                color: cs.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    children: [
                      Icon(Icons.sync_rounded, size: 14, color: cs.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          statusText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          const Divider(height: 1),
        ],
        if (isTrashOrInTrash(vp.currentFolder))
          Builder(
            builder: (ctx) {
              final trashCount =
                  vp.allEntries.where((e) => isInTrash(e.path)).length;
              if (trashCount == 0) return const SizedBox.shrink();
              final theme = Theme.of(ctx);
              final cs = theme.colorScheme;
              final settings = ctx.watch<AppSettingsProvider>();
              final s = settings.labels;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Material(
                    color: cs.surfaceContainerLow,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.delete_outline_rounded,
                            size: 16,
                            color: cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              settings.t(
                                'trash_summary_count',
                                {'count': '$trashCount'},
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            key: const ValueKey('trash-empty-all-btn'),
                            style: TextButton.styleFrom(
                              foregroundColor: cs.error,
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: const Icon(
                              Icons.delete_forever_outlined,
                              size: 18,
                            ),
                            label: Text(s['trash_empty_all']!),
                            onPressed: () => unawaited(
                              _confirmEmptyTrash(ctx, vp, ui, trashCount),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                ],
              );
            },
          ),
        Expanded(
          child: Stack(
            children: [
              VaultContextMenuRegion(
                enabled: !isTrashOrInTrash(vp.currentFolder),
                onAction: _onContextAction,
                child: vp.loadingListing
                    ? const Center(child: CircularProgressIndicator())
                    : viewMode == VaultViewMode.list
                    ? _listBody(context, vp, ui)
                    : _gridBody(context, vp, ui),
              ),
              if (!compact)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 20,
                  child: _floatingSelectionBar(context, ui, vp),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
