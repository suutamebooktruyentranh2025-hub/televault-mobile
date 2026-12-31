import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../providers/session_provider.dart';
import '../services/cover_cache_service.dart';
import '../services/offline_download_service.dart';
import '../utils/cover_picker.dart';
import '../utils/trash.dart';
import 'app_breakpoints.dart';
import 'app_ui_components.dart';
import 'drive_file_icon.dart';
import 'entry_tile.dart';
import 'vault_cover_thumbnail.dart';
import 'vault_encrypted_video_thumbnail.dart';
import 'vault_menu_items.dart';

String formatMtime(DateTime dt) => DateFormat.yMMMd().format(dt.toLocal());

bool _isEntryPinnedOffline(BuildContext ctx, int messageId) {
  try {
    final offline = ctx.read<OfflineDownloadService>();
    final chatId = ctx.read<SessionProvider>().activeVaultChatId;
    if (chatId == null) return false;
    return offline.isPinned(chatId, messageId);
  } catch (_) {
    return false;
  }
}

List<PopupMenuEntry<String>> fileMenuItems({
  required bool inTrash,
  required Map<String, String> labels,
  bool isPinnedOffline = false,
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
    if (isPinnedOffline && labels.containsKey('action_unpin_offline'))
      vaultPopupMenuItem(
        value: 'unpin_offline',
        icon: Icons.delete_outline_rounded,
        label: labels['action_unpin_offline']!,
      )
    else if (labels.containsKey('action_pin_offline'))
      vaultPopupMenuItem(
        value: 'pin_offline',
        icon: Icons.offline_pin_outlined,
        label: labels['action_pin_offline']!,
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

String? folderItemCount(FolderStats? stats, Map<String, String> labels) {
  if (stats == null) return null;
  final folders = stats.folderCount;
  final files = stats.totalFiles;
  if (folders == 0 && files == 0) return labels['folder_no_items'];
  return [
    if (folders > 0)
      labels[folders == 1 ? 'folder_one_child' : 'folder_children']!
          .replaceAll('{n}', '$folders'),
    if (files > 0)
      labels[files == 1 ? 'folder_one_file' : 'folder_files']!
          .replaceAll('{n}', '$files'),
  ].join(' · ');
}

class _FolderCounts extends StatelessWidget {
  final String text;
  const _FolderCounts(this.text);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(text, style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      )),
    );
  }
}

class VaultFolderListRow extends StatelessWidget {
  final Widget? searchTitle;
  final String name;
  final String? subtitle;
  final String? counts;
  final DateTime mtime;
  final int size;
  final VoidCallback onOpen;
  final Widget? trailing;
  final void Function(TapUpDetails details)? onSecondaryTapUp;

  const VaultFolderListRow({
    super.key,
    this.searchTitle,
    required this.name,
    this.subtitle,
    this.counts,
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
                vertical: searchTitle != null ? 15 : (compact ? 10 : 8),
              ),
              child: compact || searchTitle != null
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
      if (searchTitle == null && sizeText != '—') sizeText,
      if (subtitle != null && subtitle!.isNotEmpty) subtitle!,
      if (searchTitle == null && mtimeText != '—') mtimeText,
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
              searchTitle ?? Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              if (counts != null) _FolderCounts(counts!),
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
              if (counts != null) _FolderCounts(counts!),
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
  final Widget? searchTitle;
  final String? searchPath;
  final VaultEntry entry;
  final bool selected;
  final bool selectionMode;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onLongPress;
  final void Function(TapUpDetails details) onSecondaryTapUp;
  final void Function(String action) onAction;
  final List<PopupMenuEntry<String>> Function(BuildContext context)? menuBuilder;
  final int? chatId;

  const VaultFileListRow({
    super.key,
    this.searchTitle,
    this.searchPath,
    required this.entry,
    required this.selected,
    this.selectionMode = false,
    required this.onTap,
    this.onDoubleTap,
    this.onLongPress,
    required this.onSecondaryTapUp,
    required this.onAction,
    this.menuBuilder,
    this.chatId,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final compact = AppBreakpoints.isCompact(context);
    final hPad = AppBreakpoints.horizontalInset(context);
    final mtimeText = formatMtime(entry.mtime);
    final sizeText = formatSize(entry.size);
    final compactPill = compact && selected;
    final bg = compactPill
        ? cs.primaryContainer.withValues(alpha: 0.55)
        : (selected ? cs.primaryContainer.withValues(alpha: 0.65) : null);

    return GestureDetector(
      onSecondaryTapUp: onSecondaryTapUp,
      child: Container(
        margin: compactPill
            ? const EdgeInsets.symmetric(horizontal: 10, vertical: 2)
            : null,
        decoration: compactPill
            ? BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(14),
              )
            : BoxDecoration(
                color: bg,
                border: Border(
                  bottom: BorderSide(
                    color: cs.outlineVariant.withValues(
                      alpha: AppUiTokens.hairlineAlpha,
                    ),
                    width: 0.5,
                  ),
                ),
              ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: compactPill ? BorderRadius.circular(14) : null,
            onTap: onTap,
            onDoubleTap: onDoubleTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compactPill ? (hPad - 10).clamp(6.0, 24.0) : hPad,
                vertical: searchTitle != null ? 15 : (compact ? 10 : 8),
              ),
              child: compact || searchTitle != null
                  ? _buildCompactRow(context, theme, cs, mtimeText, sizeText)
                  : _buildWideRow(context, theme, cs, mtimeText, sizeText),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIconBadge(ColorScheme cs) {
    final fallback = Center(
      child: DriveFileIcon(
        name: entry.displayName,
        isDownloaded: entry.localPath != null,
        size: 22,
      ),
    );
    final showEncryptedVideoThumb = entry.isEncrypted &&
        entry.localPath != null &&
        entry.localPath!.isNotEmpty &&
        chatId != null &&
        chatId != 0;
    return SizedBox.square(
      dimension: 38,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected
              ? cs.primary.withValues(alpha: 0.14)
              : cs.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(10),
        ),
        child: showEncryptedVideoThumb
            ? ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: VaultEncryptedVideoThumbnail(
                  chatId: chatId!,
                  messageId: entry.messageId,
                  localPath: entry.localPath!,
                  placeholder: fallback,
                ),
              )
            : fallback,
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
            isPinnedOffline: _isEntryPinnedOffline(ctx, entry.messageId),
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
              Row(
                children: [
                  Flexible(
                    child: searchTitle ?? Text(
                      entry.displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        color: selected ? cs.onPrimaryContainer : null,
                      ),
                    ),
                  ),
                  if (entry.isEncrypted) ...[
                    const SizedBox(width: 6),
                    const TvencLockBadge(),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Text(
                searchPath ?? '$sizeText · $mtimeText',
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
        if (selectionMode && AppBreakpoints.isCompact(context))
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 22,
              color: selected ? cs.primary : cs.onSurfaceVariant,
            ),
          )
        else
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
          child: Row(
            children: [
              Flexible(
                child: Text(
                  entry.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? cs.onPrimaryContainer : null,
                  ),
                ),
              ),
              if (entry.isEncrypted) ...[
                const SizedBox(width: 6),
                const TvencLockBadge(),
              ],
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
        if (selectionMode && AppBreakpoints.isCompact(context))
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 22,
              color: selected ? cs.primary : cs.onSurfaceVariant,
            ),
          )
        else
          _menuButton(),
      ],
    );
  }
}

class VaultFolderGridTile extends StatelessWidget {
  final Widget? searchTitle;
  final String name;
  final String? subtitle;
  final String? counts;
  final VoidCallback onOpen;
  final Widget? menu;
  final void Function(TapUpDetails details)? onSecondaryTapUp;
  final int? chatId;
  final int? coverMessageId;
  final String? coverLocalPath;
  final List<String> formats;
  final CoverCacheService? coverService;

  const VaultFolderGridTile({
    super.key,
    this.searchTitle,
    required this.name,
    this.subtitle,
    this.counts,
    required this.onOpen,
    this.menu,
    this.onSecondaryTapUp,
    this.chatId,
    this.coverMessageId,
    this.coverLocalPath,
    this.formats = const [],
    this.coverService,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final useBookshelf = coverMessageId != null || formats.isNotEmpty;

    if (useBookshelf) {
      final placeholder = ColoredBox(
        color: cs.primary.withValues(alpha: 0.08),
        child: Center(
          child: DriveFileIcon(
            name: name,
            isFolder: true,
            folderColor: cs.primary,
            size: 36,
          ),
        ),
      );
      final coverWidget = (coverMessageId != null && (chatId != null || coverLocalPath != null))
          ? VaultCoverThumbnail(
              chatId: chatId ?? 0,
              messageId: coverMessageId!,
              initialLocalPath: coverLocalPath,
              coverService: coverService,
              placeholder: placeholder,
            )
          : placeholder;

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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      coverWidget,
                      if (formats.isNotEmpty)
                        Positioned(
                          left: 6,
                          top: 6,
                          right: menu != null ? 42 : 6,
                          child: Align(
                            alignment: Alignment.topLeft,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.68),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                formats.map((f) => f.toUpperCase()).join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (menu != null)
                        Positioned(
                          top: 4,
                          right: 4,
                          child: SizedBox.square(
                            dimension: 28,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.48),
                                shape: BoxShape.circle,
                              ),
                              child: Center(child: menu!),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      searchTitle ?? Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                        ),
                      ),
                      if (counts != null) _FolderCounts(counts!),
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
              ],
            ),
          ),
        ),
      );
    }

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
                    searchTitle ?? Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (counts != null) _FolderCounts(counts!),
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
  final Widget? searchTitle;
  final String? searchPath;
  final VaultEntry entry;
  final bool selected;
  final bool selectionMode;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onLongPress;
  final void Function(TapUpDetails details) onSecondaryTapUp;
  final void Function(String action) onAction;
  final List<PopupMenuEntry<String>> Function(BuildContext context)? menuBuilder;
  final int? chatId;
  final CoverCacheService? coverService;

  const VaultFileGridTile({
    super.key,
    this.searchTitle,
    this.searchPath,
    required this.entry,
    required this.selected,
    this.selectionMode = false,
    required this.onTap,
    this.onDoubleTap,
    this.onLongPress,
    required this.onSecondaryTapUp,
    required this.onAction,
    this.menuBuilder,
    this.chatId,
    this.coverService,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final compactSelection =
        selectionMode && AppBreakpoints.isCompact(context);
    final bg = selected
        ? cs.primaryContainer.withValues(alpha: 0.45)
        : (isDark ? cs.surfaceContainer : cs.surfaceContainerLow);
    final showEncryptedVideoThumb = entry.isEncrypted &&
        entry.localPath != null &&
        entry.localPath!.isNotEmpty &&
        chatId != null &&
        chatId != 0;
    final showImagePreview = isCoverImageFile(entry.displayName) &&
        (entry.localPath != null || (chatId != null && coverService != null));

    if (showImagePreview || showEncryptedVideoThumb) {
      final placeholder = ColoredBox(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
        child: Center(
          child: DriveFileIcon(
            name: entry.displayName,
            isDownloaded: entry.localPath != null,
            size: 28,
          ),
        ),
      );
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      showEncryptedVideoThumb
                          ? VaultEncryptedVideoThumbnail(
                              chatId: chatId!,
                              messageId: entry.messageId,
                              localPath: entry.localPath!,
                              placeholder: placeholder,
                            )
                          : VaultCoverThumbnail(
                              chatId: chatId ?? 0,
                              messageId: entry.messageId,
                              initialLocalPath: entry.localPath,
                              coverService: coverService,
                              placeholder: placeholder,
                            ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: compactSelection
                            ? SizedBox.square(
                                dimension: 26,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? cs.surface
                                        : Colors.black.withValues(alpha: 0.45),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    selected
                                        ? Icons.check_circle_rounded
                                        : Icons.radio_button_unchecked_rounded,
                                    size: 20,
                                    color: selected ? cs.primary : Colors.white,
                                  ),
                                ),
                              )
                            : SizedBox.square(
                                dimension: 28,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.48),
                                    shape: BoxShape.circle,
                                  ),
                                  child: PopupMenuButton<String>(
                                    padding: EdgeInsets.zero,
                                    icon: const Icon(
                                      Icons.more_vert_rounded,
                                      size: 16,
                                      color: Colors.white,
                                    ),
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    style: IconButton.styleFrom(
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    onSelected: onAction,
                                    itemBuilder: (ctx) =>
                                        menuBuilder?.call(ctx) ??
                                        fileMenuItems(
                                          inTrash: isInTrash(entry.path),
                                          labels: ctx
                                              .read<AppSettingsProvider>()
                                              .labels,
                                          isPinnedOffline: _isEntryPinnedOffline(
                                            ctx,
                                            entry.messageId,
                                          ),
                                        ),
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 5, 8, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      searchTitle ?? Text(
                        entry.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: selected ? cs.onPrimaryContainer : cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              searchPath ?? formatSize(entry.size),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 11.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (entry.isEncrypted) ...[
                            const SizedBox(width: 6),
                            const TvencLockBadge(),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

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
                            name: entry.displayName,
                            isDownloaded: entry.localPath != null,
                            size: 26,
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    searchTitle ?? Text(
                      entry.displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: selected ? cs.onPrimaryContainer : cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            searchPath ?? formatSize(entry.size),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 11.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (entry.isEncrypted) ...[
                          const SizedBox(width: 6),
                          const TvencLockBadge(),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              Positioned(
                top: compactSelection ? 10 : 2,
                right: compactSelection ? 10 : 2,
                child: compactSelection
                    ? Icon(
                        selected
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 22,
                        color: selected ? cs.primary : cs.onSurfaceVariant,
                      )
                    : PopupMenuButton<String>(
                        onSelected: onAction,
                        itemBuilder: (ctx) =>
                            menuBuilder?.call(ctx) ??
                            fileMenuItems(
                              inTrash: isInTrash(entry.path),
                              labels: ctx.read<AppSettingsProvider>().labels,
                              isPinnedOffline: _isEntryPinnedOffline(
                                ctx,
                                entry.messageId,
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

class VaultListHeader extends StatelessWidget {
  final VaultSortField sortField;
  final SortDirection sortDirection;
  final void Function(VaultSortField field) onSort;
  final Map<String, String> labels;
  final Widget? scopeSelector;
  final Widget? trailing;

  const VaultListHeader({
    super.key,
    required this.sortField,
    required this.sortDirection,
    required this.onSort,
    required this.labels,
    this.scopeSelector,
    this.trailing,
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
          Expanded(
            flex: 8,
            child: Row(
              children: [
                _headerCell(
                  context,
                  label: labels['col_name']!,
                  field: VaultSortField.name,
                  align: TextAlign.start,
                  flex: 1,
                ),
                if (scopeSelector != null)
                  Flexible(flex: 2, child: scopeSelector!),
              ],
            ),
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
          SizedBox(
            width: 40,
            child: trailing == null
                ? null
                : Align(
                    alignment: Alignment.centerRight,
                    child: trailing,
                  ),
          ),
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
  final void Function(SortDirection direction)? onSortDirection;
  final Map<String, String> labels;
  final Widget? scopeSelector;
  final Widget? trailing;

  const VaultCompactSortBar({
    super.key,
    required this.totalCount,
    required this.sortField,
    required this.sortDirection,
    required this.onSort,
    this.onSortDirection,
    required this.labels,
    this.scopeSelector,
    this.trailing,
  });

  String _labelFor(VaultSortField field) => switch (field) {
        VaultSortField.name => labels['col_name'] ?? 'Name',
        VaultSortField.mtime => labels['col_mtime'] ?? 'Modified',
        VaultSortField.size => labels['col_size'] ?? 'Size',
      };

  IconData _iconFor(VaultSortField field) => switch (field) {
        VaultSortField.name => Icons.sort_by_alpha_rounded,
        VaultSortField.mtime => Icons.schedule_rounded,
        VaultSortField.size => Icons.data_usage_rounded,
      };

  Future<void> _openSortSheet(BuildContext context) async {
    final ascLabel = labels['sort_direction_asc'] ?? 'Ascending';
    final descLabel = labels['sort_direction_desc'] ?? 'Descending';
    final result = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final cs = theme.colorScheme;
        final isAsc = sortDirection == SortDirection.ascending;

        Widget dirButton({
          required Key key,
          required SortDirection dir,
          required IconData icon,
          required String label,
          required bool active,
        }) {
          return Expanded(
            child: InkWell(
              key: key,
              borderRadius: BorderRadius.circular(12),
              onTap: () => Navigator.of(ctx).pop(dir),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                decoration: BoxDecoration(
                  color: active
                      ? AppUiTokens.softPrimaryFill(cs, theme.brightness)
                      : cs.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: active
                        ? AppUiTokens.softPrimaryBorder(cs, theme.brightness)
                        : cs.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      icon,
                      size: 16,
                      color: active ? cs.primary : cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                          color: active ? cs.primary : cs.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  labels['sort_sheet_title'] ?? 'Sort by',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Divider(
                height: 1,
                color: cs.outlineVariant.withValues(alpha: AppUiTokens.hairlineAlpha),
              ),
              const SizedBox(height: 6),
              for (final f in VaultSortField.values)
                Builder(builder: (_) {
                  final selected = sortField == f;
                  return ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    tileColor: selected
                        ? AppUiTokens.softPrimaryFill(cs, theme.brightness)
                        : null,
                    leading: Icon(
                      _iconFor(f),
                      size: 20,
                      color: selected ? cs.primary : cs.onSurfaceVariant,
                    ),
                    title: Text(
                      _labelFor(f),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        color: selected ? cs.primary : cs.onSurface,
                      ),
                    ),
                    trailing: selected
                        ? Icon(Icons.check_rounded, size: 18, color: cs.primary)
                        : null,
                    onTap: () => Navigator.of(ctx).pop(f),
                  );
                }),
              const SizedBox(height: 8),
              Divider(
                height: 1,
                color: cs.outlineVariant.withValues(alpha: AppUiTokens.hairlineAlpha),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  dirButton(
                    key: const ValueKey('sort-dir-asc'),
                    dir: SortDirection.ascending,
                    icon: Icons.arrow_upward_rounded,
                    label: ascLabel,
                    active: isAsc,
                  ),
                  const SizedBox(width: 10),
                  dirButton(
                    key: const ValueKey('sort-dir-desc'),
                    dir: SortDirection.descending,
                    icon: Icons.arrow_downward_rounded,
                    label: descLabel,
                    active: !isAsc,
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
    if (result == null || !context.mounted) return;
    if (result is VaultSortField) {
      onSort(result);
    } else if (result is SortDirection) {
      if (onSortDirection != null) {
        onSortDirection!(result);
      } else if (result != sortDirection) {
        onSort(sortField);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hPad = AppBreakpoints.horizontalInset(context);
    final countText = (labels['items_count'] ?? '{count}')
        .replaceAll('{count}', '$totalCount');

    final sortLabel = _labelFor(sortField);
    final arrow = sortDirection == SortDirection.ascending
        ? Icons.arrow_upward_rounded
        : Icons.arrow_downward_rounded;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 3),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .28),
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
          const SizedBox(width: 8),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
                final compactSort = scopeSelector != null &&
                    box.maxWidth < (trailing != null ? 268 : 230) * scale;
                return Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (scopeSelector != null) ...[
                      Flexible(child: scopeSelector!),
                      const SizedBox(width: 6),
                    ],
                    if (compactSort)
                      IconButton(
                        key: const ValueKey('vault-sort-button'),
                        tooltip: "${labels['sort_sheet_title']} · $sortLabel",
                        style: IconButton.styleFrom(
                          foregroundColor: cs.primary,
                          backgroundColor: AppUiTokens.softPrimaryFill(cs, theme.brightness),
                          minimumSize: const Size(48, 36),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => _openSortSheet(context),
                        icon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(_iconFor(sortField), size: 17),
                            const SizedBox(width: 2),
                            Icon(arrow, size: 14),
                          ],
                        ),
                      )
                    else
                      AppCapsulePill(
                        key: const ValueKey('vault-sort-button'),
                        icon: Icons.sort_rounded,
                        label: sortLabel,
                        trailingIcon: arrow,
                        active: true,
                        onTap: () => _openSortSheet(context),
                      ),
                    if (trailing != null) ...[
                      const SizedBox(width: 6),
                      trailing!,
                    ],
                  ],
                );
              },
            ),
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
