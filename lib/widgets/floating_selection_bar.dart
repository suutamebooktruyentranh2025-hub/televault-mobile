import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import 'app_ui_components.dart';

/// Floating capsule action bar shown when items are selected.
class FloatingSelectionBar extends StatelessWidget {
  final int count;
  final bool inTrash;
  final VoidCallback onClear;
  final VoidCallback? onDownload;
  final VoidCallback? onMove;
  final VoidCallback? onTrash;
  final VoidCallback? onRestore;
  final VoidCallback? onDeleteForever;
  final VoidCallback? onAddTags;

  const FloatingSelectionBar({
    super.key,
    required this.count,
    required this.inTrash,
    required this.onClear,
    this.onDownload,
    this.onMove,
    this.onTrash,
    this.onRestore,
    this.onDeleteForever,
    this.onAddTags,
  });

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;

    return Center(
      heightFactor: 1.0,
      child: Material(
        elevation: 6,
        shadowColor: Colors.black.withValues(alpha: 0.28),
        color: cs.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(28),
          side: BorderSide(
            color: cs.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 20),
                tooltip: s['deselect_tooltip'] ?? 'Deselect',
                onPressed: onClear,
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 2),
              AppStatusBadge(
                label: s['selection_count']?.replaceAll('{count}', '$count') ??
                    '$count selected',
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 20,
                child: VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              const SizedBox(width: 4),
              if (inTrash) ...[
                if (onRestore != null)
                  IconButton(
                    icon: const Icon(Icons.restore_from_trash_rounded, size: 20),
                    tooltip: s['action_restore'],
                    onPressed: onRestore,
                    visualDensity: VisualDensity.compact,
                  ),
                if (onDeleteForever != null)
                  IconButton(
                    icon: const Icon(Icons.delete_forever_rounded, size: 20),
                    tooltip: s['action_delete_forever'],
                    onPressed: onDeleteForever,
                    color: cs.error,
                    visualDensity: VisualDensity.compact,
                  ),
              ] else ...[
                if (onDownload != null)
                  IconButton(
                    icon: const Icon(Icons.download_rounded, size: 20),
                    tooltip: s['action_download'],
                    onPressed: onDownload,
                    visualDensity: VisualDensity.compact,
                  ),
                if (onAddTags != null)
                  IconButton(
                    icon: const Icon(Icons.label_outline_rounded, size: 20),
                    tooltip: s['action_tags'],
                    onPressed: onAddTags,
                    visualDensity: VisualDensity.compact,
                  ),
                if (onMove != null)
                  IconButton(
                    icon: const Icon(Icons.drive_file_move_rounded, size: 20),
                    tooltip: s['action_move'],
                    onPressed: onMove,
                    visualDensity: VisualDensity.compact,
                  ),
                if (onTrash != null)
                  IconButton(
                    icon: const Icon(Icons.delete_rounded, size: 20),
                    tooltip: s['action_trash'],
                    onPressed: onTrash,
                    color: cs.error,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
