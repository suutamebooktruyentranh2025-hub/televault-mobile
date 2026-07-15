import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/vault_provider.dart';
import '../services/index_db.dart';
import '../utils/entry_name.dart';
import '../utils/trash.dart';
import 'app_breakpoints.dart';
import 'app_skeleton.dart';
import 'app_ui_components.dart';
import 'floating_selection_bar.dart';
import 'text_prompt_dialog.dart';
import 'vault_browser_views.dart';
import 'vault_context_menu.dart';
import 'vault_folder_picker.dart';

class SearchResultsBody extends StatefulWidget {
  final String query;
  final VaultSearchScope searchScope;
  final String currentFolder;
  final void Function(VaultEntry) onOpenFile;
  final void Function(VaultEntry) onPreviewFile;
  final Future<void> Function(VaultEntry) onSaveFile;

  const SearchResultsBody({
    super.key,
    required this.query,
    this.searchScope = VaultSearchScope.allVault,
    this.currentFolder = '/',
    required this.onOpenFile,
    required this.onPreviewFile,
    required this.onSaveFile,
  });

  @override
  State<SearchResultsBody> createState() => _SearchResultsBodyState();
}

class _SearchResultsBodyState extends State<SearchResultsBody> {
  List<VaultEntry> _results = [];
  var _loading = false;
  var _searchGen = 0;

  @override
  void initState() {
    super.initState();
    _runSearch();
  }

  @override
  void didUpdateWidget(SearchResultsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query ||
        oldWidget.searchScope != widget.searchScope ||
        (widget.searchScope == VaultSearchScope.currentFolder &&
            oldWidget.currentFolder != widget.currentFolder)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.read<DriveUiProvider>().clearSelection();
      });
      _runSearch();
    }
  }

  Future<void> _runSearch() async {
    if (!mounted) return;
    final gen = ++_searchGen;
    final trimmed = widget.query.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _results = [];
        _loading = false;
      });
      return;
    }
    setState(() => _loading = true);
    try {
      final db = context.read<SessionProvider>().boot.db;
      final bool scoped = widget.searchScope == VaultSearchScope.currentFolder;
      final String normalizedFolder =
          IndexDb.normalizeFolderPrefix(widget.currentFolder) ?? '/';
      final results = scoped
          ? await db.search(
              query: trimmed,
              folderPrefix: normalizedFolder,
              directChildrenOnly: normalizedFolder == '/',
              includeTrash: isTrashOrInTrash(normalizedFolder),
            )
          : await db.search(query: trimmed);
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results = results.where((e) => !e.isDir).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results = [];
        _loading = false;
      });
      _showError(e);
    }
  }

  void _showError(Object error) {
    if (!mounted) return;
    final settings = context.read<AppSettingsProvider>();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(settings.t('action_failed', {'error': '$error'}))),
    );
  }

  List<VaultEntry> _visibleFiles(DriveUiProvider ui) {
    return sortVaultEntries(
      _results,
      field: ui.sortField,
      direction: ui.sortDirection,
    );
  }

  List<VaultEntry> _selectedEntries(List<VaultEntry> files, DriveUiProvider ui) {
    final byId = {for (final e in files) e.messageId: e};
    return ui.selectedMessageIds.map((id) => byId[id]).whereType<VaultEntry>().toList();
  }

  List<VaultEntry> _targetsForAction(VaultEntry anchor, List<VaultEntry> files, DriveUiProvider ui) {
    final selected = _selectedEntries(files, ui);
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

  Future<void> _restoreFiles(BuildContext context, List<VaultEntry> entries) async {
    if (entries.isEmpty) return;
    final vault = context.read<SessionProvider>().vault!;
    await vault.restoreEntries(entries.map((e) => e.messageId).toList());
  }

  Future<void> _deleteFiles(BuildContext context, List<VaultEntry> entries) async {
    if (entries.isEmpty || !mounted) return;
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

  Future<void> _afterFileMutation() async {
    if (!mounted) return;
    final ui = context.read<DriveUiProvider>();
    ui.clearSelection();
    await context.read<VaultProvider>().refresh();
    if (!mounted) return;
    await _runSearch();
  }

  Future<void> _onFileAction(BuildContext context, VaultEntry e, String action) async {
    final session = context.read<SessionProvider>();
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
          return;
        case 'save':
          await widget.onSaveFile(e);
          return;
      }
      if (context.mounted) await _afterFileMutation();
    } catch (err) {
      _showError(err);
    }
  }

  Future<void> _showFileContextMenu(
    BuildContext context,
    VaultEntry entry,
    TapUpDetails details,
    List<VaultEntry> visibleFiles,
  ) async {
    final ui = context.read<DriveUiProvider>();
    if (!ui.isSelected(entry.messageId)) {
      ui.selectOnly(entry.messageId);
    }
    final targets = _targetsForAction(entry, visibleFiles, ui);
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
          return;
        case VaultFileContextAction.move:
          await _moveFiles(context, targets);
        case VaultFileContextAction.restore:
          await _restoreFiles(context, targets);
        case VaultFileContextAction.delete:
          await _deleteFiles(context, targets);
      }
      if (context.mounted) await _afterFileMutation();
    } catch (err) {
      _showError(err);
    }
  }

  Widget _floatingSelectionBar(
    BuildContext context,
    DriveUiProvider ui,
    List<VaultEntry> files,
  ) {
    if (ui.selectedMessageIds.isEmpty) return const SizedBox.shrink();
    final selected = _selectedEntries(files, ui);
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
                if (context.mounted) await _afterFileMutation();
              } catch (e) {
                _showError(e);
              }
            }
          : null,
      onDeleteForever: inTrash
          ? () async {
              try {
                await _deleteFiles(context, selected);
                if (context.mounted) await _afterFileMutation();
              } catch (e) {
                _showError(e);
              }
            }
          : null,
      onDownload: inTrash
          ? null
          : () async {
              for (final e in selected) {
                await widget.onSaveFile(e);
              }
            },
      onMove: inTrash
          ? null
          : () async {
              try {
                await _moveFiles(context, selected);
                if (context.mounted) await _afterFileMutation();
              } catch (e) {
                _showError(e);
              }
            },
      onTrash: inTrash
          ? null
          : () async {
              try {
                await _deleteFiles(context, selected);
                if (context.mounted) await _afterFileMutation();
              } catch (e) {
                _showError(e);
              }
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final trimmed = widget.query.trim();
    if (trimmed.isEmpty) return const SizedBox.shrink();

    final settings = context.watch<AppSettingsProvider>();
    final ui = context.watch<DriveUiProvider>();
    final theme = Theme.of(context);
    final compact = AppBreakpoints.isCompact(context);
    final hPad = AppBreakpoints.horizontalInset(context);

    if (_loading) return const AppListSkeleton();

    final files = _visibleFiles(ui);
    if (files.isEmpty) {
      return AppEmptyState(
        icon: Icons.search_off_rounded,
        title: settings.t('search_no_results', {'query': trimmed}),
      );
    }

    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact)
              Padding(
                padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 2),
                child: Text(
                  settings.t('search_results_count', {'count': '${files.length}'}),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (compact)
              VaultCompactSortBar(
                totalCount: files.length,
                sortField: ui.sortField,
                sortDirection: ui.sortDirection,
                onSort: ui.setSort,
                labels: settings.labels,
              )
            else
              VaultListHeader(
                sortField: ui.sortField,
                sortDirection: ui.sortDirection,
                onSort: ui.setSort,
                labels: settings.labels,
              ),
            const Divider(height: 1),
            Expanded(
              child: ui.viewMode == VaultViewMode.grid
                  ? GridView.builder(
                      padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 88),
                      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: compact ? 176.0 : 180.0,
                        mainAxisExtent: math.max(
                          152.0,
                          110.0 +
                              MediaQuery.textScalerOf(context).scale(14) * 3.0,
                        ),
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: files.length,
                      itemBuilder: (context, i) {
                        final entry = files[i];
                        return VaultFileGridTile(
                          entry: entry,
                          selected: ui.isSelected(entry.messageId),
                          onTap: () => _handleFileTap(entry, files),
                          onDoubleTap: isInTrash(entry.path)
                              ? () {}
                              : () => widget.onOpenFile(entry),
                          onLongPress: () =>
                              ui.toggleSelected(entry.messageId),
                          onSecondaryTapUp: (d) =>
                              _showFileContextMenu(context, entry, d, files),
                          onAction: (a) => _onFileAction(context, entry, a),
                        );
                      },
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 88),
                      itemCount: files.length,
                      itemBuilder: (context, i) {
                        final entry = files[i];
                        return VaultFileListRow(
                          entry: entry,
                          selected: ui.isSelected(entry.messageId),
                          onTap: () => _handleFileTap(entry, files),
                          onDoubleTap: isInTrash(entry.path)
                              ? () {}
                              : () => widget.onOpenFile(entry),
                          onLongPress: () => ui.toggleSelected(entry.messageId),
                          onSecondaryTapUp: (d) =>
                              _showFileContextMenu(context, entry, d, files),
                          onAction: (a) => _onFileAction(context, entry, a),
                        );
                      },
                    ),
            ),
          ],
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 20,
          child: _floatingSelectionBar(context, ui, files),
        ),
      ],
    );
  }
}
