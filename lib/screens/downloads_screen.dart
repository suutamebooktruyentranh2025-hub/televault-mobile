import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../models/offline_file_record.dart';
import '../providers/app_settings_provider.dart';
import '../services/crypto/tvenc_format.dart';
import '../services/crypto/tvenc_key_service.dart';
import '../services/offline_download_service.dart';
import '../services/offline_thumbnail_service.dart';
import '../utils/file_viewer_kind.dart';
import '../widgets/app_breakpoints.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/crypto/vault_passphrase_dialog.dart';
import '../widgets/entry_tile.dart';

/// Manager screen for durable, auto-evict-exempt offline downloads.
class DownloadsScreen extends StatefulWidget {
  final void Function(OfflineFileWithProgress item) onOpenItem;
  final bool showAppBar;

  const DownloadsScreen({
    super.key,
    required this.onOpenItem,
    this.showAppBar = false,
  });

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String _format = '';
  late Set<String> _formats;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final items = context.watch<OfflineDownloadService>().items;
    _formats = items.map((item) => _fileFormat(item.file)).toSet();
    if (!_formats.contains(_format)) _format = '';
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _changingLock = false;

  Future<TvencHeader?> _firstReadableHeader(List<OfflineFileWithProgress> items) async {
    for (final item in items) {
      if (!mounted) break;
      if (!item.file.isEncrypted) continue;
      try {
        final file = await File(item.file.offlinePath).open();
        try {
          return await TvencCipher.readHeader(file);
        } finally {
          await file.close();
        }
      } on FileSystemException {
        continue;
      } on TvencFormatException {
        continue;
      }
    }
    return null;
  }

  Future<void> _toggleLock(TvencKeyService keys, bool unlocked) async {
    if (_changingLock) return;
    FocusScope.of(context).unfocus();
    setState(() => _changingLock = true);
    final labels = context.read<AppSettingsProvider>().labels;
    String? message;
    SnackBarAction? retry;
    try {
      if (unlocked) {
        await keys.lockDevice();
        message = labels['tvenc_settings_locked_snack'];
      } else {
        final header = await _firstReadableHeader(context.read<OfflineDownloadService>().items);
        if (!mounted) return;
        if (header == null) {
          message = labels['library_unlock_unavailable'];
        } else {
          final key = await showUnlockEncryptedVideoDialog(
            context,
            keyService: keys,
            header: header,
            librarySession: true,
          );
          final bytes = key?.aesKeyBytes;
          if (bytes != null) bytes.fillRange(0, bytes.length, 0);
        }
      }
    } on Exception {
      message = labels[unlocked ? 'library_lock_failed' : 'library_unlock_unavailable'];
      if (unlocked && mounted) {
        final revision = keys.sessionRevision.value;
        retry = SnackBarAction(
          label: labels['library_lock_retry']!,
          onPressed: () {
            if (mounted && keys.isDeviceLocked && keys.sessionRevision.value == revision) {
              unawaited(_toggleLock(keys, true));
            }
          },
        );
      }
    } finally {
      if (mounted) setState(() => _changingLock = false);
    }
    if (mounted && message != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(message), action: retry),
      );
    }
  }

  Future<void> _renameOfflineFile(
    BuildContext context,
    OfflineDownloadService service,
    OfflineFileRecord file,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final nextName = await showDialog<String>(
      context: context,
      builder: (_) => _RenameOfflineDialog(
        initialName: file.displayName,
        labels: s,
      ),
    );
    if (nextName == null || nextName == file.displayName || !mounted) return;
    await service.renameOfflineDisplayName(
      file.chatId,
      file.messageId,
      nextName,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          settings.t('downloads_renamed_snack', {'name': nextName}),
        ),
      ),
    );
  }

  Future<void> _confirmRemoveItem(
    BuildContext context,
    OfflineDownloadService service,
    OfflineFileRecord file,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final cs = Theme.of(context).colorScheme;
    final thumbService = _resolveThumbService(context);
    final displayName = _displayTitleFor(file);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s['downloads_remove_confirm_title']!),
        content: Text(
          settings.t('downloads_remove_confirm_body', {'name': displayName}),
        ),
        actions: [
          TextButton(
            key: const ValueKey('downloads-remove-cancel-btn'),
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s['action_cancel']!),
          ),
          FilledButton(
            key: const ValueKey('downloads-remove-confirm-btn'),
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s['downloads_action_remove']!),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await service.removeOfflineCopy(file.chatId, file.messageId);
    if (thumbService != null) {
      await thumbService.removeThumbnail(file.chatId, file.messageId);
    }
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          settings.t('offline_unpinned_snack', {'name': displayName}),
        ),
      ),
    );
  }

  Future<void> _confirmClearAll(
    BuildContext context,
    OfflineDownloadService service,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final cs = Theme.of(context).colorScheme;
    final thumbService = _resolveThumbService(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s['downloads_clear_all']!),
        content: Text(s['downloads_clear_all_confirm']!),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s['action_cancel']!),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s['downloads_clear_all']!),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await service.clearAllOfflineCopies();
      if (thumbService != null) {
        await thumbService.clearAllThumbnails();
      }
    }
  }

  OfflineThumbnailService? _resolveThumbService(BuildContext context) {
    try {
      return context.read<OfflineThumbnailService?>();
    } catch (_) {
      return null;
    }
  }

  OfflineThumbnailService? _watchThumbService(BuildContext context) {
    try {
      return context.watch<OfflineThumbnailService?>();
    } catch (_) {
      return null;
    }
  }

  String _fileFormat(OfflineFileRecord file) {
    // Local display names can be edited independently of the original file.
    var name = file.vaultPath;
    if (file.isEncrypted && name.toLowerCase().endsWith('.tvenc')) {
      name = name.substring(0, name.length - 6);
    }
    var ext = p.posix.extension(name);
    if (ext.isEmpty) ext = p.posix.extension(_displayTitleFor(file));
    return ext.length > 1 ? ext.substring(1).toUpperCase() : file.kind.name.toUpperCase();
  }

  String _displayTitleFor(OfflineFileRecord file) {
    final name = file.displayName;
    if (file.isEncrypted && name.toLowerCase().endsWith('.tvenc')) {
      final stripped = name.substring(0, name.length - 6).trim();
      if (stripped.isNotEmpty) return stripped;
    }
    return name;
  }

  String _formatBadge(OfflineFileRecord file, Map<String, String> s) {
    if (file.isEncrypted) return s['downloads_encrypted_badge']!;
    return _fileFormat(file);
  }

  String _originLabel(OfflineFileRecord file) {
    final dir = p.posix.dirname(file.vaultPath);
    if (dir == '/' || dir == '.') return file.vaultTitle;
    return '${file.vaultTitle} · $dir';
  }

  String _resumeLabel(ViewerKind kind, Map<String, String> s) {
    return switch (kind) {
      ViewerKind.comic ||
      ViewerKind.ebook ||
      ViewerKind.pdf => s['downloads_action_resume_read']!,
      ViewerKind.video => s['downloads_action_resume_play']!,
      ViewerKind.image ||
      ViewerKind.text ||
      ViewerKind.other => s['downloads_action_open']!,
    };
  }

  IconData _kindIcon(ViewerKind kind, {bool isEncrypted = false}) {
    if (isEncrypted) return Icons.lock_rounded;
    return switch (kind) {
      ViewerKind.comic => Icons.menu_book_rounded,
      ViewerKind.ebook => Icons.auto_stories_rounded,
      ViewerKind.video => Icons.play_circle_outline_rounded,
      ViewerKind.pdf => Icons.picture_as_pdf_rounded,
      ViewerKind.image => Icons.image_outlined,
      ViewerKind.text => Icons.description_outlined,
      ViewerKind.other => Icons.insert_drive_file_outlined,
    };
  }

  List<OfflineFileWithProgress> _filtered(List<OfflineFileWithProgress> items) {
    final q = _query.trim().toLowerCase();
    return items.where((item) {
      if (_format.isNotEmpty && _fileFormat(item.file) != _format) {
        return false;
      }
      if (q.isNotEmpty) {
        final nameMatch = item.file.displayName.toLowerCase().contains(q);
        final pathMatch = item.file.vaultPath.toLowerCase().contains(q);
        final vaultMatch = item.file.vaultTitle.toLowerCase().contains(q);
        if (!nameMatch && !pathMatch && !vaultMatch) return false;
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<OfflineDownloadService>();
    final thumbService = _watchThumbService(context);
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hPad = AppBreakpoints.horizontalInset(context);

    final allItems = service.items;
    final filtered = _filtered(allItems);
    final keys = context.watch<TvencKeyService?>();
    final unlocked = thumbService?.isVaultUnlocked ?? false;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Compact 1-row storage summary strip
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 6),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  if (MediaQuery.sizeOf(context).width >= 400) ...[
                    const AppIconBadge(
                      icon: Icons.offline_pin_rounded,
                      size: 34,
                      iconSize: 18,
                      radius: 10,
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: settings.t('downloads_summary_files', {
                                  'count': '${allItems.length}',
                                }),
                                style: theme.textTheme.labelLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              TextSpan(
                                text: ' · ${formatSize(service.totalBytes)}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              size: 12,
                              color: cs.primary,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                s['downloads_exempt_badge']!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: cs.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (allItems.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    AppCapsulePill(
                      key: const ValueKey('downloads-format-dropdown'),
                      icon: Icons.filter_list_rounded,
                      label: _format.isEmpty ? s['downloads_format']! : _format,
                      tooltip: s['downloads_format'],
                      trailingIcon: Icons.keyboard_arrow_down_rounded,
                      active: _format.isNotEmpty,
                      maxWidth: 132,
                      onTap: () => showAppOptionsSheet<String>(
                        context,
                        title: s['downloads_format']!,
                        options: [
                          for (final format in ['', ...(_formats.toList()..sort())])
                            AppSheetOption(
                              value: format,
                              label: format.isEmpty ? s['downloads_filter_all']! : format,
                              selected: _format == format,
                            ),
                        ],
                        onSelected: (value) => setState(() {
                          _format = _formats.contains(value) ? value : '';
                        }),
                      ),
                    ),
                    PopupMenuButton<String>(
                      key: const ValueKey('downloads-actions'),
                      tooltip: s['vault_more_actions'],
                      position: PopupMenuPosition.under,
                      borderRadius: BorderRadius.circular(18),
                      onSelected: (action) {
                        if (action == 'clear') {
                          _confirmClearAll(context, service, settings);
                        }
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          key: const ValueKey('downloads-clear-all-btn'),
                          value: 'clear',
                          child: Row(
                            children: [
                              Icon(Icons.delete_outline_rounded, color: cs.error, size: 19),
                              const SizedBox(width: 12),
                              Flexible(child: Text(s['downloads_clear_all']!,
                                  style: TextStyle(color: cs.error))),
                            ],
                          ),
                        ),
                      ],
                      child: const SizedBox.square(
                        dimension: 36,
                        child: Icon(Icons.more_vert_rounded, size: 22),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),

        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 10),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('downloads-search-field'),
                  controller: _searchController,
                  onChanged: (value) => setState(() => _query = value),
                  decoration: InputDecoration(
                    hintText: s['downloads_search_hint']!,
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _query = '');
                            },
                          )
                        : null,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                ),
              ),
              if (keys != null && thumbService != null &&
                  (unlocked || allItems.any((item) => item.file.isEncrypted))) ...[
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  key: const ValueKey('library-video-lock'),
                  tooltip: s[unlocked ? 'library_lock_video' : 'tvenc_unlock_title'],
                  icon: Icon(unlocked ? Icons.lock_open_rounded : Icons.lock_outline_rounded),
                  onPressed: _changingLock ? null : () => _toggleLock(keys, unlocked),
                ),
              ],
            ],
          ),
        ),

        const Divider(height: 1),

        // List body
        Expanded(
          child: allItems.isEmpty
              ? AppEmptyState(
                  icon: Icons.offline_pin_outlined,
                  title: s['downloads_empty_title']!,
                  subtitle: s['downloads_empty_subtitle']!,
                )
              : filtered.isEmpty
              ? AppEmptyState(
                  icon: Icons.search_off_rounded,
                  title: s['downloads_empty_filtered']!,
                )
              : ListView.separated(
                  padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 24),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final item = filtered[index];
                    final file = item.file;
                    final progress = item.progress;
                    final fraction = (progress?.progressFraction ?? 0.0).clamp(
                      0.0,
                      1.0,
                    );
                    final progressText = formatReadingProgressSummary(
                      file.kind,
                      progress,
                      settings.t,
                    );
                    final itemKey = '${file.chatId}-${file.messageId}';
                    final displayTitle = _displayTitleFor(file);

                    return Material(
                      color: cs.surfaceContainerLow,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: cs.outlineVariant.withValues(alpha: 0.42),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: ValueKey('downloads-card-$itemKey'),
                        onTap: () => widget.onOpenItem(item),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              _OfflineThumbTile(
                                key: ValueKey('offline-thumb-$itemKey'),
                                file: file,
                                thumbService: thumbService,
                                progressFraction: fraction,
                                fallbackIcon: _kindIcon(
                                  file.kind,
                                  isEncrypted: file.isEncrypted,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      displayTitle,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            height: 1.2,
                                          ),
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      spacing: 6,
                                      runSpacing: 2,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: file.isEncrypted
                                                ? cs.tertiaryContainer
                                                : cs.surfaceContainerHighest,
                                            borderRadius:
                                                BorderRadius.circular(5),
                                          ),
                                          child: Text(
                                            _formatBadge(file, s),
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w700,
                                                  color: file.isEncrypted
                                                      ? cs.onTertiaryContainer
                                                      : cs.onSurfaceVariant,
                                                ),
                                          ),
                                        ),
                                        Text(
                                          '${_originLabel(file)} · ${formatSize(file.size)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: cs.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      progressText,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              PopupMenuButton<String>(
                                key: ValueKey('downloads-menu-$itemKey'),
                                icon: Icon(
                                  Icons.more_vert_rounded,
                                  size: 20,
                                  color: cs.onSurfaceVariant,
                                ),
                                padding: EdgeInsets.zero,
                                splashRadius: 20,
                                onSelected: (action) {
                                  switch (action) {
                                    case 'open':
                                      widget.onOpenItem(item);
                                    case 'rename':
                                      unawaited(
                                        _renameOfflineFile(
                                          context,
                                          service,
                                          file,
                                          settings,
                                        ),
                                      );
                                    case 'remove':
                                      unawaited(
                                        _confirmRemoveItem(
                                          context,
                                          service,
                                          file,
                                          settings,
                                        ),
                                      );
                                  }
                                },
                                itemBuilder: (ctx) => [
                                  PopupMenuItem<String>(
                                    key: ValueKey('downloads-open-$itemKey'),
                                    value: 'open',
                                    child: Row(
                                      children: [
                                        Icon(
                                          file.kind == ViewerKind.video
                                              ? Icons.play_arrow_rounded
                                              : Icons.menu_book_rounded,
                                          size: 18,
                                          color: cs.primary,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(_resumeLabel(file.kind, s)),
                                      ],
                                    ),
                                  ),
                                  PopupMenuItem<String>(
                                    key: ValueKey('downloads-rename-$itemKey'),
                                    value: 'rename',
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons
                                              .drive_file_rename_outline_rounded,
                                          size: 18,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(s['downloads_action_rename']!),
                                      ],
                                    ),
                                  ),
                                  const PopupMenuDivider(height: 8),
                                  PopupMenuItem<String>(
                                    key: ValueKey('downloads-remove-$itemKey'),
                                    value: 'remove',
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.delete_outline_rounded,
                                          size: 18,
                                          color: cs.error,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          s['downloads_action_remove']!,
                                          style: TextStyle(color: cs.error),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );

    if (widget.showAppBar) {
      return Scaffold(
        appBar: AppBar(title: Text(s['downloads_title']!)),
        body: content,
      );
    }
    return content;
  }
}

class _OfflineThumbTile extends StatefulWidget {
  const _OfflineThumbTile({
    super.key,
    required this.file,
    required this.thumbService,
    required this.progressFraction,
    required this.fallbackIcon,
  });

  final OfflineFileRecord file;
  final OfflineThumbnailService? thumbService;
  final double progressFraction;
  final IconData fallbackIcon;

  @override
  State<_OfflineThumbTile> createState() => _OfflineThumbTileState();
}

class _OfflineThumbTileState extends State<_OfflineThumbTile> {
  int _lastRequestedKeyHash = 0;
  bool? _lastUnlocked;

  bool get _supportsThumb =>
      widget.file.kind == ViewerKind.video ||
      widget.file.kind == ViewerKind.comic;

  void _maybeRequestThumbnail() {
    final service = widget.thumbService;
    if (service == null || !_supportsThumb) return;
    if (widget.file.isEncrypted && !service.isVaultUnlocked) return;
    final cached = service.getCachedBytes(
      widget.file,
      isVaultUnlocked: service.isVaultUnlocked,
    );
    if (cached != null) return;
    final reqHash = Object.hash(
      widget.file.chatId,
      widget.file.messageId,
      service.isVaultUnlocked,
    );
    if (reqHash == _lastRequestedKeyHash) return;
    _lastRequestedKeyHash = reqHash;
    unawaited(service.requestThumbnail(widget.file));
  }

  @override
  void initState() {
    super.initState();
    _lastUnlocked = widget.thumbService?.isVaultUnlocked;
    _maybeRequestThumbnail();
  }

  @override
  void didUpdateWidget(covariant _OfflineThumbTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    final unlockedNow = widget.thumbService?.isVaultUnlocked;
    if (oldWidget.file.chatId != widget.file.chatId ||
        oldWidget.file.messageId != widget.file.messageId ||
        oldWidget.thumbService != widget.thumbService ||
        _lastUnlocked != unlockedNow) {
      _lastRequestedKeyHash = 0;
      _lastUnlocked = unlockedNow;
    }
    _maybeRequestThumbnail();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final service = widget.thumbService;
    final isUnlocked = service?.isVaultUnlocked ?? false;
    final thumbBytes = (_supportsThumb && service != null)
        ? service.getCachedBytes(widget.file, isVaultUnlocked: isUnlocked)
        : null;

    final progressBar = widget.progressFraction > 0
        ? Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SizedBox(
              height: 3,
              child: LinearProgressIndicator(
                value: widget.progressFraction,
                backgroundColor: Colors.black.withValues(alpha: 0.35),
                valueColor: AlwaysStoppedAnimation<Color>(cs.primary),
              ),
            ),
          )
        : const SizedBox.shrink();

    if (thumbBytes != null && thumbBytes.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 96,
          height: 58,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(
                thumbBytes,
                fit: BoxFit.cover,
                gaplessPlayback: false,
              ),
              if (widget.file.kind == ViewerKind.video)
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.48),
                      shape: BoxShape.circle,
                    ),
                    child: const Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 18,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              progressBar,
            ],
          ),
        ),
      );
    }

    final effectiveFallbackIcon =
        (widget.file.isEncrypted &&
            isUnlocked &&
            widget.file.kind == ViewerKind.video)
        ? Icons.play_circle_outline_rounded
        : widget.fallbackIcon;

    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: _supportsThumb ? 96 : 48,
        height: _supportsThumb ? 58 : 48,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: AppUiTokens.softPrimaryFill(cs, brightness),
              child: Center(
                child: Icon(
                  effectiveFallbackIcon,
                  size: 22,
                  color: cs.primary,
                ),
              ),
            ),
            progressBar,
          ],
        ),
      ),
    );
  }
}

class _RenameOfflineDialog extends StatefulWidget {
  const _RenameOfflineDialog({
    required this.initialName,
    required this.labels,
  });

  final String initialName;
  final Map<String, String> labels;

  @override
  State<_RenameOfflineDialog> createState() => _RenameOfflineDialogState();
}

class _RenameOfflineDialogState extends State<_RenameOfflineDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialName);
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = widget.labels['downloads_rename_hint']!);
      return;
    }
    Navigator.pop(context, trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.labels;
    return AlertDialog(
      title: Text(s['downloads_rename_title']!),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            s['downloads_rename_subtitle']!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('downloads-rename-input'),
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (_errorText != null) setState(() => _errorText = null);
            },
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              hintText: s['downloads_rename_hint']!,
              errorText: _errorText,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s['action_cancel']!),
        ),
        FilledButton(
          key: const ValueKey('downloads-rename-save-btn'),
          onPressed: _submit,
          child: Text(s['action_save']!),
        ),
      ],
    );
  }
}
