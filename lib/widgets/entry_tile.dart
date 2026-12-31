import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../providers/app_settings_provider.dart';
import 'app_ui_components.dart';
import 'drive_file_icon.dart';
import 'vault_menu_items.dart';

/// Compact Soft Primary badge indicating a `TVENC1` encrypted entry.
class TvencLockBadge extends StatelessWidget {
  const TvencLockBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppUiTokens.softPrimaryFill(cs, brightness),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: AppUiTokens.softPrimaryBorder(cs, brightness),
          width: 0.8,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_rounded, size: 11, color: cs.primary),
            const SizedBox(width: 3),
            Text(
              'TVENC1',
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
                color: cs.primary,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

class EntryTile extends StatelessWidget {
  final VaultEntry entry;
  final List<String>? displayTags;
  final VoidCallback onTap;
  final void Function(String action) onAction;

  const EntryTile({
    super.key,
    required this.entry,
    this.displayTags,
    required this.onTap,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final displayName = entry.displayName;
    return ListTile(
      leading: DriveFileIcon(
        name: displayName,
        isDownloaded: entry.localPath != null,
        size: 28,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (entry.isEncrypted) ...[
            const SizedBox(width: 6),
            const TvencLockBadge(),
          ],
        ],
      ),
      subtitle: Row(children: [
        Text(formatSize(entry.size)),
        const SizedBox(width: 8),
        ...(displayTags ?? entry.tags).take(3).map((t) => Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Chip(label: Text(t), visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
            )),
      ]),
      trailing: VaultMenuButton<String>(
        title: entry.displayName,
        onSelected: onAction,
        itemBuilder: (context) {
          final s = context.read<AppSettingsProvider>().labels;
          return [
            AppSheetOption<String>(
              value: 'preview',
              icon: Icons.visibility_outlined,
              label: s['action_preview']!,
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
              value: 'save',
              icon: Icons.download_outlined,
              label: s['action_download']!,
            ),
            AppSheetOption<String>(
              value: 'delete',
              icon: Icons.delete_outline,
              label: s['action_trash']!,
            ),
          ];
        },
      ),
      onTap: onTap,
    );
  }
}
