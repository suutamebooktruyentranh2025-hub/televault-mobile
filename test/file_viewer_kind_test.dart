import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/offline_file_record.dart';
import 'package:televault/models/reading_progress.dart';
import 'package:televault/utils/file_viewer_kind.dart';

void main() {
  test('stream only video containers and encrypted video, preserve audio downloads', () {
    for (final ext in ['MP4','mov','mkv','webm','avi','tvenc']) {
      expect(isStreamableVideo('clip.$ext'), isTrue);
    }
    for (final name in ['song.mp3','song.m4a','sample.flac','track.ogg','file.pdf','mp4']) {
      expect(isStreamableVideo(name), isFalse);
    }
  });

  group('viewerKindOf', () {
    test('classifies cbz, mobi/azw3/epub, video, encrypted tvenc, pdf, image, text', () {
      expect(viewerKindOf('Vol_01.CBZ'), ViewerKind.comic);
      expect(viewerKindOf('Dune.mobi'), ViewerKind.ebook);
      expect(viewerKindOf('Book.azw'), ViewerKind.ebook);
      expect(viewerKindOf('Book.azw3'), ViewerKind.ebook);
      expect(viewerKindOf('Novel.epub'), ViewerKind.ebook);
      expect(viewerKindOf('clip.mkv'), ViewerKind.video);
      expect(viewerKindOf('clip.mp4'), ViewerKind.video);
      expect(viewerKindOf('clip.mov'), ViewerKind.video);
      expect(viewerKindOf('clip.webm'), ViewerKind.video);
      expect(viewerKindOf('clip.avi'), ViewerKind.video);
      expect(viewerKindOf('song.mp3'), ViewerKind.video);
      expect(viewerKindOf('song.m4a'), ViewerKind.video);
      expect(viewerKindOf('song.flac'), ViewerKind.video);
      expect(viewerKindOf('song.ogg'), ViewerKind.video);
      expect(viewerKindOf('clip.mp4.tvenc', isEncryptedVideo: true), ViewerKind.video);
      expect(viewerKindOf('secret.tvenc'), ViewerKind.video);
      expect(viewerKindOf('doc.pdf'), ViewerKind.pdf);
      expect(viewerKindOf('cover.JPG'), ViewerKind.image);
      expect(viewerKindOf('cover.jpeg'), ViewerKind.image);
      expect(viewerKindOf('cover.png'), ViewerKind.image);
      expect(viewerKindOf('cover.webp'), ViewerKind.image);
      expect(viewerKindOf('anim.gif'), ViewerKind.image);
      expect(viewerKindOf('raw.bmp'), ViewerKind.image);
      expect(viewerKindOf('readme.txt'), ViewerKind.text);
      expect(viewerKindOf('readme.text'), ViewerKind.text);
      expect(viewerKindOf('app.log'), ViewerKind.text);
      expect(viewerKindOf('notes.md'), ViewerKind.text);
      expect(viewerKindOf('data.csv'), ViewerKind.text);
      expect(viewerKindOf('config.json'), ViewerKind.text);
      expect(viewerKindOf('archive.cbr'), ViewerKind.other);
      expect(viewerKindOf('no_extension'), ViewerKind.other);
    });

    test('handles nested paths and encrypted flag override', () {
      expect(viewerKindOf('/vault/comics/Ch01.cbz'), ViewerKind.comic);
      expect(viewerKindOf('opaque.bin', isEncryptedVideo: true), ViewerKind.video);
    });
  });

  group('filterCategoryOf', () {
    test('maps ViewerKind to OfflineFilterCategory', () {
      expect(filterCategoryOf(ViewerKind.video), OfflineFilterCategory.video);
      expect(filterCategoryOf(ViewerKind.comic), OfflineFilterCategory.comic);
      expect(filterCategoryOf(ViewerKind.ebook), OfflineFilterCategory.ebook);
      expect(filterCategoryOf(ViewerKind.pdf), OfflineFilterCategory.other);
      expect(filterCategoryOf(ViewerKind.image), OfflineFilterCategory.other);
      expect(filterCategoryOf(ViewerKind.text), OfflineFilterCategory.other);
      expect(filterCategoryOf(ViewerKind.other), OfflineFilterCategory.other);
    });
  });

  group('ReadingProgress & formatting', () {
    test('computes clamped progressFraction for page/chapter and video types', () {
      final comic = ReadingProgress.compute(
        chatId: -1001,
        messageId: 42,
        kind: ViewerKind.comic,
        positionInt: 41, // 0-based page 42
        totalInt: 186,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(comic.progressFraction, closeTo(42 / 186, 0.001));

      final ebook = ReadingProgress.compute(
        chatId: -1001,
        messageId: 43,
        kind: ViewerKind.ebook,
        positionInt: 6, // 0-based chapter 7
        secondaryInt: 15,
        totalInt: 12,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(ebook.progressFraction, closeTo(7 / 12, 0.001));
      expect(ebook.secondaryInt, 15);

      final video = ReadingProgress.compute(
        chatId: -1001,
        messageId: 44,
        kind: ViewerKind.video,
        positionInt: 90000,
        totalInt: 180000,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(video.progressFraction, closeTo(0.5, 0.001));

      final zeroTotal = ReadingProgress.compute(
        chatId: -1001,
        messageId: 45,
        kind: ViewerKind.pdf,
        positionInt: 3,
        totalInt: 0,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(zeroTotal.progressFraction, 0.0);

      final overflow = ReadingProgress.compute(
        chatId: -1001,
        messageId: 46,
        kind: ViewerKind.comic,
        positionInt: 500,
        totalInt: 100,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(overflow.progressFraction, 1.0);
    });

    test('formats reading progress summary for comic, pdf, ebook, video, and null', () {
      String fakeT(String key, [Map<String, String> params = const {}]) {
        if (params.isEmpty) return key;
        final ordered = params.entries.map((e) => '${e.key}=${e.value}').join(',');
        return '$key($ordered)';
      }

      expect(formatReadingProgressSummary(ViewerKind.comic, null, fakeT), 'reading_progress_not_started');

      final comic = ReadingProgress.compute(
        chatId: 1,
        messageId: 1,
        kind: ViewerKind.comic,
        positionInt: 41,
        totalInt: 186,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(
        formatReadingProgressSummary(ViewerKind.comic, comic, fakeT),
        'reading_progress_page(current=42,total=186)',
      );

      final ebook = ReadingProgress.compute(
        chatId: 1,
        messageId: 2,
        kind: ViewerKind.ebook,
        positionInt: 6,
        totalInt: 12,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(
        formatReadingProgressSummary(ViewerKind.ebook, ebook, fakeT),
        'reading_progress_chapter(current=7,total=12,percent=58)',
      );

      final video = ReadingProgress.compute(
        chatId: 1,
        messageId: 3,
        kind: ViewerKind.video,
        positionInt: (18 * 60 + 24) * 1000,
        totalInt: (45 * 60 + 10) * 1000,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(
        formatReadingProgressSummary(ViewerKind.video, video, fakeT),
        'reading_progress_video(position=18:24,duration=45:10)',
      );

      final longVideo = ReadingProgress.compute(
        chatId: 1,
        messageId: 4,
        kind: ViewerKind.video,
        positionInt: (3600 + 5 * 60 + 9) * 1000,
        totalInt: (2 * 3600 + 10 * 60 + 2) * 1000,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      expect(
        formatReadingProgressSummary(ViewerKind.video, longVideo, fakeT),
        'reading_progress_video(position=1:05:09,duration=2:10:02)',
      );
    });
  });

  group('ReaderPreferences & OfflineFileRecord', () {
    test('stores defaults and round-trips serialization', () {
      const prefs = ReaderPreferences();
      expect(prefs.fontSize, 16.0);
      expect(prefs.theme, ReaderSurfaceTheme.system);

      final updated = prefs.copyWith(fontSize: 20.0, theme: ReaderSurfaceTheme.sepia);
      expect(updated.fontSize, 20.0);
      expect(updated.theme, ReaderSurfaceTheme.sepia);

      final now = DateTime.utc(2026, 12, 29, 8, 30);
      final record = OfflineFileRecord(
        chatId: -100123,
        messageId: 99,
        vaultTitle: 'My Vault',
        vaultPath: '/Comics/Vol_01.cbz',
        displayName: 'Vol_01.cbz',
        offlinePath: '/tmp/offline/-100123/99_Vol_01.cbz',
        size: 102400,
        sha256: 'abc123',
        kind: ViewerKind.comic,
        isEncrypted: false,
        downloadedAt: now,
      );
      final restored = OfflineFileRecord.fromMap(record.toMap());
      expect(restored, record);

      final joined = OfflineFileWithProgress(file: record);
      expect(joined.file, record);
      expect(joined.progress, isNull);
    });
  });
}
