import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/vault_entry.dart';
import '../../models/vault_tree.dart';
import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../services/tv/tv_watch_history_store.dart';
import '../../utils/cover_picker.dart';
import '../../utils/file_viewer_kind.dart';
import '../../widgets/tv/tv_focusable_card.dart';
import '../../widgets/tv/tv_media_thumbnail.dart';
import 'tv_image_viewer_screen.dart';
import 'tv_video_player_screen.dart';

/// Netflix-style TV Home view:
/// - Dynamic full-bleed Hero Spotlight that updates as D-pad focuses cards below.
/// - Horizontal 16:9 rails: Continue Watching, Root Folders, and Recently Added.
/// - Clear guidance when no vaults are authorized.
class TvHomeView extends StatefulWidget {
  const TvHomeView({
    super.key,
    required this.onBrowseFolders,
    this.onOpenFolder,
  });

  final VoidCallback onBrowseFolders;
  final ValueChanged<String>? onOpenFolder;

  @override
  State<TvHomeView> createState() => _TvHomeViewState();
}

class _TvHomeViewState extends State<TvHomeView> {
  List<VaultEntry>? _cachedEntries;
  List<String> _rootFolders = const <String>[];
  Map<String, FolderStats> _rootFolderStats = const <String, FolderStats>{};
  Map<String, FolderCoverMeta> _rootFolderCovers =
      const <String, FolderCoverMeta>{};
  Map<String, VaultEntry> _rootFolderVideos = const <String, VaultEntry>{};
  Map<int, VaultEntry> _entriesByMessageId = const <int, VaultEntry>{};
  List<VaultEntry> _recentMedia = const <VaultEntry>[];

  VaultEntry? _focusedEntry;
  String? _focusedFolderName;

  void _ensureCache(List<VaultEntry> entries) {
    if (identical(_cachedEntries, entries)) return;
    _cachedEntries = entries;
    _focusedEntry = null;
    _focusedFolderName = null;

    final listing = listFolder(entries, '/');
    _rootFolders = listing.folders;
    _rootFolderStats = _rootFolders.isEmpty
        ? const <String, FolderStats>{}
        : computeSubfolderStats(entries, '/');
    _rootFolderCovers = _rootFolders.isEmpty
        ? const <String, FolderCoverMeta>{}
        : computeSubfolderCovers(entries, '/');
    _rootFolderVideos = _rootFolders.isEmpty
        ? const <String, VaultEntry>{}
        : computeSubfolderRepresentativeVideos(entries, '/');
    _entriesByMessageId = <int, VaultEntry>{
      for (final e in entries) e.messageId: e,
    };

    final media = entries.where((e) {
      if (e.isDir) return false;
      final kind = viewerKindOf(
        e.displayName,
        isEncryptedVideo: e.isEncrypted,
      );
      return kind == ViewerKind.video || kind == ViewerKind.image;
    }).toList()
      ..sort((a, b) => b.mtime.compareTo(a.mtime));
    _recentMedia = media.length > 12 ? media.sublist(0, 12) : media;
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final tv = context.watch<TvSessionProvider>();
    final palette = TvPalette.of(context);

    if (tv.loadingVault) {
      return Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 460),
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: palette.surfaceElevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: palette.accent),
              const SizedBox(height: 16),
              Text(
                tv.syncStageMessage.isNotEmpty
                    ? tv.syncStageMessage
                    : 'Đang đồng bộ ${tv.activeVaultTitle}...',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: palette.text,
                ),
              ),
              if (tv.scannedCount > 0) ...[
                const SizedBox(height: 6),
                Text(
                  '${tv.scannedCount} mục đã quét',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: palette.accent,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (tv.allowedVaults.isEmpty || tv.activeVaultChatId == null) {
      return Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 560),
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: palette.surfaceElevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_person_outlined,
                size: 56,
                color: palette.accent,
              ),
              const SizedBox(height: 16),
              Text(
                settings.t('tv_home_no_vaults_title'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                settings.t('tv_home_no_vaults_body'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  color: palette.textMuted,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final history = tv.continueWatching;
    _ensureCache(tv.activeEntries);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeroSpotlight(context, settings, tv, palette, history),
          if (history.isNotEmpty) ...[
            const SizedBox(height: 24),
            _sectionHeader(
              palette: palette,
              title: settings.t('tv_home_continue_row'),
              trailing: '${history.length} video',
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 188,
              child: ListView.separated(
                clipBehavior: Clip.none,
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                scrollDirection: Axis.horizontal,
                itemCount: history.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (ctx, i) {
                  final item = history[i];
                  final matchedEntry = _entriesByMessageId[item.messageId];
                  return TvFocusableCard(
                    onFocusChange: (focused) {
                      if (focused && matchedEntry != null) {
                        setState(() {
                          _focusedEntry = matchedEntry;
                          _focusedFolderName = null;
                        });
                      }
                    },
                    onPressed: () =>
                        _openByMessageId(context, tv, item.messageId),
                    backgroundColor: palette.surface,
                    unfocusedBorderColor: palette.border,
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 236,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (matchedEntry != null)
                                  TvMediaEntryThumbnail(
                                    chatId: tv.activeVaultChatId,
                                    entry: matchedEntry,
                                    coverService: tv.coverCacheService,
                                    videoThumbnailService:
                                        tv.offlineThumbnailService,
                                    borderRadius: BorderRadius.zero,
                                    showVideoBadge: false,
                                  )
                                else
                                  DecoratedBox(
                                    decoration: const BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          Color(0xFF1F3654),
                                          Color(0xFF0E1B2B),
                                        ],
                                      ),
                                    ),
                                    child: Center(
                                      child: Icon(
                                        Icons.movie_outlined,
                                        size: 38,
                                        color: Colors.white
                                            .withValues(alpha: 0.85),
                                      ),
                                    ),
                                  ),
                                Align(
                                  alignment: Alignment.bottomCenter,
                                  child: Container(
                                    height: 4,
                                    color: Colors.black38,
                                    alignment: Alignment.centerLeft,
                                    child: FractionallySizedBox(
                                      widthFactor:
                                          item.progress.clamp(0.0, 1.0),
                                      child: Container(color: palette.accent),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: palette.text,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _formatProgress(
                                    item.positionMs,
                                    item.durationMs,
                                  ),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          if (_rootFolders.isNotEmpty) ...[
            const SizedBox(height: 24),
            _sectionHeader(
              palette: palette,
              title: settings.t('tv_folders_title'),
              trailing: '${_rootFolders.length}',
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 182,
              child: ListView.separated(
                clipBehavior: Clip.none,
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                scrollDirection: Axis.horizontal,
                itemCount: _rootFolders.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (ctx, i) {
                  final folderName = _rootFolders[i];
                  final folderPath = '/$folderName/';
                  final itemCount =
                      _rootFolderStats[folderName]?.totalFiles ?? 0;
                  return TvFocusableCard(
                    onFocusChange: (focused) {
                      if (focused) {
                        setState(() {
                          _focusedFolderName = folderName;
                          _focusedEntry = null;
                        });
                      }
                    },
                    onPressed: () {
                      final cb = widget.onOpenFolder;
                      if (cb != null) {
                        cb(folderPath);
                      } else {
                        widget.onBrowseFolders();
                      }
                    },
                    backgroundColor: palette.surface,
                    unfocusedBorderColor: palette.border,
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 224,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: TvFolderThumbnail(
                              chatId: tv.activeVaultChatId,
                              folderPath: folderPath,
                              coverMeta: _rootFolderCovers[folderName],
                              representativeVideo:
                                  _rootFolderVideos[folderName],
                              usePrecomputedVideo: true,
                              allEntries: tv.activeEntries,
                              coverService: tv.coverCacheService,
                              videoThumbnailService:
                                  tv.offlineThumbnailService,
                              borderRadius: BorderRadius.zero,
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  folderName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: palette.text,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '$itemCount mục',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          if (_recentMedia.isNotEmpty) ...[
            const SizedBox(height: 24),
            _sectionHeader(
              palette: palette,
              title: settings.t('tv_home_recent_row'),
              trailing: '${_recentMedia.length}',
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 182,
              child: ListView.separated(
                clipBehavior: Clip.none,
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                scrollDirection: Axis.horizontal,
                itemCount: _recentMedia.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (ctx, i) {
                  final entry = _recentMedia[i];
                  return TvFocusableCard(
                    onFocusChange: (focused) {
                      if (focused) {
                        setState(() {
                          _focusedEntry = entry;
                          _focusedFolderName = null;
                        });
                      }
                    },
                    onPressed: () {
                      final chatId = tv.activeVaultChatId;
                      if (chatId == null) return;
                      openTvMediaEntry(
                        context,
                        chatId: chatId,
                        entry: entry,
                        allEntries: _recentMedia,
                      );
                    },
                    backgroundColor: palette.surface,
                    unfocusedBorderColor: palette.border,
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 224,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: TvMediaEntryThumbnail(
                              chatId: tv.activeVaultChatId,
                              entry: entry,
                              coverService: tv.coverCacheService,
                              videoThumbnailService:
                                  tv.offlineThumbnailService,
                              borderRadius: BorderRadius.zero,
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: palette.text,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  entry.parent,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionHeader({
    required TvPalette palette,
    required String title,
    required String trailing,
  }) =>
      Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: palette.text,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            trailing,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: palette.textMuted,
            ),
          ),
        ],
      );

  Widget _buildHeroSpotlight(
    BuildContext context,
    AppSettingsProvider settings,
    TvSessionProvider tv,
    TvPalette palette,
    List<TvWatchHistoryEntry> history,
  ) {
    final activeFolder = _focusedFolderName;
    final activeEntry = _focusedEntry;
    final heroHistory = history.isNotEmpty ? history.first : null;
    final hasHistory = heroHistory != null && activeFolder == null && activeEntry == null;

    final String badgeText;
    final String title;
    final String subtitle;
    final String primaryLabel;
    final IconData primaryIcon;
    final VoidCallback onPrimary;
    Widget? backdrop;

    if (activeFolder != null) {
      final path = '/$activeFolder/';
      final count = _rootFolderStats[activeFolder]?.totalFiles ?? 0;
      badgeText = '${settings.t('tv_folders_title').toUpperCase()} • $count MỤC';
      title = activeFolder;
      subtitle = path;
      primaryLabel = settings.t('tv_home_browse_folders');
      primaryIcon = Icons.folder_open_rounded;
      onPrimary = () {
        final cb = widget.onOpenFolder;
        if (cb != null) {
          cb(path);
        } else {
          widget.onBrowseFolders();
        }
      };
      backdrop = TvFolderThumbnail(
        chatId: tv.activeVaultChatId,
        folderPath: path,
        coverMeta: _rootFolderCovers[activeFolder],
        representativeVideo: _rootFolderVideos[activeFolder],
        usePrecomputedVideo: true,
        allEntries: tv.activeEntries,
        coverService: tv.coverCacheService,
        videoThumbnailService: tv.offlineThumbnailService,
        borderRadius: BorderRadius.zero,
        showFolderBadge: false,
      );
    } else if (activeEntry != null) {
      final kind = viewerKindOf(
        activeEntry.displayName,
        isEncryptedVideo: activeEntry.isEncrypted,
      );
      badgeText = kind == ViewerKind.image ? 'ẢNH' : 'VIDEO';
      title = activeEntry.displayName;
      subtitle = activeEntry.parent;
      primaryLabel = kind == ViewerKind.image ? 'Xem ảnh' : 'Phát ngay';
      primaryIcon = kind == ViewerKind.image
          ? Icons.image_outlined
          : Icons.play_arrow_rounded;
      onPrimary = () {
        final chatId = tv.activeVaultChatId;
        if (chatId == null) return;
        openTvMediaEntry(
          context,
          chatId: chatId,
          entry: activeEntry,
          allEntries: _recentMedia.isNotEmpty ? _recentMedia : tv.activeEntries,
        );
      };
      backdrop = TvMediaEntryThumbnail(
        chatId: tv.activeVaultChatId,
        entry: activeEntry,
        coverService: tv.coverCacheService,
        videoThumbnailService: tv.offlineThumbnailService,
        borderRadius: BorderRadius.zero,
        showVideoBadge: false,
      );
    } else if (hasHistory) {
      final histEntry = _entriesByMessageId[heroHistory.messageId];
      badgeText = settings.t('tv_home_continue_row').toUpperCase();
      title = heroHistory.title;
      subtitle = _formatProgress(heroHistory.positionMs, heroHistory.durationMs);
      primaryLabel = settings.t('tv_home_continue');
      primaryIcon = Icons.play_arrow_rounded;
      onPrimary = () => _openByMessageId(context, tv, heroHistory.messageId);
      if (histEntry != null) {
        backdrop = TvMediaEntryThumbnail(
          chatId: tv.activeVaultChatId,
          entry: histEntry,
          coverService: tv.coverCacheService,
          videoThumbnailService: tv.offlineThumbnailService,
          borderRadius: BorderRadius.zero,
          showVideoBadge: false,
        );
      }
    } else {
      badgeText = tv.activeVaultTitle.toUpperCase();
      title = tv.activeVaultTitle;
      subtitle = '${tv.activeEntries.length} mục sẵn sàng phát trên TV';
      primaryLabel = settings.t('tv_home_browse_folders');
      primaryIcon = Icons.folder_open_rounded;
      onPrimary = widget.onBrowseFolders;
      final firstEntry = _recentMedia.firstOrNull;
      if (firstEntry != null) {
        backdrop = TvMediaEntryThumbnail(
          chatId: tv.activeVaultChatId,
          entry: firstEntry,
          coverService: tv.coverCacheService,
          videoThumbnailService: tv.offlineThumbnailService,
          borderRadius: BorderRadius.zero,
          showVideoBadge: false,
        );
      }
    }

    final showSecondaryBrowse =
        activeEntry != null || hasHistory;

    return Container(
      height: 270,
      width: double.infinity,
      decoration: BoxDecoration(
        color: palette.surfaceElevated,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (backdrop != null)
            Positioned.fill(
              child: Opacity(
                opacity: palette.isDark ? 0.65 : 0.42,
                child: backdrop,
              ),
            )
          else
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: palette.isDark
                      ? const [
                          Color(0xFF1E293B),
                          Color(0xFF0F172A),
                          Color(0xFF0A0D12),
                        ]
                      : const [
                          Color(0xFFE0F2FE),
                          Color(0xFFF1F5F9),
                          Color(0xFFFFFFFF),
                        ],
                ),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(gradient: palette.heroFadeLeft),
          ),
          DecoratedBox(
            decoration: BoxDecoration(gradient: palette.heroFadeBottom),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: palette.pillBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: palette.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        badgeText,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.3,
                          color: palette.text,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 34,
                      height: 1.12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.6,
                      color: palette.text,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    color: palette.textMuted,
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    TvFocusableCard(
                      autofocus: true,
                      backgroundColor: palette.ctaBg,
                      borderRadius: BorderRadius.circular(10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 12,
                      ),
                      onPressed: onPrimary,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(primaryIcon, color: palette.ctaText, size: 22),
                          const SizedBox(width: 8),
                          Text(
                            primaryLabel,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: palette.ctaText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (showSecondaryBrowse)
                      TvFocusableCard(
                        backgroundColor: palette.ctaSecondaryBg,
                        borderRadius: BorderRadius.circular(10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        onPressed: widget.onBrowseFolders,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.folder_open_rounded,
                              color: palette.ctaSecondaryText,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              settings.t('tv_home_browse_folders'),
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: palette.ctaSecondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatProgress(int posMs, int durMs) {
    final posMin = (posMs / 60000).floor();
    final durMin = (durMs / 60000).floor();
    if (durMin <= 0) return '$posMin phút';
    return '$posMin / $durMin phút';
  }

  void _openByMessageId(
    BuildContext context,
    TvSessionProvider tv,
    int messageId,
  ) {
    final entry = _entriesByMessageId[messageId];
    if (entry == null || tv.activeVaultChatId == null) {
      widget.onBrowseFolders();
      return;
    }
    openTvMediaEntry(
      context,
      chatId: tv.activeVaultChatId!,
      entry: entry,
      allEntries: tv.activeEntries,
    );
  }
}

/// Shared read-only helper to open a video or image entry from any TV view.
void openTvMediaEntry(
  BuildContext context, {
  required int chatId,
  required VaultEntry entry,
  required List<VaultEntry> allEntries,
}) {
  final kind = viewerKindOf(
    entry.displayName,
    isEncryptedVideo: entry.isEncrypted,
  );
  if (kind == ViewerKind.image) {
    final images = allEntries.where((e) {
      if (e.isDir) return false;
      return viewerKindOf(
            e.displayName,
            isEncryptedVideo: e.isEncrypted,
          ) ==
          ViewerKind.image;
    }).toList();
    final startIdx = images.indexWhere((e) => e.messageId == entry.messageId);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TvImageViewerScreen(
          chatId: chatId,
          images: images.isEmpty ? [entry] : images,
          initialIndex: startIdx < 0 ? 0 : startIdx,
        ),
      ),
    );
    return;
  }

  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => TvVideoPlayerScreen(
        chatId: chatId,
        entry: entry,
      ),
    ),
  );
}
