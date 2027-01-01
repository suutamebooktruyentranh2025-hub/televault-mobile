import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/offline_file_record.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/utils/file_viewer_kind.dart';
import 'package:televault/utils/video_subtitle_discovery.dart';

VaultEntry _entry({
  required int id,
  required String path,
  int size = 1024,
  String? localPath,
  VaultEncryptionMeta? enc,
}) {
  return VaultEntry(
    messageId: id,
    path: path,
    size: size,
    sha256: '',
    mtime: DateTime.utc(2026, 1, 1),
    localPath: localPath,
    enc: enc,
  );
}

OfflineFileRecord _offline({
  required int messageId,
  required String vaultPath,
  required String offlinePath,
  bool isEncrypted = false,
}) {
  return OfflineFileRecord(
    chatId: 100,
    messageId: messageId,
    vaultTitle: 'Movies',
    vaultPath: vaultPath,
    displayName: vaultPath.split('/').last,
    offlinePath: offlinePath,
    size: 1024,
    sha256: '',
    kind: ViewerKind.other,
    isEncrypted: isEncrypted,
    downloadedAt: DateTime.utc(2026, 1, 1),
  );
}

void main() {
  group('isSubtitleFileName', () {
    test('recognizes supported plain and tvenc subtitle extensions', () {
      expect(isSubtitleFileName('movie.srt'), isTrue);
      expect(isSubtitleFileName('movie.VTT'), isTrue);
      expect(isSubtitleFileName('movie.ass'), isTrue);
      expect(isSubtitleFileName('movie.ssa'), isTrue);
      expect(isSubtitleFileName('movie.sub'), isTrue);
      expect(isSubtitleFileName('movie.vi.srt.tvenc'), isTrue);
      expect(isSubtitleFileName('movie.MP4'), isFalse);
      expect(isSubtitleFileName('notes.txt'), isFalse);
      expect(isSubtitleFileName('noext'), isFalse);
      expect(isSubtitleFileName('.srt'), isFalse);
    });
  });

  group('discoverExternalSubtitles', () {
    test('matches exact and language-suffixed siblings and prioritizes preferredLanguage', () {
      final video = _entry(id: 1, path: '/Movies/Inception.mp4');
      final entries = [
        video,
        _entry(id: 2, path: '/Movies/Inception.en.ass'),
        _entry(id: 3, path: '/Movies/Inception.vietsub.srt'),
        _entry(id: 4, path: '/Movies/Inception.srt'),
        _entry(id: 5, path: '/Movies/UnrelatedNotes.txt'),
      ];

      final found = discoverExternalSubtitles(
        videoEntry: video,
        vaultEntries: entries,
        preferredLanguage: 'vi',
      );

      expect(found.map((c) => c.messageId).toList(), [3, 4, 2]);
      expect(found[0].matchKind, ExternalSubtitleMatchKind.languageSuffix);
      expect(found[0].languageCode, 'vi');
      expect(found[0].label, 'VI · SRT');
      expect(found[0].shouldAutoSelect, isTrue);

      expect(found[1].matchKind, ExternalSubtitleMatchKind.exact);
      expect(found[1].languageCode, isNull);
      expect(found[1].label, 'Inception.srt');

      expect(found[2].languageCode, 'en');
      expect(found[2].label, 'EN · ASS');
    });

    test('scans Subs/ and Subs/<videoStem>/ subfolders', () {
      final video = _entry(id: 1, path: '/Movies/Dune.mkv');
      final entries = [
        video,
        _entry(id: 2, path: '/Movies/Subs/Dune.en.srt'),
        _entry(id: 3, path: '/Movies/Subtitles/Dune/Vietnamese.srt'),
        _entry(id: 4, path: '/Movies/Subtitles/Dune/English.vtt'),
      ];

      final found = discoverExternalSubtitles(
        videoEntry: video,
        vaultEntries: entries,
        preferredLanguage: 'vi',
      );

      expect(found.map((c) => c.messageId).toList(), [3, 2, 4]);
      expect(found[0].languageCode, 'vi');
      expect(found[0].matchKind, ExternalSubtitleMatchKind.languageSuffix);
      expect(found[1].languageCode, 'en');
      expect(found[2].languageCode, 'en');
    });

    test('excludes subtitles matching other videos in multi-episode folder', () {
      final ep1 = _entry(id: 1, path: '/Anime/Ep01.mkv');
      final ep2 = _entry(id: 2, path: '/Anime/Ep02.mkv');
      final entries = [
        ep1,
        ep2,
        _entry(id: 3, path: '/Anime/Ep01.vi.srt'),
        _entry(id: 4, path: '/Anime/Ep02.vi.srt'),
        _entry(id: 5, path: '/Anime/generic_commentary.srt'),
      ];

      final found = discoverExternalSubtitles(
        videoEntry: ep1,
        vaultEntries: entries,
        preferredLanguage: 'vi',
      );

      expect(found.map((c) => c.messageId).toList(), [3, 5]);
      expect(found[0].shouldAutoSelect, isTrue);
      expect(found[1].matchKind, ExternalSubtitleMatchKind.folderOther);
      expect(found[1].shouldAutoSelect, isFalse);
    });

    test('merges offline records and prefers offlinePath as localPath', () {
      final video = _entry(id: 1, path: '/Movies/Clip.mp4');
      final entries = [
        video,
        _entry(
          id: 2,
          path: '/Movies/Clip.vi.srt.tvenc',
          enc: const VaultEncryptionMeta(origExt: 'srt'),
        ),
      ];
      final offlineRecords = [
        _offline(
          messageId: 2,
          vaultPath: '/Movies/Clip.vi.srt.tvenc',
          offlinePath: '/offline/2_Clip.vi.srt.tvenc',
          isEncrypted: true,
        ),
        _offline(
          messageId: 3,
          vaultPath: '/Movies/Clip.en.vtt',
          offlinePath: '/offline/3_Clip.en.vtt',
        ),
      ];

      final found = discoverExternalSubtitles(
        videoEntry: video,
        vaultEntries: entries,
        offlineRecords: offlineRecords,
        preferredLanguage: 'vi',
      );

      expect(found.map((c) => c.messageId).toList(), [2, 3]);
      expect(found[0].isEncrypted, isTrue);
      expect(found[0].displayName, 'Clip.vi.srt');
      expect(found[0].localPath, '/offline/2_Clip.vi.srt.tvenc');
      expect(found[1].localPath, '/offline/3_Clip.en.vtt');
    });

    test('disambiguates duplicate labels with displayName', () {
      final video = _entry(id: 1, path: '/Movies/Film.mp4');
      final entries = [
        video,
        _entry(id: 2, path: '/Movies/Film.vi.srt'),
        _entry(id: 3, path: '/Movies/Film.vie.srt'),
      ];

      final found = discoverExternalSubtitles(
        videoEntry: video,
        vaultEntries: entries,
        preferredLanguage: 'vi',
      );

      expect(found.length, 2);
      expect(found[0].label, 'Film.vi.srt');
      expect(found[1].label, 'Film.vie.srt');
    });

    test('handles NFD vs NFC Vietnamese paths cleanly', () {
      // 'Phim Mới' in NFD vs NFC
      final nfdPath = '/Phim Mo\u031B\u0301i/Ta\u0323\u0302p 1.mp4';
      final nfcSub = '/Phim Mới/Tập 1.vi.srt';
      final video = _entry(id: 1, path: nfdPath);
      final found = discoverExternalSubtitles(
        videoEntry: video,
        vaultEntries: [video, _entry(id: 2, path: nfcSub)],
        preferredLanguage: 'vi',
      );

      expect(found.length, 1);
      expect(found.first.matchKind, ExternalSubtitleMatchKind.languageSuffix);
      expect(found.first.languageCode, 'vi');
    });
  });
}
