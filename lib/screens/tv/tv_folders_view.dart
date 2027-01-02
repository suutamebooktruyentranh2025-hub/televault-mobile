import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../models/vault_entry.dart';
import '../../models/vault_tree.dart';
import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../utils/cover_picker.dart';
import '../../utils/file_viewer_kind.dart';
import '../../widgets/tv/tv_focusable_card.dart';
import '../../widgets/tv/tv_media_thumbnail.dart';
import 'tv_home_view.dart';

enum _TvFolderFilter { all, folders, videos, images }

/// TV Folders view: breadcrumb path + filter chips + lazy 16:9 poster grid.
/// Strictly read-only (folders, videos, and images only).
class TvFoldersView extends StatefulWidget {
  const TvFoldersView({
    super.key,
    this.initialFolder = '/',
  });

  final String initialFolder;

  @override
  State<TvFoldersView> createState() => TvFoldersViewState();
}

class TvFoldersViewState extends State<TvFoldersView> {
  late String _currentFolder = _normalizeFolder(widget.initialFolder);
  _TvFolderFilter _filter = _TvFolderFilter.all;
  final FocusNode _firstGridItemFocusNode = FocusNode();
  int? _lastVaultChatId;
  List<VaultEntry>? _cachedEntries;
  String? _cachedFolder;
  List<String> _folders = const <String>[];
  Map<String, FolderStats> _stats = const <String, FolderStats>{};
  Map<String, FolderCoverMeta> _covers = const <String, FolderCoverMeta>{};
  Map<String, VaultEntry> _folderVideos = const <String, VaultEntry>{};
  List<VaultEntry> _mediaFiles = const <VaultEntry>[];

  @override
  void initState() {
    super.initState();
    _focusFirstGridItem();
  }

  @override
  void dispose() {
    _firstGridItemFocusNode.dispose();
    super.dispose();
  }

  void _focusFirstGridItem() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _firstGridItemFocusNode.canRequestFocus) {
        _firstGridItemFocusNode.requestFocus();
      }
    });
  }

  void _ensureCache(List<VaultEntry> entries, String folder) {
    if (identical(_cachedEntries, entries) && _cachedFolder == folder) return;
    _cachedEntries = entries;
    _cachedFolder = folder;
    final listing = listFolder(entries, folder);
    _folders = listing.folders;
    _stats = _folders.isEmpty
        ? const <String, FolderStats>{}
        : computeSubfolderStats(entries, folder);
    _covers = _folders.isEmpty
        ? const <String, FolderCoverMeta>{}
        : computeSubfolderCovers(entries, folder);
    _folderVideos = _folders.isEmpty
        ? const <String, VaultEntry>{}
        : computeSubfolderRepresentativeVideos(entries, folder);
    _mediaFiles = listing.files.where(_isMediaFile).toList();
  }

  /// Steps up to the parent folder if not already at root `'/'`.
  /// Returns `true` when the folder changed, `false` when already at `'/'`.
  bool goUpIfPossible() {
    if (_currentFolder == '/') return false;
    _goUp();
    return true;
  }

  static String _normalizeFolder(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty || trimmed == '/') return '/';
    final withLeading = trimmed.startsWith('/') ? trimmed : '/$trimmed';
    return withLeading.endsWith('/') ? withLeading : '$withLeading/';
  }

  @override
  void didUpdateWidget(covariant TvFoldersView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialFolder != widget.initialFolder) {
      _currentFolder = _normalizeFolder(widget.initialFolder);
      _filter = _TvFolderFilter.all;
      _focusFirstGridItem();
    }
  }

  bool _isMediaFile(VaultEntry e) {
    if (e.isDir) return false;
    final kind = viewerKindOf(
      e.displayName,
      isEncryptedVideo: e.isEncrypted,
    );
    return kind == ViewerKind.video || kind == ViewerKind.image;
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final tv = context.watch<TvSessionProvider>();
    final palette = TvPalette.of(context);

    if (_lastVaultChatId != tv.activeVaultChatId) {
      if (_lastVaultChatId != null && _currentFolder != '/') {
        _currentFolder = '/';
      }
      _filter = _TvFolderFilter.all;
      _lastVaultChatId = tv.activeVaultChatId;
    }

    if (tv.loadingVault) {
      return Center(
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
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            if (tv.scannedCount > 0) ...[
              const SizedBox(height: 6),
              Text(
                '${tv.scannedCount} mục đã quét',
                style: TextStyle(
                  fontSize: 15,
                  color: palette.accent,
                ),
              ),
            ],
          ],
        ),
      );
    }

    _ensureCache(tv.activeEntries, _currentFolder);
    final folders = switch (_filter) {
      _TvFolderFilter.all || _TvFolderFilter.folders => _folders,
      _TvFolderFilter.videos || _TvFolderFilter.images => const <String>[],
    };
    final mediaFiles = switch (_filter) {
      _TvFolderFilter.all => _mediaFiles,
      _TvFolderFilter.folders => const <VaultEntry>[],
      _TvFolderFilter.videos => _mediaFiles
          .where((e) =>
              viewerKindOf(e.displayName, isEncryptedVideo: e.isEncrypted) ==
              ViewerKind.video)
          .toList(),
      _TvFolderFilter.images => _mediaFiles
          .where((e) =>
              viewerKindOf(e.displayName, isEncryptedVideo: e.isEncrypted) ==
              ViewerKind.image)
          .toList(),
    };
    final total = folders.length + mediaFiles.length;

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            _currentFolder != '/' &&
            (event.logicalKey == LogicalKeyboardKey.escape ||
                event.logicalKey == LogicalKeyboardKey.goBack)) {
          _goUp();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 22, 28, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Breadcrumb + filter chips bar
            Row(
              children: [
                if (_currentFolder != '/')
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: TvFocusableCard(
                      onPressed: _goUp,
                      backgroundColor: palette.surface,
                      borderRadius: BorderRadius.circular(10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.arrow_back_rounded,
                            size: 18,
                            color: palette.text,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Lên một cấp',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: palette.text,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: Text(
                    '${tv.activeVaultTitle}  ›  $_currentFolder',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: palette.text,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  flex: 0,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _filterChip(
                          palette: palette,
                          label: settings.t('tv_filter_all'),
                          value: _TvFolderFilter.all,
                        ),
                        const SizedBox(width: 6),
                        _filterChip(
                          palette: palette,
                          label: settings.t('tv_filter_folders'),
                          value: _TvFolderFilter.folders,
                        ),
                        const SizedBox(width: 6),
                        _filterChip(
                          palette: palette,
                          label: settings.t('tv_filter_videos'),
                          value: _TvFolderFilter.videos,
                        ),
                        const SizedBox(width: 6),
                        _filterChip(
                          palette: palette,
                          label: settings.t('tv_filter_images'),
                          value: _TvFolderFilter.images,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Expanded(
              child: total == 0
                  ? Center(
                      child: Text(
                        settings.t('tv_folders_empty'),
                        style: TextStyle(
                          fontSize: 18,
                          color: palette.textMuted,
                        ),
                      ),
                    )
                  : GridView.builder(
                      key: ValueKey<String>('$_currentFolder|$_filter'),
                      padding: const EdgeInsets.all(4),
                      addAutomaticKeepAlives: false,
                      cacheExtent: 260,
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 260,
                        mainAxisSpacing: 16,
                        crossAxisSpacing: 16,
                        childAspectRatio: 1.28,
                      ),
                      itemCount: total,
                      itemBuilder: (ctx, i) {
                        if (i < folders.length) {
                          final folderName = folders[i];
                          final nextPath = '$_currentFolder$folderName/';
                          final itemCount =
                              _stats[folderName]?.totalFiles ?? 0;
                          return TvFocusableCard(
                            focusNode: i == 0 ? _firstGridItemFocusNode : null,
                            autofocus: i == 0,
                            backgroundColor: palette.surface,
                            unfocusedBorderColor: palette.border,
                            borderRadius: BorderRadius.circular(12),
                            onPressed: () {
                              setState(() {
                                _currentFolder = nextPath;
                                _filter = _TvFolderFilter.all;
                              });
                              _focusFirstGridItem();
                            },
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: TvFolderThumbnail(
                                    chatId: tv.activeVaultChatId,
                                    folderPath: nextPath,
                                    coverMeta: _covers[folderName],
                                    representativeVideo:
                                        _folderVideos[folderName],
                                    usePrecomputedVideo: true,
                                    allEntries: tv.activeEntries,
                                    coverService: tv.coverCacheService,
                                    videoThumbnailService:
                                        tv.offlineThumbnailService,
                                    borderRadius: BorderRadius.zero,
                                    iconSize: 44,
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                          );
                        }

                        final entry = mediaFiles[i - folders.length];
                        return TvFocusableCard(
                          focusNode: (folders.isEmpty && i == 0)
                              ? _firstGridItemFocusNode
                              : null,
                          autofocus: folders.isEmpty && i == 0,
                          backgroundColor: palette.surface,
                          unfocusedBorderColor: palette.border,
                          borderRadius: BorderRadius.circular(12),
                          onPressed: () {
                            final chatId = tv.activeVaultChatId;
                            if (chatId == null) return;
                            openTvMediaEntry(
                              context,
                              chatId: chatId,
                              entry: entry,
                              allEntries: mediaFiles,
                            );
                          },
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
                                  iconSize: 42,
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(10),
                                child: Text(
                                  entry.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: palette.text,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterChip({
    required TvPalette palette,
    required String label,
    required _TvFolderFilter value,
  }) {
    final active = _filter == value;
    return TvFocusableCard(
      scaleOnFocus: 1.03,
      backgroundColor: active ? palette.pillActiveBg : palette.pillBg,
      borderRadius: BorderRadius.circular(999),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      onPressed: () => setState(() => _filter = value),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          color: active ? palette.pillActiveText : palette.text,
        ),
      ),
    );
  }

  void _goUp() {
    if (_currentFolder == '/') return;
    final trimmed = _currentFolder.substring(0, _currentFolder.length - 1);
    final idx = trimmed.lastIndexOf('/');
    setState(() {
      _currentFolder = idx <= 0 ? '/' : trimmed.substring(0, idx + 1);
      _filter = _TvFolderFilter.all;
    });
    _focusFirstGridItem();
  }
}
