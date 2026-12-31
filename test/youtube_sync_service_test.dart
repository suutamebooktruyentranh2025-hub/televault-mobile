import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/youtube_sync_models.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/services/vault_service.dart';
import 'package:televault/services/youtube/media_muxer_platform.dart';
import 'package:televault/services/youtube/youtube_engine.dart';
import 'package:televault/services/youtube/youtube_sync_service.dart';

import 'helpers/scripted_td.dart';
import 'helpers/test_db.dart';

class _FakeEngine implements YoutubeDownloaderEngine {
  List<YoutubeVideoItem> videos;
  final Set<String> failVideoIds;
  int resolveCalls = 0;

  _FakeEngine(this.videos, {this.failVideoIds = const {}});

  @override
  ParsedYoutubeUrl parseUrl(String rawUrl) => parseYoutubeUrl(rawUrl);

  @override
  Future<YoutubeSourceInfo> inspectUrl(String rawUrl) async => YoutubeSourceInfo(
        kind: YoutubeUrlKind.playlist,
        playlistId: 'PL1',
        title: 'Test Playlist',
        videoCount: videos.length,
        videos: videos,
      );

  @override
  Future<List<YoutubeVideoItem>> fetchPlaylistVideos(String playlistId) async =>
      videos;

  @override
  Future<YoutubeDownloadPlan> resolveDownloadPlan(
    String videoId, {
    required int preferredHeight,
  }) async {
    resolveCalls++;
    if (failVideoIds.contains(videoId)) {
      throw StateError('Video unavailable');
    }
    return YoutubeDownloadPlan(
      videoStream: YoutubeStreamRef(
        url: Uri.parse('https://example.com/$videoId/v'),
        sizeBytes: 100,
        isMuxed: false,
        qualityLabel: '${preferredHeight}p',
        containerName: 'mp4',
        codec: 'avc1',
        videoHeight: preferredHeight,
      ),
      audioStream: YoutubeStreamRef(
        url: Uri.parse('https://example.com/$videoId/a'),
        sizeBytes: 40,
        isMuxed: false,
        qualityLabel: '128kbps',
        containerName: 'mp4',
        codec: 'mp4a',
      ),
      isMuxedFallback: false,
    );
  }

  @override
  Future<void> downloadStreamToFile(
    YoutubeStreamRef ref,
    File dest, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) throw const YoutubeCancelledException();
    await dest.parent.create(recursive: true);
    await dest.writeAsBytes(List<int>.filled(ref.sizeBytes, 1));
    onProgress?.call(ref.sizeBytes, ref.sizeBytes);
  }

  @override
  void dispose() {}
}

class _FakeMuxer implements MediaMuxer {
  int calls = 0;

  @override
  Future<void> muxMp4({
    required String videoPath,
    required String audioPath,
    required String outputPath,
  }) async {
    calls++;
    await File(outputPath).writeAsBytes([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]);
  }
}

void main() {
  setUpAll(sqfliteFfiInit);

  test('incremental sync creates folder path, skips synced videos, and cleans staging', () async {
    final tempDir = Directory.systemTemp.createTempSync('yt_sync_test_');
    final stagingDir = Directory(p.join(tempDir.path, 'youtube_staging'))..createSync();
    final orphan = Directory(p.join(stagingDir.path, 'stale_vid'))..createSync();
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final dbPath = nextTestDbPath();
    final db = await IndexDb.open(databaseFactoryFfi, dbPath);
    addTearDown(() async {
      await db.close();
      await deleteTestDb(dbPath);
    });

    final td = ScriptedTd();
    var msgId = 100;
    td.onSend = (req) async {
      if (req['@type'] == 'sendMessage') {
        return {'id': msgId++, 'chat_id': -100};
      }
      return {'@type': 'ok'};
    };
    final vault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero),
      chatId: -100,
    );
    final engine = _FakeEngine(const [
      YoutubeVideoItem(videoId: 'vid001', title: 'Episode 1'),
      YoutubeVideoItem(videoId: 'vid002', title: 'Episode 2'),
    ]);
    final muxer = _FakeMuxer();
    final service = YoutubeSyncService(
      accountDb: db,
      engine: engine,
      muxer: muxer,
      stagingRootProvider: () async => stagingDir,
      resolveVault: (_) async => vault,
    );
    addTearDown(service.dispose);

    await service.init();
    expect(orphan.existsSync(), isFalse);

    await service.savePlaylist(YoutubePlaylistRecord(
      playlistId: 'PL1',
      url: 'https://www.youtube.com/playlist?list=PL1',
      title: 'My Series',
      destFolder: '/YouTube/My Series/',
      targetChatId: -100,
      createdAt: DateTime.utc(2026, 12, 31),
    ));

    await service.syncPlaylist('PL1');
    expect(muxer.calls, 2);
    expect(await db.getSyncedYoutubeVideoIds('PL1'), {'vid001', 'vid002'});
    expect(stagingDir.listSync(), isEmpty);
    final uploadedEntries = await db.getAll();
    expect(
      uploadedEntries.map((e) => e.path).toSet(),
      {
        '/YouTube/My Series/Episode 1 [vid001].mp4',
        '/YouTube/My Series/Episode 2 [vid002].mp4',
      },
    );

    // Re-syncing skips both already-synced videos.
    await service.syncPlaylist('PL1');
    expect(muxer.calls, 2);
    expect(engine.resolveCalls, 2);
  });

  test('records failed video, supports retryFailedOnly, and encrypts only when opted in', () async {
    final tempDir = Directory.systemTemp.createTempSync('yt_sync_enc_test_');
    final stagingDir = Directory(p.join(tempDir.path, 'youtube_staging'))..createSync();
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final dbPath = nextTestDbPath();
    final db = await IndexDb.open(databaseFactoryFfi, dbPath);
    addTearDown(() async {
      await db.close();
      await deleteTestDb(dbPath);
    });

    final td = ScriptedTd();
    var msgId = 200;
    td.onSend = (req) async {
      if (req['@type'] == 'sendMessage') {
        return {'id': msgId++, 'chat_id': -100};
      }
      return {'@type': 'ok'};
    };
    final vault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero),
      chatId: -100,
    );
    final secret = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
    final engine = _FakeEngine(
      const [YoutubeVideoItem(videoId: 'vidBad', title: 'Retry Me')],
      failVideoIds: {'vidBad'},
    );
    final service = YoutubeSyncService(
      accountDb: db,
      engine: engine,
      muxer: _FakeMuxer(),
      stagingRootProvider: () async => stagingDir,
      resolveVault: (_) async => vault,
      resolveMasterSecret: (_) async => secret,
    );
    addTearDown(service.dispose);

    await service.savePlaylist(YoutubePlaylistRecord(
      playlistId: 'PL2',
      url: 'https://www.youtube.com/playlist?list=PL2',
      title: 'Private List',
      destFolder: '/YouTube/Private List/',
      targetChatId: -100,
      encryptEnabled: true,
      createdAt: DateTime.utc(2026, 12, 31),
    ));

    await service.syncPlaylist('PL2');
    expect((await db.countYoutubeSyncedVideos('PL2')).failed, 1);
    expect(secret.every((b) => b == 0), isTrue);

    // Clear failure and retry with a fresh secret.
    engine.failVideoIds.clear();
    final secret2 = Uint8List.fromList(List<int>.generate(32, (i) => i + 2));
    final service2 = YoutubeSyncService(
      accountDb: db,
      engine: engine,
      muxer: _FakeMuxer(),
      stagingRootProvider: () async => stagingDir,
      resolveVault: (_) async => vault,
      resolveMasterSecret: (_) async => secret2,
    );
    addTearDown(service2.dispose);
    await service2.syncPlaylist('PL2', retryFailedOnly: true);
    expect((await db.countYoutubeSyncedVideos('PL2')).synced, 1);
    expect((await db.getAll()).single.path, endsWith('.tvenc'));
    expect(secret2.every((b) => b == 0), isTrue);
  });

  test('weighted overallFraction, overallPercent, and clearBytes behave accurately', () {
    const queued = YoutubeActiveVideoProgress(
      videoId: 'v1',
      title: 'Queued',
      stage: YoutubeVideoStage.queued,
    );
    expect(queued.overallFraction, 0.0);

    final downloading = queued.copyWith(
      stage: YoutubeVideoStage.downloading,
      fraction: 0.5,
      bytesDone: 50,
      bytesTotal: 100,
    );
    expect(downloading.stagePercent, 50);
    expect(downloading.overallFraction, closeTo(0.225, 0.0001));
    expect(downloading.bytesDone, 50);
    expect(downloading.bytesTotal, 100);

    final muxing = downloading.copyWith(
      stage: YoutubeVideoStage.muxing,
      fraction: 0,
      clearBytes: true,
    );
    expect(muxing.overallFraction, closeTo(0.50, 0.0001));
    expect(muxing.bytesDone, isNull);
    expect(muxing.bytesTotal, isNull);

    final uploading = muxing.copyWith(
      stage: YoutubeVideoStage.uploading,
      fraction: 0.5,
      bytesDone: 60,
      bytesTotal: 120,
    );
    expect(uploading.stagePercent, 50);
    expect(uploading.overallFraction, closeTo(0.775, 0.0001));

    const nanProgress = YoutubeActiveVideoProgress(
      videoId: 'v2',
      title: 'NaN',
      stage: YoutubeVideoStage.downloading,
      fraction: double.nan,
    );
    expect(nanProgress.stageFraction, 0.0);
    expect(nanProgress.stagePercent, 0);

    const synced = YoutubeActiveVideoProgress(
      videoId: 'v3',
      title: 'Done',
      stage: YoutubeVideoStage.synced,
      fraction: 1,
    );
    const failed = YoutubeActiveVideoProgress(
      videoId: 'v4',
      title: 'Err',
      stage: YoutubeVideoStage.failed,
    );
    const skipped = YoutubeActiveVideoProgress(
      videoId: 'v5',
      title: 'Skip',
      stage: YoutubeVideoStage.skipped,
    );
    expect(synced.overallFraction, 1.0);
    expect(failed.overallFraction, 0.0);
    expect(skipped.overallFraction, 1.0);

    final failedRun = YoutubeSyncRunState(
      playlistId: 'PL_FAIL',
      playlistTitle: 'Failed Demo',
      running: false,
      total: 1,
      failed: 1,
      items: [failed],
    );
    expect(failedRun.overallPercent, 0);

    final run = YoutubeSyncRunState(
      playlistId: 'PL_PCT',
      playlistTitle: 'Percent Demo',
      running: true,
      total: 4,
      completed: 1,
      items: [synced, downloading, queued, queued],
    );
    // (1.0 + 0.225 + 0 + 0) / 4 = 0.30625 -> 31%
    expect(run.overallPercent, 31);
  });
}
