import '../models/reading_progress.dart';

/// Supported in-app viewer/reader classifications for vault & offline files.
enum ViewerKind { comic, ebook, video, pdf, image, text, other }

/// Filter buckets shown in the Offline Downloads manager dropdown.
enum OfflineFilterCategory { all, video, comic, ebook, other }

const _ebookExtensions = {'mobi', 'azw', 'azw3', 'epub'};
const _videoExtensions = {
  'mp4',
  'mkv',
  'mov',
  'webm',
  'avi',
};
const _audioExtensions = {
  'mp3',
  'm4a',
  'flac',
  'ogg',
};
const _imageExtensions = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'};
const _textExtensions = {'txt', 'text', 'log', 'md', 'csv', 'json'};

bool isStreamableVideo(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return false;
  final ext = name.substring(dot + 1).toLowerCase();
  return ext == 'tvenc' || _videoExtensions.contains(ext);
}

/// Classifies a file name (or path) into its [ViewerKind].
///
/// Files flagged with [isEncryptedVideo] or carrying a `.tvenc` suffix are
/// always classified as [ViewerKind.video].
ViewerKind viewerKindOf(String fileName, {bool isEncryptedVideo = false}) {
  final baseName = fileName.split(RegExp(r'[/\\]')).last.trim().toLowerCase();
  if (isEncryptedVideo || baseName.endsWith('.tvenc')) {
    return ViewerKind.video;
  }

  final dot = baseName.lastIndexOf('.');
  if (dot < 0 || dot == baseName.length - 1) {
    return ViewerKind.other;
  }

  final ext = baseName.substring(dot + 1);
  if (ext == 'cbz') return ViewerKind.comic;
  if (_ebookExtensions.contains(ext)) return ViewerKind.ebook;
  if (_videoExtensions.contains(ext) || _audioExtensions.contains(ext)) {
    return ViewerKind.video;
  }
  if (ext == 'pdf') return ViewerKind.pdf;
  if (_imageExtensions.contains(ext)) return ViewerKind.image;
  if (_textExtensions.contains(ext)) return ViewerKind.text;
  return ViewerKind.other;
}

/// Parses a persisted [ViewerKind] enum name, defaulting to [ViewerKind.other].
ViewerKind parseViewerKind(String? raw) {
  if (raw == null || raw.isEmpty) return ViewerKind.other;
  for (final kind in ViewerKind.values) {
    if (kind.name == raw) return kind;
  }
  return ViewerKind.other;
}

/// Maps a [ViewerKind] to its [OfflineFilterCategory] bucket.
OfflineFilterCategory filterCategoryOf(ViewerKind kind) => switch (kind) {
  ViewerKind.video => OfflineFilterCategory.video,
  ViewerKind.comic => OfflineFilterCategory.comic,
  ViewerKind.ebook => OfflineFilterCategory.ebook,
  ViewerKind.pdf ||
  ViewerKind.image ||
  ViewerKind.text ||
  ViewerKind.other => OfflineFilterCategory.other,
};

String _formatMediaDuration(int ms) {
  final totalSeconds = (ms ~/ 1000).clamp(0, 1 << 30);
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}

/// Formats a localized summary label for a file's reading or playback progress.
String formatReadingProgressSummary(
  ViewerKind kind,
  ReadingProgress? p,
  String Function(String, [Map<String, String>]) t,
) {
  if (p == null) {
    return t('reading_progress_not_started');
  }

  switch (kind) {
    case ViewerKind.comic:
    case ViewerKind.pdf:
      final currentPage = p.totalInt > 0
          ? (p.positionInt + 1).clamp(1, p.totalInt)
          : p.positionInt + 1;
      if (p.totalInt > 0) {
        return t('reading_progress_page', {
          'current': '$currentPage',
          'total': '${p.totalInt}',
        });
      }
      return t('reading_progress_page_only', {'current': '$currentPage'});

    case ViewerKind.ebook:
      final percent = (p.progressFraction.clamp(0.0, 1.0) * 100).round();
      if (p.totalInt > 0) {
        final currentChapter = (p.positionInt + 1).clamp(1, p.totalInt);
        return t('reading_progress_chapter', {
          'current': '$currentChapter',
          'total': '${p.totalInt}',
          'percent': '$percent',
        });
      }
      return t('reading_progress_percent', {'percent': '$percent'});

    case ViewerKind.video:
      if (p.totalInt > 0) {
        return t('reading_progress_video', {
          'position': _formatMediaDuration(p.positionInt),
          'duration': _formatMediaDuration(p.totalInt),
        });
      }
      if (p.positionInt > 0) {
        return _formatMediaDuration(p.positionInt);
      }
      return t('reading_progress_not_started');

    case ViewerKind.image:
    case ViewerKind.text:
    case ViewerKind.other:
      if (p.progressFraction > 0) {
        final percent = (p.progressFraction.clamp(0.0, 1.0) * 100).round();
        return t('reading_progress_percent', {'percent': '$percent'});
      }
      return t('reading_progress_not_started');
  }
}
