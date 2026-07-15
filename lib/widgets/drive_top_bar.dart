import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/shared_vault_provider.dart';
import '../providers/vault_provider.dart';
import '../screens/transfers_screen.dart';
import '../services/transfer_service.dart';
import '../utils/trash.dart';
import 'app_ui_components.dart';
import 'browse_scope_dropdown.dart';

/// Unified Crawler Mobile-style 2-tier borderless top header:
/// - Row 1: Menu button + contextual pill (`BrowseScopeDropdown` on My Vault,
///   section pill on other tabs) + compact utility actions (Sync, Transfers
///   badge, View toggle, contextual actions).
/// - Row 2 (browsing tabs & active search): Borderless full-width search
///   capsule with inline trailing scope toggle pill (`Toàn kho` ↔ `Thư mục này`).
class DriveTopBar extends StatefulWidget {
  final bool showMenuButton;
  final VoidCallback? onMenuPressed;
  final bool showCompactMenuButton;
  final VoidCallback? onCompactMenuPressed;
  final VoidCallback? onTransfersPressed;
  final VoidCallback? onRescanPressed;

  const DriveTopBar({
    super.key,
    this.showMenuButton = false,
    this.onMenuPressed,
    this.showCompactMenuButton = false,
    this.onCompactMenuPressed,
    this.onTransfersPressed,
    this.onRescanPressed,
  });

  @override
  State<DriveTopBar> createState() => _DriveTopBarState();
}

class _DriveTopBarState extends State<DriveTopBar> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  DriveSection? _lastSection;

  @override
  void initState() {
    super.initState();
    String initialQuery = '';
    try {
      initialQuery = context.read<DriveUiProvider>().searchQuery;
    } catch (_) {}
    _controller = TextEditingController(text: initialQuery);
    _focusNode = FocusNode();
  }

  @override
  void dispose() {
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
    if (ui.section == DriveSection.vault &&
        vp != null &&
        !inTrash &&
        !ui.isSearching) {
      return const BrowseScopeDropdown(compactOverride: false);
    }
    final (IconData icon, String label) = switch (ui.section) {
      DriveSection.vault when inTrash => (
          Icons.delete_outline_rounded,
          s['nav_trash'] ?? 'Trash',
        ),
      DriveSection.vault => (
          Icons.folder_rounded,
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

    if (_lastSection != null && _lastSection != ui.section && _focusNode.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _focusNode.hasFocus) _focusNode.unfocus();
      });
    }
    _lastSection = ui.section;

    if (_controller.text != ui.searchQuery) {
      final targetQuery = ui.searchQuery;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _controller.text == targetQuery) return;
        _controller.value = TextEditingValue(
          text: targetQuery,
          selection: TextSelection.collapsed(offset: targetQuery.length),
        );
      });
    }

    final showSearchRow = ui.isSearching ||
        ui.section == DriveSection.vault ||
        ui.section == DriveSection.sharedVaults ||
        ui.section == DriveSection.tags;

    final showRescanBtn = ui.section == DriveSection.vault &&
        !inTrash &&
        !ui.isSearching &&
        widget.onRescanPressed != null;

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

    final showTransfersBtn = queue != null &&
        widget.onTransfersPressed != null &&
        ui.section != DriveSection.transfers;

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
                  6,
                  8,
                  showSearchRow ? 4 : 6,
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
                        if (showRescanBtn)
                          IconButton(
                            key: const ValueKey<String>('header-rescan-btn'),
                            style: compactIconStyle,
                            tooltip: s['rescan_vault'] ?? 'Rescan Vault',
                            icon: const Icon(Icons.sync_rounded, size: 20),
                            onPressed: widget.onRescanPressed,
                          ),
                        if (showTransfersBtn)
                          StreamBuilder<void>(
                            stream: queue.changes.stream,
                            builder: (context, _) {
                              final activeCount = queue.tasks
                                  .where((t) =>
                                      t.status == TransferStatus.queued ||
                                      t.status == TransferStatus.running)
                                  .length;
                              final failedCount = queue.tasks
                                  .where(
                                      (t) => t.status == TransferStatus.failed)
                                  .length;
                              final isActive = activeCount > 0;
                              final badgeCount =
                                  isActive ? activeCount : failedCount;
                              final hasBadge = badgeCount > 0;
                              final badgeBg = isActive ? cs.primary : cs.error;
                              final badgeFg =
                                  isActive ? cs.onPrimary : cs.onError;
                              final baseLabel =
                                  s['transfers_title'] ?? 'Transfers';
                              final tooltipText = hasBadge
                                  ? '$baseLabel ($badgeCount)'
                                  : baseLabel;
                              return Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  IconButton(
                                    key: const ValueKey<String>(
                                        'header-transfers-btn'),
                                    style: compactIconStyle,
                                    tooltip: tooltipText,
                                    onPressed: widget.onTransfersPressed,
                                    icon: Icon(
                                      Icons.swap_vert_rounded,
                                      size: 21,
                                      color: isActive
                                          ? cs.primary
                                          : (failedCount > 0
                                              ? cs.error
                                              : null),
                                    ),
                                  ),
                                  if (hasBadge)
                                    Positioned(
                                      right: 1,
                                      top: 1,
                                      child: ExcludeSemantics(
                                        child: IgnorePointer(
                                          child: Container(
                                            key: const ValueKey<String>(
                                                'header-transfers-badge'),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                              vertical: 1,
                                            ),
                                            constraints: const BoxConstraints(
                                              minWidth: 16,
                                              minHeight: 16,
                                            ),
                                            decoration: BoxDecoration(
                                              color: badgeBg,
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              border: Border.all(
                                                color: cs.surface,
                                                width: 1.5,
                                              ),
                                            ),
                                            alignment: Alignment.center,
                                            child: Text(
                                              badgeCount > 99
                                                  ? '99+'
                                                  : '$badgeCount',
                                              textScaler: TextScaler.noScaling,
                                              style: TextStyle(
                                                color: badgeFg,
                                                fontSize: 9.5,
                                                fontWeight: FontWeight.w700,
                                                height: 1.0,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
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
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (showSearchRow)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: LayoutBuilder(
                  builder: (context, bx) {
                    final maxScopeWidth =
                        (bx.maxWidth * 0.42).clamp(80.0, 164.0);
                    final showScopePill = vp != null &&
                        ui.section == DriveSection.vault &&
                        vp.scope == BrowseScope.folders;
                    return AppSearchCapsule(
                      controller: _controller,
                      focusNode: _focusNode,
                      hintText: s['search_hint']!,
                      clearTooltip:
                          s['search_clear_tooltip'] ?? s['deselect_tooltip'],
                      onChanged: ui.setSearchQuery,
                      onCleared: ui.clearSearch,
                      trailing: showScopePill
                          ? _SearchScopePill(
                              scope: ui.searchScope,
                              inTrash: inTrash,
                              maxWidth: maxScopeWidth,
                              labels: s,
                              onTap: ui.toggleSearchScope,
                            )
                          : null,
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
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final double maxLabelWidth =
        screenWidth >= 600 ? 220.0 : (screenWidth < 360 ? 124.0 : 168.0);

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
            ],
          ),
        ),
      ),
    );
  }
}

final class _SearchScopePill extends StatelessWidget {
  const _SearchScopePill({
    required this.scope,
    required this.inTrash,
    required this.maxWidth,
    required this.labels,
    required this.onTap,
  });

  final VaultSearchScope scope;
  final bool inTrash;
  final double maxWidth;
  final Map<String, String> labels;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final isScoped = scope == VaultSearchScope.currentFolder;

    final String label = isScoped
        ? (inTrash
            ? (labels['search_scope_trash'] ?? 'Trash')
            : (labels['search_scope_folder'] ?? 'This folder'))
        : (labels['search_scope_all'] ?? 'All vault');

    final String tooltip = isScoped
        ? (inTrash
            ? (labels['search_scope_trash_tooltip'] ?? label)
            : (labels['search_scope_folder_tooltip'] ?? label))
        : (labels['search_scope_all_tooltip'] ?? label);

    return Semantics(
      button: true,
      selected: isScoped,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth,
            minHeight: 36,
          ),
          child: Material(
            color: isScoped
                ? AppUiTokens.softPrimaryFill(cs, brightness)
                : cs.surfaceContainerHighest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: isScoped
                  ? BorderSide(
                      color: AppUiTokens.softPrimaryBorder(cs, brightness),
                      width: 1,
                    )
                  : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey<String>('vault_search_scope_pill'),
              onTap: onTap,
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isScoped
                            ? Icons.filter_center_focus
                            : Icons.public_rounded,
                        size: 14,
                        color: isScoped ? cs.primary : cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            fontSize: 11.5,
                            color: isScoped ? cs.primary : cs.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
