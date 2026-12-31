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
import '../services/offline_download_service.dart';
import '../utils/entry_name.dart';
import '../utils/trash.dart';
import 'app_breakpoints.dart';
import 'app_skeleton.dart';
import 'app_ui_components.dart';
import 'floating_selection_bar.dart';
import 'paginated_vault_grid.dart';
import 'text_prompt_dialog.dart';
import 'vault_browser_views.dart';
import 'vault_context_menu.dart';
import 'vault_folder_picker.dart';
import 'vault_search_history.dart';
import 'vault_search_results.dart';

class SearchResultsBody extends StatefulWidget {
  final String query;
  final VaultSearchScope searchScope;
  final bool foldersOnly;
  final bool vaultSearch;
  final bool inTrash;
  final String currentFolder;
  final void Function(VaultEntry) onOpenFile;
  final void Function(VaultEntry) onPreviewFile;
  final Future<void> Function(VaultEntry) onSaveFile;
  final Future<void> Function(VaultEntry)? onPinOffline;
  final Future<void> Function(VaultEntry)? onUnpinOffline;
  final ValueChanged<String>? onOpenFolder;

  const SearchResultsBody({
    super.key,
    required this.query,
    this.searchScope = VaultSearchScope.allVault,
    this.foldersOnly = false,
    this.vaultSearch = false,
    this.inTrash = false,
    this.currentFolder = '/',
    required this.onOpenFile,
    required this.onPreviewFile,
    required this.onSaveFile,
    this.onPinOffline,
    this.onUnpinOffline,
    this.onOpenFolder,
  });

  @override
  State<SearchResultsBody> createState() => _SearchResultsBodyState();
}

class _SearchResultsBodyState extends State<SearchResultsBody> {
  List<VaultEntry> _results = [];
  List<FolderSearchMatch> _folders = [];
  var _loading = false;
  var _searchGen = 0;
  SearchOrder? _sortedBy;
  ScrollController? _scroll;
  VaultViewMode? _scrollMode;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.vaultSearch) return;
    final ui = context.watch<DriveUiProvider>();
    if (_scrollMode == ui.viewMode) return;
    _scrollMode = ui.viewMode;
    _scroll?.dispose();
    final controller = ScrollController(
      initialScrollOffset: ui.searchOffset,
      keepScrollOffset: false,
    );
    controller.addListener(() {
      if (!controller.hasClients) return;
      final position = controller.position;
      if (!position.hasContentDimensions) return;
      ui.searchOffset = position.pixels.clamp(0.0, position.maxScrollExtent);
    });
    _scroll = controller;
  }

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
        oldWidget.foldersOnly != widget.foldersOnly ||
        oldWidget.inTrash != widget.inTrash ||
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
        _folders = [];
        _loading = false;
      });
      return;
    }
    setState(() => _loading = true);
    try {
      final db = context.read<SessionProvider>().activeVaultDb;
      final List<VaultEntry> nextFiles;
      final List<FolderSearchMatch> nextFolders;
      if (widget.inTrash) {
        final matched = await db.search(
          query: trimmed,
          folderPrefix: kTrashFolder,
          includeTrash: true,
        );
        nextFiles = matched.where((e) => !e.isDir).toList();
        nextFolders = const [];
      } else if (widget.foldersOnly) {
        final matchedFolders = await db.searchFolders(query: trimmed, namesOnly: widget.vaultSearch);
        nextFiles = const [];
        nextFolders = widget.onOpenFolder == null ? const [] : matchedFolders;
      } else {
        final bool scoped =
            widget.searchScope == VaultSearchScope.currentFolder;
        final String normalizedFolder =
            IndexDb.normalizeFolderPrefix(widget.currentFolder) ?? '/';
        final matched = scoped
            ? await db.search(
                query: trimmed,
                folderPrefix: normalizedFolder,
                directChildrenOnly: normalizedFolder == '/',
                includeTrash: isTrashOrInTrash(normalizedFolder),
              )
            : await db.search(query: trimmed, namesOnly: widget.vaultSearch);
        nextFiles = matched.where((e) => !e.isDir).toList();
        nextFolders = const [];
      }
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _sortedBy = null;
        _results = nextFiles;
        _folders = nextFolders;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results = [];
        _folders = [];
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

  Future<void> _handleFileTap(VaultEntry entry, List<VaultEntry> visibleFiles) async {
    final ui = context.read<DriveUiProvider>();
    if (AppBreakpoints.isCompact(context) && ui.selectedMessageIds.isNotEmpty) {
      ui.toggleSelected(entry.messageId);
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
    } else if (widget.vaultSearch && ui.selectedMessageIds.isEmpty) {
      final s = context.read<AppSettingsProvider>();
      rememberSearch(context.read<SessionProvider>().accountDb, widget.query);
      await showAppOptionsSheet<String>(
        context,
        title: entry.displayName,
        subtitle: _parentLabel(entry.parent),
        options: [
          AppSheetOption(value: 'preview', label: s.t('action_preview'), icon: Icons.visibility_outlined),
          AppSheetOption(value: 'parent', label: s.t('search_open_parent'), icon: Icons.folder_open_rounded),
        ],
        onSelected: (action) {
          if (!mounted) return;
          if (action == 'parent') {
            widget.onOpenFolder?.call(entry.parent);
          } else {
            widget.onPreviewFile(entry);
          }
        },
      );
    } else {
      ui.selectOnly(entry.messageId);
    }
  }

  String _parentLabel(String path) => path == '/'
      ? context.read<VaultProvider>().activeVaultTitle
      : path.split('/').where((segment) => segment.isNotEmpty).join(' › ');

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
      db: context.read<SessionProvider>().activeVaultDb,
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
    if (!mounted || widget.vaultSearch) return;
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
        case 'pin_offline':
          if (widget.onPinOffline != null) await widget.onPinOffline!(e);
          return;
        case 'unpin_offline':
          if (widget.onUnpinOffline != null) await widget.onUnpinOffline!(e);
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
          return;
        case VaultFileContextAction.unpinOffline:
          if (widget.onUnpinOffline != null) {
            for (final e in targets) {
              await widget.onUnpinOffline!(e);
            }
          }
          return;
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

    if (widget.vaultSearch && _sortedBy != ui.searchOrder) {
      sortSearchMatches(_folders, ui.searchOrder, trimmed, (f) => f.name, (f) => f.path);
      sortSearchMatches(_results, ui.searchOrder, trimmed, (e) => e.displayName, (e) => e.path);
      if (_sortedBy != null && _scroll!.hasClients) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll!.hasClients) _scroll!.jumpTo(0);
        });
      }
      _sortedBy = ui.searchOrder;
    }
    final files = widget.vaultSearch ? _results : _visibleFiles(ui);
    final folders = _folders;
    final totalCount = folders.length + files.length;
    if (totalCount == 0) {
      return Column(
        children: [
          if (widget.vaultSearch) const VaultSearchToolbar(0),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: AppEmptyState(
                  icon: Icons.search_off_rounded,
                  title: settings.t('search_no_results', {'query': trimmed}),
                  action: widget.vaultSearch
                      ? TextButton(
                          onPressed: ui.toggleSearchFoldersOnly,
                          child: Text(settings.t(widget.foldersOnly
                              ? 'search_in_files'
                              : 'search_in_folders')),
                        )
                      : null,
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.vaultSearch && !compact)
              Padding(
                padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 2),
                child: Text(
                  settings.t('search_results_count', {'count': '$totalCount'}),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (widget.vaultSearch)
              VaultSearchToolbar(totalCount)
            else if (compact)
              VaultCompactSortBar(
                totalCount: totalCount,
                sortField: ui.sortField,
                sortDirection: ui.sortDirection,
                onSort: ui.setSort,
                onSortDirection: ui.setSortDirection,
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
                  ? PaginatedVaultGrid(
                      resetKey: (
                        widget.query,
                        widget.searchScope,
                        widget.foldersOnly,
                        widget.inTrash,
                        widget.currentFolder,
                        ui.searchOrder,
                        ui.sortField,
                        ui.sortDirection,
                      ),
                      totalCount: totalCount,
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
                      controller: _scroll,
                      labels: settings.labels,
                      onPageChanged: (_) {
                        if (widget.vaultSearch) ui.searchOffset = 0;
                      },
                      itemBuilder: (context, i) {
                        if (i < folders.length) {
                          final folder = folders[i];
                          return VaultFolderGridTile(
                            name: folder.name,
                            subtitle: widget.vaultSearch
                                ? _parentLabel(folder.parentPath)
                                : (folder.parentPath == '/' ? null : folder.parentPath),
                            searchTitle: widget.vaultSearch
                                ? SearchMatchTitle(folder.name, trimmed)
                                : null,
                            onOpen: () => widget.onOpenFolder?.call(folder.path),
                          );
                        }
                        final entry = files[i - folders.length];
                        return VaultFileGridTile(
                          chatId: context.read<SessionProvider?>()?.activeVaultChatId,
                          entry: entry,
                          searchTitle: widget.vaultSearch
                              ? SearchMatchTitle(entry.displayName, trimmed)
                              : null,
                          searchPath: widget.vaultSearch ? _parentLabel(entry.parent) : null,
                          selected: ui.isSelected(entry.messageId),
                          selectionMode: ui.selectedMessageIds.isNotEmpty,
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
                      controller: _scroll,
                      itemCount: totalCount,
                      itemBuilder: (context, i) {
                        if (i < folders.length) {
                          final folder = folders[i];
                          return VaultFolderListRow(
                            name: folder.name,
                            subtitle: widget.vaultSearch
                                ? _parentLabel(folder.parentPath)
                                : (folder.parentPath == '/' ? null : folder.parentPath),
                            searchTitle: widget.vaultSearch
                                ? SearchMatchTitle(folder.name, trimmed)
                                : null,
                            trailing: widget.vaultSearch
                                ? Icon(Icons.chevron_right_rounded,
                                    size: 19, color: theme.colorScheme.onSurfaceVariant)
                                : null,
                            mtime: folder.mtime,
                            size: folder.size,
                            onOpen: () => widget.onOpenFolder?.call(folder.path),
                          );
                        }
                        final entry = files[i - folders.length];
                        return VaultFileListRow(
                          chatId: context.read<SessionProvider?>()?.activeVaultChatId,
                          entry: entry,
                          searchTitle: widget.vaultSearch
                              ? SearchMatchTitle(entry.displayName, trimmed)
                              : null,
                          searchPath: widget.vaultSearch ? _parentLabel(entry.parent) : null,
                          selected: ui.isSelected(entry.messageId),
                          selectionMode: ui.selectedMessageIds.isNotEmpty,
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
