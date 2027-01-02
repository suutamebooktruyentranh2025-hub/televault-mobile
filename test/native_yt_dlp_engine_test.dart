import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/youtube/native_yt_dlp_engine.dart';
import 'package:televault/services/youtube/youtube_engine.dart';

class _FakeBridge implements YtDlpBridge {
  final _progressCtrl = StreamController<YtDlpProgressEvent>.broadcast();
  final List<String> cancelledIds = [];
  String inspectResponse = '';
  Future<YtDlpDownloadResult> Function(String videoId, String outputPath, String processId)? onDownload;

  @override
  Stream<YtDlpProgressEvent> get progressStream => _progressCtrl.stream;

  void emitProgress(YtDlpProgressEvent event) => _progressCtrl.add(event);

  @override
  Future<String> inspect(String url) async => inspectResponse;

  @override
  Future<YtDlpDownloadResult> download({
    required String videoId,
    required int preferredHeight,
    required String outputPath,
    required String processId,
  }) async {
    if (onDownload != null) {
      return onDownload!(videoId, outputPath, processId);
    }
    final file = File(outputPath);
    await file.writeAsBytes(const [0, 0, 0, 1]);
    return YtDlpDownloadResult(outputPath: outputPath);
  }

  @override
  Future<void> cancel(String processId) async {
    cancelledIds.add(processId);
  }

  @override
  Future<int?> getFreeDiskSpace(String path) async => null;

  void dispose() {
    _progressCtrl.close();
  }
}

void main() {
  test('parseYtDlpInspectJson parses playlist, mixed, and single video JSON', () {
    final playlistJson = jsonEncode({
      '_type': 'playlist',
      'id': 'PL_YT_1',
      'title': 'My Series',
      'uploader': 'Creator',
      'entries': [
        {
          'id': 'vid001',
          'title': 'Episode 1',
          'uploader': 'Creator',
          'duration': 95,
          'thumbnail': 'https://i.ytimg.com/vi/vid001/mqdefault.jpg',
        },
        {
          'id': 'vid002',
          'title': 'Episode 2',
          'duration': 120.5,
        },
      ],
    });
    final pl = parseYtDlpInspectJson(
      playlistJson,
      'https://www.youtube.com/playlist?list=PL_YT_1',
    );
    expect(pl.kind, YoutubeUrlKind.playlist);
    expect(pl.playlistId, 'PL_YT_1');
    expect(pl.videoCount, 2);
    expect(pl.videos.first.duration, const Duration(seconds: 95));

    final mixed = parseYtDlpInspectJson(
      playlistJson,
      'https://www.youtube.com/watch?v=vid001&list=PL_YT_1',
    );
    expect(mixed.kind, YoutubeUrlKind.mixed);
    expect(mixed.videoId, 'vid001');

    final singleJson = jsonEncode({
      'id': '55nj2bwjg5o',
      'title': 'Single HD',
      'channel': 'Chan',
      'duration': 300,
    });
    final single = parseYtDlpInspectJson(
      singleJson,
      'https://www.youtube.com/watch?v=55nj2bwjg5o',
    );
    expect(single.kind, YoutubeUrlKind.video);
    expect(single.videoId, '55nj2bwjg5o');
    expect(single.videos.single.author, 'Chan');
  });

  test('parseYtDlpInspectJson estimates qualitySizeBytes from filesize, filesize_approx, and tbr', () {
    final json = jsonEncode({
      'id': 'vid_sz_1',
      'title': 'Size Demo',
      'duration': 100,
      'formats': [
        // Audio tracks: should prefer m4a (20 MB)
        {'ext': 'webm', 'vcodec': 'none', 'acodec': 'opus', 'filesize': 25000000},
        {'ext': 'm4a', 'vcodec': 'none', 'acodec': 'mp4a.40.2', 'filesize': 20000000},
        // 1080p: exact filesize (avc1/mp4 preferred over webm)
        {'ext': 'webm', 'vcodec': 'vp9', 'acodec': 'none', 'height': 1080, 'filesize': 90000000},
        {'ext': 'mp4', 'vcodec': 'avc1.640028', 'acodec': 'none', 'height': 1080, 'filesize': 100000000},
        // 720p: filesize_approx
        {'ext': 'mp4', 'vcodec': 'avc1.4d401f', 'acodec': 'none', 'height': 720, 'filesize_approx': 40000000},
        // 480p: tbr (800 kbps * 100s = 10,000,000 B)
        {'ext': 'mp4', 'vcodec': 'avc1.4d401e', 'acodec': 'none', 'height': 480, 'tbr': 800},
        // 360p: progressive fallback check when no smaller videoOnly exists
        {'ext': 'mp4', 'vcodec': 'avc1.42001e', 'acodec': 'mp4a.40.2', 'height': 360, 'filesize': 15000000},
      ],
    });
    final info = parseYtDlpInspectJson(
      json,
      'https://www.youtube.com/watch?v=vid_sz_1',
    );
    expect(info.qualitySizeBytes[1080], 120000000);
    expect(info.qualitySizeBytes[720], 60000000);
    expect(info.qualitySizeBytes[480], 30000000);
    expect(info.qualitySizeBytes[360], 15000000);
  });

  test('NativeYtDlpEngine ignores negative progress, handles cancel exceptions, and keeps case', () async {
    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    final engine = NativeYtDlpEngine(bridge: bridge);
    final dir = Directory.systemTemp.createTempSync('ytdlp_test_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final plan = await engine.resolveDownloadPlan('anO8-nV85wc', preferredHeight: 720);
    expect(plan.isMuxedFallback, isTrue);
    expect(plan.audioStream, isNull);
    expect(plan.videoStream.url.queryParameters['v'], 'anO8-nV85wc');
    expect(plan.videoStream.url.queryParameters['height'], '720');

    String? receivedId;
    final progressValues = <int>[];
    bridge.onDownload = (videoId, outputPath, processId) async {
      receivedId = videoId;
      bridge.emitProgress(YtDlpProgressEvent(processId: processId, progress: 55.4));
      // Indeterminate ffmpeg muxing event must not reset progress back to 0.
      bridge.emitProgress(YtDlpProgressEvent(processId: processId, progress: -1.0));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final f = File(outputPath);
      await f.writeAsBytes(const [1, 2, 3, 4]);
      return YtDlpDownloadResult(outputPath: outputPath);
    };

    final dest = File('${dir.path}/video.mp4');
    await engine.downloadStreamToFile(
      plan.videoStream,
      dest,
      onProgress: (done, total) => progressValues.add(done),
    );
    expect(receivedId, 'anO8-nV85wc');
    expect(await dest.exists(), isTrue);
    expect(progressValues, contains(55));
    expect(progressValues, isNot(contains(0)));
    expect(progressValues.last, 100);

    // Verify native exception after cancellation maps to YoutubeCancelledException.
    var cancelFlag = false;
    bridge.onDownload = (videoId, outputPath, processId) async {
      cancelFlag = true;
      await Future<void>.delayed(const Duration(milliseconds: 350));
      throw StateError('Process killed');
    };
    await expectLater(
      engine.downloadStreamToFile(
        plan.videoStream,
        File('${dir.path}/cancelled.mp4'),
        isCancelled: () => cancelFlag,
      ),
      throwsA(isA<YoutubeCancelledException>()),
    );
    expect(bridge.cancelledIds, isNotEmpty);
  });
}
