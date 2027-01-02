import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/shared_vault_provider.dart';
import '../providers/vault_provider.dart';
import '../screens/transfers_screen.dart';
import '../services/telegram/channel_service.dart';
import '../services/transfer_service.dart';
import '../utils/search_history.dart';
import '../utils/trash.dart';
import 'app_breakpoints.dart';
import 'app_ui_components.dart';
import 'vault_search_history.dart';
import 'vault_menu_items.dart';

enum _VaultAction { covers, rescan }

/// Vault selection and contextual actions above the search field.
class DriveTopBar extends StatefulWidget {
  final List<SharedVaultInfo> ownedVaults;
  final ValueChanged<int>? onSelectOwnedVault;
  final bool showMenuButton;
  final VoidCallback? onMenuPressed;
  final VoidCallback? onCloseSearch;
  final bool showCompactMenuButton;
  final VoidCallback? onCompactMenuPressed;
  final VoidCallback? onRescanPressed;
  final VoidCallback? onPrefetchCoversPressed;
  final bool prefetchCoversRunning;
  final VoidCallback? onNewActionPressed;

  const DriveTopBar({
    super.key,
    this.ownedVaults = const [],
    this.onSelectOwnedVault,
    this.showMenuButton = false,
    this.onMenuPressed,
    this.onCloseSearch,
    this.showCompactMenuButton = false,
    this.onCompactMenuPressed,
    this.onRescanPressed,
    this.onPrefetchCoversPressed,
    this.prefetchCoversRunning = false,
    this.onNewActionPressed,
  });

  @override
  State<DriveTopBar> createState() => _DriveTopBarState();
}

class _DriveTopBarState extends State<DriveTopBar> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  DriveSection? _lastSection;
  List<String> _searchHistory = const [];
  bool _searchExpanded = false;

  @override
  void initState() {
    super.initState();
    String initialQuery = '';
    try {
      initialQuery = context.read<DriveUiProvider>().searchQuery;
    } catch (_) {}
    _controller = TextEditingController(text: initialQuery);
    _focusNode = FocusNode()..addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (_focusNode.hasFocus) {
      final ui = context.read<DriveUiProvider>();
      final vp = context.read<VaultProvider?>();
      if (ui.section == DriveSection.vault && vp != null &&
          !isTrashOrInTrash(vp.currentFolder)) {
        ui.openSearch();
        return;
      }
      _loadSearchHistory();
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadSearchHistory() async {
    try {
      final session = context.read<SessionProvider>();
      if (!session.hasBoot) return;
      final loaded = await session.accountDb.getSearchHistory();
      if (mounted) setState(() => _searchHistory = loaded);
    } catch (_) {}
  }

  Future<void> _saveSearchTerm(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    try {
      final session = context.read<SessionProvider>();
      if (!session.hasBoot) return;
      final latest = await session.accountDb.getSearchHistory();
      final next = addSearchHistory(latest, trimmed);
      await session.accountDb.setSearchHistory(next);
      if (mounted) setState(() => _searchHistory = next);
    } catch (_) {}
  }

  Future<void> _removeSearchTerm(String query) async {
    try {
      final session = context.read<SessionProvider>();
      if (!session.hasBoot) return;
      final latest = await session.accountDb.getSearchHistory();
      final next = removeSearchHistoryItem(latest, query);
      await session.accountDb.setSearchHistory(next);
      if (mounted) setState(() => _searchHistory = next);
    } catch (_) {}
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  TransferQueue? _maybeQueue(BuildContext context) {
    try {
      return context.read<SessionProvider>().queue;
    } catch (_) {
      return null;
    }
  }

  VaultProvider? _maybeVault(BuildContext context) {
    try {
      return Provider.of<VaultProvider>(context);
    } catch (_) {
      return null;
    }
  }

  SharedVaultProvider? _maybeSharedVault(BuildContext context) {
    try {
      return Provider.of<SharedVaultProvider>(context);
    } catch (_) {
      return null;
    }
  }

  Widget _buildPrimaryPill(
    BuildContext context,
    DriveUiProvider ui,
    VaultProvider? vp,
    Map<String, String> s,
    bool inTrash,
  ) {
    if (ui.section == DriveSection.vault && !inTrash && vp != null &&
        widget.ownedVaults.isNotEmpty && widget.onSelectOwnedVault != null) {
      final activeId = vp.activeChatId;
      final active = widget.ownedVaults
          .where((v) => v.chatId == activeId)
          .firstOrNull;
      final title = s['vault_my_vaults_section']!;
      return Tooltip(
        message: title,
        child: Semantics(
          button: true,
          child: InkWell(
            key: const ValueKey('header-vault-picker'),
            borderRadius: BorderRadius.circular(20),
            onTap: () => showAppOptionsSheet<int>(
              context,
              title: title,
              options: [
                for (final vault in widget.ownedVaults)
                  AppSheetOption<int>(
                    optionKey: ValueKey('header-vault-${vault.chatId}'),
                    value: vault.chatId,
                    label: vault.title,
                    icon: Icons.cloud_outlined,
                    selected: vault.chatId == activeId,
                  ),
              ],
              onSelected: (id) {
                if (id != vp.activeChatId) widget.onSelectOwnedVault?.call(id);
              },
            ),
            child: _HeaderSectionPill(
              icon: Icons.cloud_outlined,
              label: active?.title ?? vp.activeVaultTitle,
              dropdown: true,
            ),
          ),
        ),
      );
    }
    if (ui.section == DriveSection.youtube) {
      final isSync = ui.youtubeSectionMode == YoutubeSectionMode.sync;
      final title = s['youtube_title'] ?? 'YouTube';
      final activeLabel = isSync
          ? (s['youtube_section_sync'] ?? title)
          : (s['youtube_section_playlist'] ?? 'Playlist');
      final activeIcon =
          isSync ? Icons.sync_rounded : Icons.playlist_play_rounded;
      return Tooltip(
        message: title,
        child: Semantics(
          button: true,
          child: InkWell(
            key: const ValueKey('header-youtube-section-picker'),
            borderRadius: BorderRadius.circular(20),
            onTap: () => showAppOptionsSheet<YoutubeSectionMode>(
              context,
              sheetKey: const ValueKey('header-youtube-section-sheet'),
              title: title,
              options: [
                AppSheetOption<YoutubeSectionMode>(
                  optionKey: const ValueKey('youtube-section-opt-sync'),
                  value: YoutubeSectionMode.sync,
                  label: s['youtube_section_sync'] ?? title,
                  subtitle: s['youtube_section_sync_sub'],
                  icon: Icons.sync_rounded,
                  selected: isSync,
                ),
                AppSheetOption<YoutubeSectionMode>(
                  optionKey: const ValueKey('youtube-section-opt-playlist'),
                  value: YoutubeSectionMode.playlist,
                  label: s['youtube_section_playlist'] ?? 'Playlist',
                  subtitle: s['youtube_section_playlist_sub'],
                  icon: Icons.playlist_play_rounded,
                  selected: !isSync,
                ),
              ],
              onSelected: ui.setYoutubeSectionMode,
            ),
            child: _HeaderSectionPill(
              icon: activeIcon,
              label: activeLabel,
              dropdown: true,
            ),
          ),
        ),
      );
    }
    if (ui.section == DriveSection.transfers) {
      final queue = _maybeQueue(context);
      return StreamBuilder<void>(
        stream: queue?.changes.stream,
        builder: (context, _) {
          final uploadCount =
              queue?.tasks.where((t) => t.kind == TransferKind.upload).length ??
                  0;
          final downloadCount = queue?.tasks
                  .where((t) => t.kind == TransferKind.download)
                  .length ??
              0;
          final isUpload =
              ui.transferSectionMode == TransferSectionMode.upload;
          final title = s['transfers_title'] ?? 'Transfers';
          final uploadLabel = s['upload_tab_upload'] ?? 'Upload';
          final downloadLabel = s['upload_tab_download'] ?? 'Download';
          final activeLabel = isUpload
              ? '$uploadLabel ($uploadCount)'
              : '$downloadLabel ($downloadCount)';
          final activeIcon =
              isUpload ? Icons.upload_rounded : Icons.download_rounded;
          return Tooltip(
            message: title,
            child: Semantics(
              button: true,
              child: InkWell(
                key: const ValueKey('header-transfers-section-picker'),
                borderRadius: BorderRadius.circular(20),
                onTap: () => showAppOptionsSheet<TransferSectionMode>(
                  context,
                  sheetKey: const ValueKey('header-transfers-section-sheet'),
                  title: title,
                  options: [
                    AppSheetOption<TransferSectionMode>(
                      optionKey: const ValueKey('transfers-section-opt-upload'),
                      value: TransferSectionMode.upload,
                      label: '$uploadLabel ($uploadCount)',
                      icon: Icons.upload_rounded,
                      selected: isUpload,
                    ),
                    AppSheetOption<TransferSectionMode>(
                      optionKey:
                          const ValueKey('transfers-section-opt-download'),
                      value: TransferSectionMode.download,
                      label: '$downloadLabel ($downloadCount)',
                      icon: Icons.download_rounded,
                      selected: !isUpload,
                    ),
                  ],
                  onSelected: ui.setTransferSectionMode,
                ),
                child: _HeaderSectionPill(
                  icon: activeIcon,
                  label: activeLabel,
                  dropdown: true,
                ),
              ),
            ),
          );
        },
      );
    }
    final (IconData icon, String label) = switch (ui.section) {
      DriveSection.vault when inTrash => (
          Icons.delete_outline_rounded,
          s['nav_trash'] ?? 'Trash',
        ),
      DriveSection.vault => (
          Icons.home_rounded,
          s['nav_vault'] ?? 'My Vault',
        ),
      DriveSection.sharedVaults => (
          Icons.people_rounded,
          s['shared_vault_title'] ?? 'Shared with me',
        ),
      DriveSection.tags => (
          Icons.label_rounded,
          s['nav_tags'] ?? 'Tags',
        ),
      DriveSection.transfers => (
          Icons.swap_vert_rounded,
          s['transfers_title'] ?? 'Transfers',
        ),
      DriveSection.downloads => (
          Icons.offline_pin_rounded,
          s['downloads_title'] ?? 'Library',
        ),
      DriveSection.youtube => (
          Icons.ondemand_video_rounded,
          s['youtube_title'] ?? 'YouTube',
        ),
      DriveSection.settings => (
          Icons.settings_rounded,
          s['settings_title'] ?? 'Settings',
        ),
    };
    return _HeaderSectionPill(icon: icon, label: label);
  }

  @override
  Widget build(BuildContext context) {
    final ui = context.watch<DriveUiProvider>();
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final queue = _maybeQueue(context);
    final vp = _maybeVault(context);
    final sv = _maybeSharedVault(context);
    final inTrash = ui.section == DriveSection.vault &&
        vp != null &&
        isTrashOrInTrash(vp.currentFolder);

    if (_lastSection != null && _lastSection != ui.section) {
      _searchExpanded = false;
      if (_focusNode.hasFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _focusNode.hasFocus) _focusNode.unfocus();
        });
      }
    }
    _lastSection = ui.section;

    if (_controller.text != ui.searchQuery) {
      final targetQuery = ui.searchQuery;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ui.searchQuery != targetQuery || _controller.text == targetQuery) return;
        _controller.value = TextEditingValue(
          text: targetQuery,
          selection: TextSelection.collapsed(offset: targetQuery.length),
        );
      });
    }

    final isCompact = AppBreakpoints.isCompact(context);
    final vaultSearch = vp != null &&
        ui.section == DriveSection.vault &&
        !inTrash;
    final canSearchHere = ui.isSearching ||
        ui.section == DriveSection.vault ||
        ui.section == DriveSection.sharedVaults ||
        ui.section == DriveSection.tags;
    final showSearchRow = !isCompact
        ? canSearchHere
        : (canSearchHere &&
            (_searchExpanded || ui.searchOpen || ui.searchQuery.trim().isNotEmpty));

    final showRescanBtn = ui.section == DriveSection.vault &&
        !inTrash &&
        widget.onRescanPressed != null;

    final showPrefetchCoversBtn = widget.onPrefetchCoversPressed != null &&
        ((ui.section == DriveSection.vault && !inTrash) ||
            (ui.section == DriveSection.sharedVaults &&
                sv?.activeVaultId != null &&
                !ui.isSearching));

    final showViewToggle = ui.section == DriveSection.vault ||
        (ui.section == DriveSection.sharedVaults && sv?.activeVaultId != null) ||
        ui.isSearching;

    final showSharedScanBtn = ui.section == DriveSection.sharedVaults &&
        sv != null &&
        sv.activeVaultId == null &&
        sv.vaults.isNotEmpty &&
        !ui.isSearching;

    final showClearTransfersBtn =
        ui.section == DriveSection.transfers && queue != null;

    final ButtonStyle compactIconStyle = IconButton.styleFrom(
      minimumSize: const Size(36, 36),
      fixedSize: const Size(36, 36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    return Material(
      elevation: 0,
      color: cs.surface,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: AppUiTokens.shellToolbarHeight,
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  (widget.showCompactMenuButton || widget.showMenuButton)
                      ? 8
                      : 12,
                  4,
                  8,
                  showSearchRow ? 2 : 4,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (widget.showCompactMenuButton) ...[
                      IconButton(
                        key: const ValueKey<String>('compact-menu-btn'),
                        style: compactIconStyle,
                        tooltip: s['menu_tooltip'] ?? 'Menu',
                        icon: const Icon(Icons.menu_rounded, size: 22),
                        onPressed: widget.onCompactMenuPressed,
                      ),
                      const SizedBox(width: 4),
                    ] else if (widget.showMenuButton) ...[
                      IconButton(
                        style: compactIconStyle,
                        tooltip: s['menu_tooltip'] ?? 'Menu',
                        icon: const Icon(Icons.menu_rounded, size: 22),
                        onPressed: widget.onMenuPressed,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _buildPrimaryPill(context, ui, vp, s, inTrash),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (showSharedScanBtn)
                          IconButton(
                            key: const ValueKey<String>(
                                'header-shared-scan-btn'),
                            style: compactIconStyle,
                            tooltip: s['shared_vault_scan'] ?? 'Scan',
                            onPressed: sv.scanning ? null : () => sv.discover(),
                            icon: sv.scanning
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: cs.primary,
                                    ),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 20),
                          ),
                        if (showClearTransfersBtn)
                          IconButton(
                            key: const ValueKey<String>(
                                'transfers_clear_finished_btn'),
                            style: compactIconStyle,
                            tooltip: s['upload_clear_finished'],
                            icon: const Icon(
                              Icons.cleaning_services_outlined,
                              size: 20,
                            ),
                            onPressed: () => clearFinishedTransfersWithFeedback(
                              context,
                              queue,
                              settings,
                            ),
                          ),
                        if (showPrefetchCoversBtn && ui.section == DriveSection.sharedVaults)
                          IconButton(
                            key: const ValueKey<String>(
                                'header-prefetch-covers-btn'),
                            style: compactIconStyle,
                            tooltip: s['cover_prefetch_tooltip'] ??
                                s['cover_prefetch_button'],
                            onPressed: widget.prefetchCoversRunning
                                ? null
                                : widget.onPrefetchCoversPressed,
                            icon: widget.prefetchCoversRunning
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: cs.primary,
                                    ),
                                  )
                                : const Icon(
                                    Icons.photo_library_outlined,
                                    size: 20,
                                  ),
                          ),
                        if (isCompact && canSearchHere)
                          IconButton(
                            key: const ValueKey<String>(
                                'header-search-toggle-btn'),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(34, 34),
                              fixedSize: const Size(34, 34),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              backgroundColor: showSearchRow
                                  ? AppUiTokens.softPrimaryFill(
                                      cs,
                                      theme.brightness,
                                    )
                                  : null,
                              foregroundColor:
                                  showSearchRow ? cs.primary : null,
                            ),
                            tooltip: s['search_hint'],
                            icon: Icon(
                              showSearchRow
                                  ? Icons.search_off_rounded
                                  : Icons.search_rounded,
                              size: 20,
                            ),
                            onPressed: () {
                              if (showSearchRow) {
                                setState(() => _searchExpanded = false);
                                _focusNode.unfocus();
                                if (vaultSearch && ui.searchOpen) {
                                  (widget.onCloseSearch ?? ui.closeSearch)();
                                } else if (ui.isSearching) {
                                  ui.clearSearch();
                                }
                              } else {
                                setState(() => _searchExpanded = true);
                                if (vaultSearch) ui.openSearch();
                                WidgetsBinding.instance
                                    .addPostFrameCallback((_) {
                                  if (mounted) _focusNode.requestFocus();
                                });
                              }
                            },
                          ),
                        if (widget.onNewActionPressed != null) ...[
                          const SizedBox(width: 2),
                          IconButton(
                            key: const ValueKey<String>(
                                'header-new-action-btn'),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(32, 32),
                              fixedSize: const Size(32, 32),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              backgroundColor: cs.primary,
                              foregroundColor: cs.onPrimary,
                            ),
                            tooltip: s['nav_new'],
                            icon: const Icon(Icons.add_rounded, size: 20),
                            onPressed: widget.onNewActionPressed,
                          ),
                        ],
                        if (showViewToggle)
                          IconButton(
                            key: const ValueKey<String>(
                                'header-view-toggle-btn'),
                            style: compactIconStyle,
                            tooltip: ui.viewMode == VaultViewMode.list
                                ? s['view_grid_tooltip']
                                : s['view_list_tooltip'],
                            icon: Icon(
                              ui.viewMode == VaultViewMode.list
                                  ? Icons.grid_view_rounded
                                  : Icons.view_list_rounded,
                              size: 20,
                            ),
                            onPressed: ui.toggleViewMode,
                          ),
                        if (ui.section == DriveSection.vault &&
                            (showPrefetchCoversBtn || showRescanBtn))
                          VaultMenuButton<_VaultAction>(
                            key: const ValueKey('header-vault-actions'),
                            title: s['vault_more_actions']!,
                            position: PopupMenuPosition.under,
                            borderRadius: BorderRadius.circular(18),
                            tooltip: s['vault_more_actions'],
                            icon: const Icon(Icons.more_vert_rounded, size: 22),
                            style: compactIconStyle,
                            padding: EdgeInsets.zero,
                            onSelected: (action) {
                              switch (action) {
                                case _VaultAction.covers:
                                  widget.onPrefetchCoversPressed?.call();
                                case _VaultAction.rescan:
                                  widget.onRescanPressed?.call();
                              }
                            },
                            itemBuilder: (_) => [
                              if (showPrefetchCoversBtn)
                                AppSheetOption(
                                  optionKey: const ValueKey('header-prefetch-covers-btn'),
                                  value: _VaultAction.covers,
                                  enabled: !widget.prefetchCoversRunning,
                                  icon: Icons.photo_library_outlined,
                                  label: s['cover_prefetch_button']!,
                                ),
                              if (showRescanBtn)
                                AppSheetOption(
                                  optionKey: const ValueKey('header-rescan-btn'),
                                  value: _VaultAction.rescan,
                                  icon: Icons.sync_rounded,
                                  label: s['rescan_vault']!,
                                ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (showSearchRow)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                child: LayoutBuilder(
                  builder: (context, bx) {
                    final maxScopeWidth =
                        (bx.maxWidth * 0.44).clamp(96.0, 168.0);
                    final active = ui.searchOpen;
                    void openSearch() {
                      ui.openSearch();
                      if (ui.searchQuery.trim().isEmpty) _focusNode.requestFocus();
                    }
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AppSearchCapsule(
                          controller: _controller,
                          focusNode: _focusNode,
                          hintText: s['search_hint']!,
                          leading: vaultSearch
                              ? IconButton(
                                  key: ValueKey(active ? 'vault-search-back' : 'vault-search-open'),
                                  tooltip: s[active
                                      ? 'search_close'
                                      : ui.searchQuery.isEmpty ? 'search_hint' : 'search_show_results'],
                                  style: compactIconStyle,
                                  icon: Icon(
                                    active ? Icons.arrow_back_rounded : Icons.search_rounded,
                                    size: 20,
                                  ),
                                  onPressed: active
                                      ? () {
                                          if (_searchExpanded && ui.searchQuery.trim().isEmpty) {
                                            setState(() => _searchExpanded = false);
                                          }
                                          (widget.onCloseSearch ?? ui.closeSearch)();
                                        }
                                      : openSearch,
                                )
                              : null,
                          onTap: vaultSearch ? ui.openSearch : null,
                          clearTooltip:
                              s['search_clear_tooltip'] ?? s['deselect_tooltip'],
                          onChanged: (value) {
                            if (!vaultSearch && value.trim().isEmpty) {
                              ui.clearSearch();
                            } else {
                              ui.setSearchQuery(value);
                            }
                          },
                          onSubmitted: (q) {
                            if (vaultSearch) {
                              rememberSearch(context.read<SessionProvider>().accountDb, q);
                              _focusNode.unfocus();
                            } else {
                              _saveSearchTerm(q);
                            }
                          },
                          onCleared: () {
                            if (vaultSearch && ui.searchOpen) {
                              if (!_searchExpanded) {
                                setState(() => _searchExpanded = true);
                              }
                              ui.setSearchQuery('');
                              _focusNode.requestFocus();
                            } else {
                              ui.clearSearch();
                            }
                          },
                          trailing: vaultSearch
                              ? _SearchTypePill(
                                  foldersOnly: ui.searchFoldersOnly,
                                  maxWidth: maxScopeWidth,
                                  labels: s,
                                  onTap: () => showAppOptionsSheet<bool>(
                                    context,
                                    title: s['search_by']!,
                                    options: [
                                      for (final folders in [true, false])
                                        AppSheetOption(
                                          value: folders,
                                          label: s[folders ? 'search_folders_only' : 'search_file_names']!,
                                          icon: folders ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
                                          selected: folders == ui.searchFoldersOnly,
                                        ),
                                    ],
                                    onSelected: (folders) {
                                      if (folders == ui.searchFoldersOnly) return;
                                      ui.setSearchFoldersOnly(folders);
                                      ui.openSearch();
                                    },
                                  ),
                                )
                              : null,
                        ),
                        if (!vaultSearch &&
                            _focusNode.hasFocus &&
                            ui.searchQuery.trim().isEmpty &&
                            _searchHistory.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  s['search_recent_title'] ?? 'Recent searches',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final term in _searchHistory.take(6))
                                      InputChip(
                                        label: Text(
                                          term,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                        avatar: const Icon(Icons.history_rounded, size: 14),
                                        visualDensity: VisualDensity.compact,
                                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        onPressed: () {
                                          _controller.value = TextEditingValue(
                                            text: term,
                                            selection: TextSelection.collapsed(offset: term.length),
                                          );
                                          ui.setSearchQuery(term);
                                          _saveSearchTerm(term);
                                        },
                                        onDeleted: () => _removeSearchTerm(term),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

final class _HeaderSectionPill extends StatelessWidget {
  const _HeaderSectionPill({
    required this.icon,
    required this.label,
    this.dropdown = false,
  });

  final IconData icon;
  final String label;
  final bool dropdown;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final double maxLabelWidth =
        screenWidth >= 600 ? 220.0 : (screenWidth < 360 ? 84.0 : 148.0);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: cs.primary),
              const SizedBox(width: 6),
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxLabelWidth),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
              if (dropdown) ...[
                const SizedBox(width: 4),
                Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: cs.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _SearchTypePill extends StatelessWidget {
  const _SearchTypePill({
    required this.foldersOnly,
    required this.maxWidth,
    required this.labels,
    required this.onTap,
  });

  final bool foldersOnly;
  final double maxWidth;
  final Map<String, String> labels;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final label = labels[foldersOnly ? 'search_folders_short' : 'search_files_short']!;
    return Tooltip(
      message: labels['search_by']!,
      child: Material(
        color: AppUiTokens.softPrimaryFill(cs, theme.brightness),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('vault_search_folders_only_pill'),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth, minHeight: 34),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(foldersOnly ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
                      size: 15, color: cs.primary),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(Icons.keyboard_arrow_down_rounded, size: 15, color: cs.primary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
