import 'package:flutter/material.dart';

import '../../models/vault_entry.dart';
import '../../models/vault_tree.dart';
import '../../services/cover_cache_service.dart';
import '../../services/offline_thumbnail_service.dart';
import '../../utils/cover_picker.dart';
import '../../utils/file_viewer_kind.dart';
import '../../utils/trash.dart';
import '../../utils/version_archive.dart';
import '../vault_cover_thumbnail.dart';
import '../vault_video_thumbnail.dart';
import 'tv_focusable_card.dart';

/// Picks a deterministic representative streamable (non-encrypted) video inside
/// [folderPath] to serve as a folder thumbnail when no image cover exists.
///
/// Direct children are preferred over nested descendants; ties break by path.
VaultEntry? pickRepresentativeVideoForFolder(
  List<VaultEntry> allEntries,
  String folderPath,
) {
  if (allEntries.isEmpty || folderPath.isEmpty) return null;
  final normFolder = canonicalVaultPath(folderPath);

  VaultEntry? bestDirect;
  VaultEntry? bestNested;

  for (final e in allEntries) {
    if (e.isDir ||
        e.isEncrypted ||
        isInTrash(e.path) ||
        isArchivedVersionPath(e.path)) {
      continue;
    }
    if (!e.path.startsWith(normFolder) || e.path == normFolder) continue;
    if (!isStreamableVideo(e.name)) continue;

    final relative = e.path.substring(normFolder.length);
    if (!relative.contains('/')) {
      if (bestDirect == null || e.path.compareTo(bestDirect.path) < 0) {
        bestDirect = e;
      }
    } else {
      if (bestNested == null || e.path.compareTo(bestNested.path) < 0) {
        bestNested = e;
      }
    }
  }

  return bestDirect ?? bestNested;
}

/// Computes representative streamable (non-encrypted) videos for every direct
/// subfolder of [currentFolder] in a single O(N) pass over [allEntries].
///
/// Direct children of each subfolder are preferred over nested descendants;
/// ties break deterministically by `path`.
Map<String, VaultEntry> computeSubfolderRepresentativeVideos(
  List<VaultEntry> allEntries,
  String currentFolder,
) {
  final normCurrent = canonicalVaultPath(currentFolder);
  final direct = <String, VaultEntry>{};
  final nested = <String, VaultEntry>{};

  for (final e in allEntries) {
    if (e.isDir ||
        e.isEncrypted ||
        isInTrash(e.path) ||
        isArchivedVersionPath(e.path)) {
      continue;
    }
    if (!e.path.startsWith(normCurrent) || e.path == normCurrent) continue;
    final rest = e.path.substring(normCurrent.length);
    final slash = rest.indexOf('/');
    if (slash <= 0) continue;
    if (!isStreamableVideo(e.name)) continue;

    final subName = rest.substring(0, slash);
    final inside = rest.substring(slash + 1);
    if (!inside.contains('/')) {
      final prev = direct[subName];
      if (prev == null || e.path.compareTo(prev.path) < 0) {
        direct[subName] = e;
      }
    } else if (!direct.containsKey(subName)) {
      final prev = nested[subName];
      if (prev == null || e.path.compareTo(prev.path) < 0) {
        nested[subName] = e;
      }
    }
  }

  final result = <String, VaultEntry>{};
  result.addAll(nested);
  result.addAll(direct);
  return result;
}

/// Renders a thumbnail for a folder card on Android TV.
///
/// Resolution priority:
/// 1. Image cover from [coverMeta] via [VaultCoverThumbnail].
/// 2. Representative streamable video inside [folderPath] via [VaultVideoThumbnail].
/// 3. Gradient + folder icon placeholder.
class TvFolderThumbnail extends StatelessWidget {
  const TvFolderThumbnail({
    super.key,
    required this.chatId,
    required this.folderPath,
    required this.allEntries,
    this.coverMeta,
    this.representativeVideo,
    this.usePrecomputedVideo = false,
    this.coverService,
    this.videoThumbnailService,
    this.borderRadius = const BorderRadius.vertical(top: Radius.circular(10)),
    this.iconSize = 44,
    this.showFolderBadge = true,
  });

  final int? chatId;
  final String folderPath;
  final FolderCoverMeta? coverMeta;
  final List<VaultEntry> allEntries;
  final VaultEntry? representativeVideo;
  final bool usePrecomputedVideo;
  final CoverCacheService? coverService;
  final OfflineThumbnailService? videoThumbnailService;
  final BorderRadius borderRadius;
  final double iconSize;
  final bool showFolderBadge;

  @override
  Widget build(BuildContext context) {
    final placeholder = DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Color(0xFF1D3557),
            Color(0xFF122338),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.folder_rounded,
          size: iconSize,
          color: TvThemeColors.primaryCta,
        ),
      ),
    );

    final id = chatId;
    Widget content = placeholder;
    var hasThumbnailCandidate = false;

    if (id != null && coverMeta != null && coverMeta!.hasCover) {
      hasThumbnailCandidate = true;
      content = VaultCoverThumbnail(
        chatId: id,
        messageId: coverMeta!.coverMessageId!,
        initialLocalPath: coverMeta!.coverLocalPath,
        coverService: coverService,
        placeholder: placeholder,
      );
    } else if (id != null) {
      final video = usePrecomputedVideo
          ? representativeVideo
          : pickRepresentativeVideoForFolder(allEntries, folderPath);
      if (video != null) {
        hasThumbnailCandidate = true;
        content = VaultVideoThumbnail(
          chatId: id,
          entry: video,
          service: videoThumbnailService,
          placeholder: placeholder,
        );
      }
    }

    return ClipRRect(
      borderRadius: borderRadius,
      child: Stack(
        fit: StackFit.expand,
        children: [
          content,
          if (hasThumbnailCandidate && showFolderBadge)
            Positioned(
              top: 8,
              left: 8,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Icon(
                  Icons.folder_rounded,
                  size: 14,
                  color: TvThemeColors.primaryCta,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Renders a thumbnail for a media file entry (image or video) on Android TV.
class TvMediaEntryThumbnail extends StatelessWidget {
  const TvMediaEntryThumbnail({
    super.key,
    required this.chatId,
    required this.entry,
    this.coverService,
    this.videoThumbnailService,
    this.borderRadius = const BorderRadius.vertical(top: Radius.circular(10)),
    this.iconSize = 44,
    this.showVideoBadge = true,
  });

  final int? chatId;
  final VaultEntry entry;
  final CoverCacheService? coverService;
  final OfflineThumbnailService? videoThumbnailService;
  final BorderRadius borderRadius;
  final double iconSize;
  final bool showVideoBadge;

  @override
  Widget build(BuildContext context) {
    final kind = viewerKindOf(
      entry.displayName,
      isEncryptedVideo: entry.isEncrypted,
    );
    final isImg = kind == ViewerKind.image;

    final placeholder = DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Color(0xFF1B2B40),
            Color(0xFF0E1826),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          isImg ? Icons.image_outlined : Icons.play_circle_outline_rounded,
          size: iconSize,
          color: TvThemeColors.activePillText,
        ),
      ),
    );

    final id = chatId;
    Widget content = placeholder;
    if (id != null) {
      content = isImg
          ? VaultCoverThumbnail(
              chatId: id,
              messageId: entry.messageId,
              initialLocalPath: entry.localPath,
              coverService: coverService,
              placeholder: placeholder,
            )
          : VaultVideoThumbnail(
              chatId: id,
              entry: entry,
              service: videoThumbnailService,
              placeholder: placeholder,
            );
    }

    return ClipRRect(
      borderRadius: borderRadius,
      child: Stack(
        fit: StackFit.expand,
        children: [
          content,
          if (!isImg && showVideoBadge)
            Positioned(
              right: 8,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  size: 16,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
