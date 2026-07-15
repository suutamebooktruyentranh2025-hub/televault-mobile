import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/vault_provider.dart';
import '../services/telegram/td_client.dart';
import '../services/vault_service.dart';
import '../utils/entry_name.dart';
import '../utils/trash.dart';
import '../widgets/app_breakpoints.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/drive_breadcrumb.dart';
import '../widgets/floating_selection_bar.dart';
import '../widgets/folder_tag_editor_dialog.dart';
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
  final VoidCallback onCreateFolderInCurrent;
  final VoidCallback onUploadFiles;
  final VoidCallback onUploadFolder;

  const BrowserScreen({
    super.key,
    required this.onOpenFile,
    required this.onPreviewFile,
    required this.onSaveFile,
    required this.onSaveFolder,
    required this.onCreateFolderInCurrent,
    required this.onUploadFiles,
    required this.onUploadFolder,
  });

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  String? _lastFolder;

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

  void _handleFileTap(VaultEntry entry, List<VaultEntry> visibleFiles) {
    final ui = context.read<DriveUiProvider>();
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
    final action = await showVaultFileContextMenu(
      context,
      globalPosition: details.globalPosition,
      inTrash: inTrash,
      selectionCount: targets.length,
    );
    if (action == null || !context.mounted) return;
    try {
      switch (action) {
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
      db: context.read<SessionProvider>().boot.db,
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
      db: context.read<SessionProvider>().boot.db,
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
          final db = session.boot.db;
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
      }
      if (mounted) {
        ui.clearSelection();
        await vp.refresh();
      }
    } catch (err) {
      _showError(err);
    }
  }

  Widget _folderMenu(BuildContext context, String folderPath) {
    final inTrash = isTrashFolder(folderPath) || isInTrash(folderPath);
    final s = context.read<AppSettingsProvider>().labels;
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert, size: 20),
      onSelected: (a) => _onFolderAction(context, folderPath, a),
      itemBuilder: (_) => inTrash
          ? [
              vaultPopupMenuItem(
                value: 'restore',
                icon: Icons.restore_from_trash_outlined,
                label: s['action_restore']!,
              ),
              vaultPopupMenuItem(
                value: 'delete',
                icon: Icons.delete_forever_outlined,
                label: s['action_delete_forever']!,
              ),
            ]
          : [
              vaultPopupMenuItem(
                value: 'save',
                icon: Icons.download_outlined,
                label: s['action_save_folder']!,
              ),
              vaultPopupMenuItem(
                value: 'tags',
                icon: Icons.label_outline,
                label: s['action_tags']!,
              ),
              vaultPopupMenuItem(
                value: 'rename',
                icon: Icons.drive_file_rename_outline,
                label: s['action_rename']!,
              ),
              vaultPopupMenuItem(
                value: 'move',
                icon: Icons.drive_file_move_outline,
                label: s['action_move']!,
              ),
              vaultPopupMenuItem(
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

  Widget _sortToolbar(
    BuildContext context,
    DriveUiProvider ui,
    Map<String, String> s,
    int totalCount,
  ) {
    if (AppBreakpoints.isCompact(context)) {
      return VaultCompactSortBar(
        totalCount: totalCount,
        sortField: ui.sortField,
        sortDirection: ui.sortDirection,
        onSort: ui.setSort,
        labels: s,
      );
    }
    return VaultListHeader(
      sortField: ui.sortField,
      sortDirection: ui.sortDirection,
      onSort: ui.setSort,
      labels: s,
    );
  }

  Widget _listBody(BuildContext context, VaultProvider vp, DriveUiProvider ui) {
    final s = context.watch<AppSettingsProvider>().labels;
    if (vp.scope == BrowseScope.stories) {
      final stories = vp.sortedStories(ui.sortField, ui.sortDirection);
      if (stories.isEmpty) return _emptyState(context, vp, s);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sortToolbar(context, ui, s, stories.length),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 88),
              itemCount: stories.length,
              itemBuilder: (context, i) {
                final story = stories[i];
                return VaultFolderListRow(
                  name: story.name,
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
        ],
      );
    }

    final listing = vp.sortedListing(ui.sortField, ui.sortDirection);
    if (listing.folders.isEmpty && listing.files.isEmpty) {
      return _emptyState(context, vp, s);
    }
    final all = vp.allEntries;
    final folderStats = computeSubfolderStats(all, vp.currentFolder);
    final defaultDate = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final totalCount = listing.folders.length + listing.files.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sortToolbar(context, ui, s, totalCount),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 88),
            itemCount: totalCount,
            itemBuilder: (context, i) {
              if (i < listing.folders.length) {
                final name = listing.folders[i];
                final folderPath = '${vp.currentFolder}$name/';
                final stats = folderStats[name];
                return VaultFolderListRow(
                  name: name,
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
                selected: ui.isSelected(entry.messageId),
                onTap: () => _handleFileTap(entry, listing.files),
                onDoubleTap: isInTrash(entry.path) ? () {} : () => widget.onOpenFile(entry),
                onLongPress: () => ui.toggleSelected(entry.messageId),
                onSecondaryTapUp: (d) => _showFileContextMenu(context, entry, d, listing.files),
                onAction: (a) => _onFileAction(context, entry, a),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _gridBody(BuildContext context, VaultProvider vp, DriveUiProvider ui) {
    final s = context.watch<AppSettingsProvider>().labels;
    final compact = AppBreakpoints.isCompact(context);
    final hPad = AppBreakpoints.horizontalInset(context);
    final scaledHeight = math.max(
      152.0,
      110.0 + MediaQuery.textScalerOf(context).scale(14) * 3.0,
    );
    final gridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: compact ? 176.0 : 180.0,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      mainAxisExtent: scaledHeight,
    );

    if (vp.scope == BrowseScope.stories) {
      final stories = vp.sortedStories(ui.sortField, ui.sortDirection);
      if (stories.isEmpty) return _emptyState(context, vp, s);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sortToolbar(context, ui, s, stories.length),
          const Divider(height: 1),
          Expanded(
            child: GridView.builder(
              padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 88),
              gridDelegate: gridDelegate,
              itemCount: stories.length,
              itemBuilder: (_, i) {
                final story = stories[i];
                return VaultFolderGridTile(
                  name: story.name,
                  subtitle: story.subtext.isNotEmpty ? story.subtext : null,
                  onOpen: () {
                    ui.clearSelection();
                    vp.goTo(story.path);
                  },
                  menu: _folderMenu(context, story.path),
                );
              },
            ),
          ),
        ],
      );
    }

    final listing = vp.sortedListing(ui.sortField, ui.sortDirection);
    if (listing.folders.isEmpty && listing.files.isEmpty) {
      return _emptyState(context, vp, s);
    }
    final totalCount = listing.folders.length + listing.files.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sortToolbar(context, ui, s, totalCount),
        const Divider(height: 1),
        Expanded(
          child: GridView.builder(
            padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 88),
            gridDelegate: gridDelegate,
            itemCount: totalCount,
            itemBuilder: (_, i) {
              if (i < listing.folders.length) {
                final name = listing.folders[i];
                final folderPath = '${vp.currentFolder}$name/';
                return VaultFolderGridTile(
                  name: name,
                  onOpen: () {
                    ui.clearSelection();
                    vp.goTo(folderPath);
                  },
                  menu: _folderMenu(context, folderPath),
                );
              }
              final entry = listing.files[i - listing.folders.length];
              return VaultFileGridTile(
                entry: entry,
                selected: ui.isSelected(entry.messageId),
                onTap: () => _handleFileTap(entry, listing.files),
                onDoubleTap: isInTrash(entry.path) ? () {} : () => widget.onOpenFile(entry),
                onLongPress: () => ui.toggleSelected(entry.messageId),
                onSecondaryTapUp: (d) => _showFileContextMenu(context, entry, d, listing.files),
                onAction: (a) => _onFileAction(context, entry, a),
              );
            },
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
        vp.scope == BrowseScope.folders && vp.currentFolder != '/';

    if (_lastFolder != vp.currentFolder) {
      _lastFolder = vp.currentFolder;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.read<DriveUiProvider>().clearSelection();
      });
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showBreadcrumb) ...[
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: AppUiTokens.subHeaderHeight,
              ),
              child: const DriveBreadcrumb(),
            ),
          ),
          const Divider(height: 1),
        ],
        Expanded(
          child: Stack(
            children: [
              VaultContextMenuRegion(
                enabled: !isTrashOrInTrash(vp.currentFolder),
                onAction: _onContextAction,
                child: viewMode == VaultViewMode.list
                    ? _listBody(context, vp, ui)
                    : _gridBody(context, vp, ui),
              ),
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
