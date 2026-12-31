import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import 'app_ui_components.dart';
import 'vault_menu_items.dart';

/// Google Drive–style contextual top selection bar for compact/mobile viewports.
class MobileSelectionBar extends StatelessWidget {
  final int count;
  final bool allSelected;
  final bool inTrash;
  final VoidCallback onClear;
  final VoidCallback onToggleSelectAll;
  final VoidCallback? onMove;
  final VoidCallback? onTrash;
  final VoidCallback? onRestore;
  final VoidCallback? onDeleteForever;
  final VoidCallback? onDownload;
  final VoidCallback? onPinOffline;

  const MobileSelectionBar({
    super.key,
    required this.count,
    required this.allSelected,
    required this.inTrash,
    required this.onClear,
    required this.onToggleSelectAll,
    this.onMove,
    this.onTrash,
    this.onRestore,
    this.onDeleteForever,
    this.onDownload,
    this.onPinOffline,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final iconStyle = IconButton.styleFrom(
      minimumSize: const Size(36, 36),
      fixedSize: const Size(36, 36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    return Material(
      color: cs.surface,
      elevation: 0,
      child: SafeArea(
        bottom: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppUiTokens.shellToolbarHeight,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('mobile-selection-close'),
                  style: iconStyle,
                  icon: Icon(Icons.close_rounded, color: cs.primary),
                  tooltip: s['deselect_tooltip'] ?? 'Clear selection',
                  onPressed: onClear,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    settings.t('selection_count_items', {'count': '$count'}),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                ),
                if (inTrash) ...[
                  if (onRestore != null)
                    IconButton(
                      key: const ValueKey('mobile-selection-restore'),
                      style: iconStyle,
                      icon: Icon(
                        Icons.restore_from_trash_outlined,
                        color: cs.primary,
                      ),
                      tooltip: s['action_restore'],
                      onPressed: onRestore,
                    ),
                  if (onDeleteForever != null)
                    IconButton(
                      key: const ValueKey('mobile-selection-delete-forever'),
                      style: iconStyle,
                      icon: Icon(
                        Icons.delete_forever_outlined,
                        color: cs.error,
                      ),
                      tooltip: s['action_delete_forever'],
                      onPressed: onDeleteForever,
                    ),
                ] else ...[
                  if (onMove != null)
                    IconButton(
                      key: const ValueKey('mobile-selection-move'),
                      style: iconStyle,
                      icon: Icon(
                        Icons.drive_file_move_outlined,
                        color: cs.primary,
                      ),
                      tooltip: s['action_move'],
                      onPressed: onMove,
                    ),
                  if (onTrash != null)
                    IconButton(
                      key: const ValueKey('mobile-selection-trash'),
                      style: iconStyle,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        color: cs.primary,
                      ),
                      tooltip: s['action_trash'],
                      onPressed: onTrash,
                    ),
                ],
                IconButton(
                  key: const ValueKey('mobile-selection-select-all'),
                  style: iconStyle,
                  icon: Icon(
                    allSelected
                        ? Icons.deselect_rounded
                        : Icons.select_all_rounded,
                    color: cs.primary,
                  ),
                  tooltip: allSelected
                      ? (s['action_deselect_all'] ?? 'Deselect all')
                      : (s['action_select_all'] ?? 'Select all'),
                  onPressed: onToggleSelectAll,
                ),
                if (!inTrash && (onDownload != null || onPinOffline != null))
                  VaultMenuButton<String>(
                    title: settings.t('selection_count_items', {'count': '$count'}),
                    key: const ValueKey('mobile-selection-more'),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    icon: Icon(Icons.more_vert_rounded, color: cs.primary),
                    onSelected: (action) {
                      if (action == 'download') {
                        onDownload?.call();
                      } else if (action == 'pin_offline') {
                        onPinOffline?.call();
                      }
                    },
                    itemBuilder: (_) => [
                      if (onDownload != null)
                        AppSheetOption<String>(
                          value: 'download',
                          icon: Icons.download_outlined,
                          label: s['action_download'] ?? 'Download',
                        ),
                      if (onPinOffline != null)
                        AppSheetOption<String>(
                          value: 'pin_offline',
                          icon: Icons.offline_pin_outlined,
                          label: s['action_pin_offline'] ?? 'Download offline',
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
