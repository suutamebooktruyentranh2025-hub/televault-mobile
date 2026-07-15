import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../utils/trash.dart';
import 'app_breakpoints.dart';
import 'app_ui_components.dart';
import 'drive_file_icon.dart';
import 'entry_tile.dart';
import 'vault_menu_items.dart';

String formatMtime(DateTime dt) => DateFormat.yMMMd().format(dt.toLocal());

List<PopupMenuEntry<String>> fileMenuItems({
  required bool inTrash,
  required Map<String, String> labels,
}) {
  if (inTrash) {
    return [
      vaultPopupMenuItem(
        value: 'restore',
        icon: Icons.restore_from_trash_outlined,
        label: labels['action_restore']!,
      ),
      vaultPopupMenuItem(
        value: 'delete',
        icon: Icons.delete_forever_outlined,
        label: labels['action_delete_forever']!,
      ),
    ];
  }
  return [
    vaultPopupMenuItem(
      value: 'preview',
      icon: Icons.visibility_outlined,
      label: labels['action_preview']!,
    ),
    vaultPopupMenuItem(
      value: 'rename',
      icon: Icons.drive_file_rename_outline,
      label: labels['action_rename']!,
    ),
    vaultPopupMenuItem(
      value: 'move',
      icon: Icons.drive_file_move_outline,
      label: labels['action_move']!,
    ),
    vaultPopupMenuItem(
      value: 'save',
      icon: Icons.download_outlined,
      label: labels['action_download']!,
    ),
    vaultPopupMenuItem(
      value: 'delete',
      icon: Icons.delete_outline,
      label: labels['action_trash']!,
    ),
  ];
}

class VaultFolderListRow extends StatelessWidget {
  final String name;
  final String? subtitle;
  final DateTime mtime;
  final int size;
  final VoidCallback onOpen;
  final Widget? trailing;
  final void Function(TapUpDetails details)? onSecondaryTapUp;

  const VaultFolderListRow({
    super.key,
    required this.name,
    this.subtitle,
    required this.mtime,
    required this.size,
    required this.onOpen,
    this.trailing,
    this.onSecondaryTapUp,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final compact = AppBreakpoints.isCompact(context);
    final hPad = AppBreakpoints.horizontalInset(context);
    final mtimeText = _formatFolderMtime(mtime);
    final sizeText = size > 0 ? formatSize(size) : '—';

    return GestureDetector(
      onSecondaryTapUp: onSecondaryTapUp,
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: cs.outlineVariant.withValues(alpha: AppUiTokens.hairlineAlpha),
              width: 0.5,
            ),
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onOpen,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: hPad,
                vertical: compact ? 10 : 8,
              ),
              child: compact
                  ? _buildCompactRow(theme, cs, mtimeText, sizeText)
                  : _buildWideRow(theme, cs, mtimeText, sizeText),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIconBadge(ColorScheme cs) {
    return SizedBox.square(
      dimension: 38,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cs.primary.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: DriveFileIcon(
            name: name,
            isFolder: true,
            folderColor: cs.primary,
            size: 22,
          ),
        ),
      ),
    );
  }

  Widget _buildCompactRow(
    ThemeData theme,
    ColorScheme cs,
    String mtimeText,
    String sizeText,
  ) {
    final parts = <String>[
      if (subtitle != null && subtitle!.isNotEmpty) subtitle!,
      if (mtimeText != '—') mtimeText,
      if (sizeText != '—') sizeText,
    ];
    final meta = parts.isEmpty ? '—' : parts.join(' · ');

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _buildIconBadge(cs),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }

  Widget _buildWideRow(
    ThemeData theme,
    ColorScheme cs,
    String mtimeText,
    String sizeText,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _buildIconBadge(cs),
        const SizedBox(width: 12),
        Expanded(
          flex: 8,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty)
                Text(
                  subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 4,
          child: Text(
            mtimeText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
            textAlign: TextAlign.start,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 3,
          child: Text(
            sizeText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

String _formatFolderMtime(DateTime dt) {
  if (dt.millisecondsSinceEpoch == 0) return '—';
  return formatMtime(dt);
}

class VaultFileListRow extends StatelessWidget {
  final VaultEntry entry;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback? onLongPress;
  final void Function(TapUpDetails details) onSecondaryTapUp;
  final void Function(String action) onAction;
  final List<PopupMenuEntry<String>> Function(BuildContext context)? menuBuilder;

  const VaultFileListRow({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onDoubleTap,
    this.onLongPress,
    required this.onSecondaryTapUp,
    required this.onAction,
    this.menuBuilder,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final compact = AppBreakpoints.isCompact(context);
    final hPad = AppBreakpoints.horizontalInset(context);
    final bg = selected ? cs.primaryContainer.withValues(alpha: 0.65) : null;
    final mtimeText = formatMtime(entry.mtime);
    final sizeText = formatSize(entry.size);

    return GestureDetector(
      onSecondaryTapUp: onSecondaryTapUp,
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          border: Border(
            bottom: BorderSide(
              color: cs.outlineVariant.withValues(alpha: AppUiTokens.hairlineAlpha),
              width: 0.5,
            ),
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            onDoubleTap: onDoubleTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: hPad,
                vertical: compact ? 10 : 8,
              ),
              child: compact
                  ? _buildCompactRow(context, theme, cs, mtimeText, sizeText)
                  : _buildWideRow(context, theme, cs, mtimeText, sizeText),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIconBadge(ColorScheme cs) {
    return SizedBox.square(
      dimension: 38,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected
              ? cs.primary.withValues(alpha: 0.14)
              : cs.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: DriveFileIcon(
            name: entry.name,
            isDownloaded: entry.localPath != null,
            size: 22,
          ),
        ),
      ),
    );
  }

  Widget _menuButton() {
    return PopupMenuButton<String>(
      onSelected: onAction,
      itemBuilder: (ctx) =>
          menuBuilder?.call(ctx) ??
          fileMenuItems(
            inTrash: isInTrash(entry.path),
            labels: ctx.read<AppSettingsProvider>().labels,
          ),
    );
  }

  Widget _buildCompactRow(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    String mtimeText,
    String sizeText,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _buildIconBadge(cs),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                entry.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? cs.onPrimaryContainer : null,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '$sizeText · $mtimeText',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  color: selected ? cs.onPrimaryContainer : cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        _menuButton(),
      ],
    );
  }

  Widget _buildWideRow(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    String mtimeText,
    String sizeText,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _buildIconBadge(cs),
        const SizedBox(width: 12),
        Expanded(
          flex: 8,
          child: Text(
            entry.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? cs.onPrimaryContainer : null,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 4,
          child: Text(
            mtimeText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
            textAlign: TextAlign.start,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 3,
          child: Text(
            sizeText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        _menuButton(),
      ],
    );
  }
}

class VaultFolderGridTile extends StatelessWidget {
  final String name;
  final String? subtitle;
  final VoidCallback onOpen;
  final Widget? menu;
  final void Function(TapUpDetails details)? onSecondaryTapUp;

  const VaultFolderGridTile({
    super.key,
    required this.name,
    this.subtitle,
    required this.onOpen,
    this.menu,
    this.onSecondaryTapUp,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return GestureDetector(
      onSecondaryTapUp: onSecondaryTapUp,
      child: Material(
        color: isDark ? cs.surfaceContainer : cs.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          side: BorderSide(
            color: cs.outlineVariant.withValues(alpha: isDark ? 0.55 : 0.45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox.square(
                      dimension: 44,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Center(
                          child: DriveFileIcon(
                            name: name,
                            isFolder: true,
                            folderColor: cs.primary,
                            size: 26,
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (menu != null)
                Positioned(top: 2, right: 2, child: menu!),
            ],
          ),
        ),
      ),
    );
  }
}

class VaultFileGridTile extends StatelessWidget {
  final VaultEntry entry;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback? onLongPress;
  final void Function(TapUpDetails details) onSecondaryTapUp;
  final void Function(String action) onAction;
  final List<PopupMenuEntry<String>> Function(BuildContext context)? menuBuilder;

  const VaultFileGridTile({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onDoubleTap,
    this.onLongPress,
    required this.onSecondaryTapUp,
    required this.onAction,
    this.menuBuilder,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final bg = selected
        ? cs.primaryContainer.withValues(alpha: 0.45)
        : (isDark ? cs.surfaceContainer : cs.surfaceContainerLow);

    return GestureDetector(
      onSecondaryTapUp: onSecondaryTapUp,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          side: BorderSide(
            color: selected
                ? cs.primary
                : cs.outlineVariant.withValues(alpha: isDark ? 0.55 : 0.45),
            width: selected ? 1.6 : 1.0,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onDoubleTap: onDoubleTap,
          onLongPress: onLongPress,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox.square(
                      dimension: 44,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: selected
                              ? cs.primary.withValues(alpha: 0.14)
                              : cs.surfaceContainerHighest.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Center(
                          child: DriveFileIcon(
                            name: entry.name,
                            isDownloaded: entry.localPath != null,
                            size: 26,
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      entry.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: selected ? cs.onPrimaryContainer : cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatSize(entry.size),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                top: 2,
                right: 2,
                child: PopupMenuButton<String>(
                  onSelected: onAction,
                  itemBuilder: (ctx) =>
                      menuBuilder?.call(ctx) ??
                      fileMenuItems(
                        inTrash: isInTrash(entry.path),
                        labels: ctx.read<AppSettingsProvider>().labels,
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

class VaultListHeader extends StatelessWidget {
  final VaultSortField sortField;
  final SortDirection sortDirection;
  final void Function(VaultSortField field) onSort;
  final Map<String, String> labels;

  const VaultListHeader({
    super.key,
    required this.sortField,
    required this.sortDirection,
    required this.onSort,
    required this.labels,
  });

  Widget _headerCell(
    BuildContext context, {
    required String label,
    required VaultSortField field,
    required TextAlign align,
    required int flex,
  }) {
    final theme = Theme.of(context);
    final active = sortField == field;
    final arrow = sortDirection == SortDirection.ascending
        ? Icons.arrow_upward
        : Icons.arrow_downward;
    final style = theme.textTheme.bodySmall?.copyWith(
      color: active ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
    );
    return Expanded(
      flex: flex,
      child: InkWell(
        onTap: () => onSort(field),
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisAlignment: align == TextAlign.end
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  style: style,
                  textAlign: align,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (active) ...[
                const SizedBox(width: 2),
                Icon(arrow, size: 14, color: theme.colorScheme.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hPad = AppBreakpoints.horizontalInset(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 4),
      child: Row(
        children: [
          // Align with 38px badge + 12px gap
          const SizedBox(width: 50),
          _headerCell(
            context,
            label: labels['col_name']!,
            field: VaultSortField.name,
            align: TextAlign.start,
            flex: 8,
          ),
          const SizedBox(width: 8),
          _headerCell(
            context,
            label: labels['col_mtime']!,
            field: VaultSortField.mtime,
            align: TextAlign.start,
            flex: 4,
          ),
          const SizedBox(width: 8),
          _headerCell(
            context,
            label: labels['col_size']!,
            field: VaultSortField.size,
            align: TextAlign.end,
            flex: 3,
          ),
          const SizedBox(width: 40),
        ],
      ),
    );
  }
}

/// Mobile-friendly count + sort pill toolbar shown below 600dp width.
class VaultCompactSortBar extends StatelessWidget {
  final int totalCount;
  final VaultSortField sortField;
  final SortDirection sortDirection;
  final void Function(VaultSortField field) onSort;
  final Map<String, String> labels;

  const VaultCompactSortBar({
    super.key,
    required this.totalCount,
    required this.sortField,
    required this.sortDirection,
    required this.onSort,
    required this.labels,
  });

  String _labelFor(VaultSortField field) => switch (field) {
        VaultSortField.name => labels['col_name'] ?? 'Name',
        VaultSortField.mtime => labels['col_mtime'] ?? 'Modified',
        VaultSortField.size => labels['col_size'] ?? 'Size',
      };

  Future<void> _openSortSheet(BuildContext context) async {
    final dirHint = sortDirection == SortDirection.ascending
        ? (labels['sort_direction_asc'] ?? 'Ascending')
        : (labels['sort_direction_desc'] ?? 'Descending');
    final picked = await showAppOptionsSheet<VaultSortField>(
      context,
      title: labels['sort_sheet_title'] ?? 'Sort by',
      options: [
        for (final f in VaultSortField.values)
          AppSheetOption<VaultSortField>(
            value: f,
            icon: switch (f) {
              VaultSortField.name => Icons.sort_by_alpha_rounded,
              VaultSortField.mtime => Icons.schedule_rounded,
              VaultSortField.size => Icons.data_usage_rounded,
            },
            label: _labelFor(f),
            subtitle: sortField == f ? dirHint : null,
            selected: sortField == f,
          ),
      ],
    );
    if (picked != null && context.mounted) onSort(picked);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hPad = AppBreakpoints.horizontalInset(context);
    final countText = (labels['items_count'] ?? '{count}')
        .replaceAll('{count}', '$totalCount');

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              countText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          AppCapsulePill(
            icon: Icons.sort_rounded,
            label: _labelFor(sortField),
            trailingIcon: sortDirection == SortDirection.ascending
                ? Icons.arrow_upward_rounded
                : Icons.arrow_downward_rounded,
            active: true,
            onTap: () => _openSortSheet(context),
          ),
        ],
      ),
    );
  }
}

bool vaultMultiSelectModifierPressed() {
  final keys = HardwareKeyboard.instance.logicalKeysPressed;
  return keys.contains(LogicalKeyboardKey.controlLeft) ||
      keys.contains(LogicalKeyboardKey.controlRight) ||
      keys.contains(LogicalKeyboardKey.metaLeft) ||
      keys.contains(LogicalKeyboardKey.metaRight);
}

bool vaultRangeSelectModifierPressed() {
  final keys = HardwareKeyboard.instance.logicalKeysPressed;
  return keys.contains(LogicalKeyboardKey.shiftLeft) ||
      keys.contains(LogicalKeyboardKey.shiftRight);
}
