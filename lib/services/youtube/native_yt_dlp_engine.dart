import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'youtube_engine.dart';

class YtDlpProgressEvent {
  final String processId;
  final double progress;

  const YtDlpProgressEvent({
    required this.processId,
    required this.progress,
  });
}

class YtDlpDownloadResult {
  final String outputPath;

  const YtDlpDownloadResult({
    required this.outputPath,
  });
}

abstract class YtDlpBridge {
  Stream<YtDlpProgressEvent> get progressStream;

  Future<String> inspect(String url);

  Future<YtDlpDownloadResult> download({
    required String videoId,
    required int preferredHeight,
    required String outputPath,
    required String processId,
  });

  Future<void> cancel(String processId);

  Future<int?> getFreeDiskSpace(String path) async => null;
}

int _formatSizeBytes(Map<String, dynamic> f, double? durationSec) {
  final exact = f['filesize'];
  if (exact is num && exact > 0) return exact.round();
  final approx = f['filesize_approx'];
  if (approx is num && approx > 0) return approx.round();
  final tbr = f['tbr'];
  if (tbr is num && tbr > 0 && durationSec != null && durationSec > 0) {
    return (tbr * 1000 / 8 * durationSec).round();
  }
  return 0;
}

/// Estimates combined MP4 download sizes (bytes) per target video height
/// from a `yt-dlp --dump-single-json` video metadata payload.
Map<int, int> estimateYtDlpQualitySizes(
  Map<String, dynamic> data, {
  List<int> heights = const [1080, 720, 480, 360],
}) {
  final rawFormats = data['formats'];
  if (rawFormats is! List || rawFormats.isEmpty) return const {};
  final durationSec = (data['duration'] as num?)?.toDouble();

  final videoOnly = <Map<String, dynamic>>[];
  final audioOnly = <Map<String, dynamic>>[];
  final progressive = <Map<String, dynamic>>[];

  for (final item in rawFormats) {
    if (item is! Map) continue;
    final f = Map<String, dynamic>.from(item);
    final vcodec = (f['vcodec'] ?? 'none').toString().toLowerCase();
    final acodec = (f['acodec'] ?? 'none').toString().toLowerCase();
    final hasVideo = vcodec != 'none' && vcodec.isNotEmpty;
    final hasAudio = acodec != 'none' && acodec.isNotEmpty;
    final height = (f['height'] as num?)?.toInt() ?? 0;

    if (hasVideo && !hasAudio && height > 0) {
      videoOnly.add(f);
    } else if (!hasVideo && hasAudio) {
      audioOnly.add(f);
    } else if (hasVideo && hasAudio && height > 0) {
      progressive.add(f);
    }
  }

  int bestAudioSize = 0;
  if (audioOnly.isNotEmpty) {
    audioOnly.sort((a, b) {
      final aM4a = (a['ext']?.toString().toLowerCase() == 'm4a') ? 1 : 0;
      final bM4a = (b['ext']?.toString().toLowerCase() == 'm4a') ? 1 : 0;
      if (aM4a != bM4a) return bM4a.compareTo(aM4a);
      final sCmp = _formatSizeBytes(b, durationSec)
          .compareTo(_formatSizeBytes(a, durationSec));
      if (sCmp != 0) return sCmp;
      final bAbr = (b['abr'] as num?)?.toDouble() ?? 0;
      final aAbr = (a['abr'] as num?)?.toDouble() ?? 0;
      return bAbr.compareTo(aAbr);
    });
    bestAudioSize = _formatSizeBytes(audioOnly.first, durationSec);
  }

  int videoScore(Map<String, dynamic> f) {
    final ext = (f['ext'] ?? '').toString().toLowerCase();
    final vc = (f['vcodec'] ?? '').toString().toLowerCase();
    if (ext == 'mp4' && vc.startsWith('avc1')) return 2;
    if (ext == 'mp4') return 1;
    return 0;
  }

  final out = <int, int>{};
  for (final targetH in heights) {
    final vCandidates = videoOnly
        .where((f) => ((f['height'] as num?)?.toInt() ?? 0) <= targetH)
        .toList();
    if (vCandidates.isNotEmpty && bestAudioSize > 0) {
      vCandidates.sort((a, b) {
        final sCmp = videoScore(b).compareTo(videoScore(a));
        if (sCmp != 0) return sCmp;
        final hCmp = ((b['height'] as num?)?.toInt() ?? 0)
            .compareTo((a['height'] as num?)?.toInt() ?? 0);
        if (hCmp != 0) return hCmp;
        return _formatSizeBytes(b, durationSec)
            .compareTo(_formatSizeBytes(a, durationSec));
      });
      final vSize = _formatSizeBytes(vCandidates.first, durationSec);
      if (vSize > 0) {
        out[targetH] = vSize + bestAudioSize;
        continue;
      }
    }

    final pCandidates = progressive
        .where((f) => ((f['height'] as num?)?.toInt() ?? 0) <= targetH)
        .toList();
    if (pCandidates.isNotEmpty) {
      pCandidates.sort((a, b) {
        final aMp4 = (a['ext']?.toString().toLowerCase() == 'mp4') ? 1 : 0;
        final bMp4 = (b['ext']?.toString().toLowerCase() == 'mp4') ? 1 : 0;
        if (aMp4 != bMp4) return bMp4.compareTo(aMp4);
        final hCmp = ((b['height'] as num?)?.toInt() ?? 0)
            .compareTo((a['height'] as num?)?.toInt() ?? 0);
        if (hCmp != 0) return hCmp;
        return _formatSizeBytes(b, durationSec)
            .compareTo(_formatSizeBytes(a, durationSec));
      });
      final pSize = _formatSizeBytes(pCandidates.first, durationSec);
      if (pSize > 0) out[targetH] = pSize;
    }
  }
  return out;
}

/// Parses `yt-dlp --flat-playlist --dump-single-json` output into [YoutubeSourceInfo].
YoutubeSourceInfo parseYtDlpInspectJson(String rawJson, String originalUrl) {
  final trimmed = rawJson.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('Empty JSON output from yt-dlp');
  }
  final parsedUrl = parseYoutubeUrl(originalUrl);
  final data = jsonDecode(trimmed) as Map<String, dynamic>;
  final isPlaylist = data['_type'] == 'playlist' || data['entries'] is List;

  String? bestThumb(Map<String, dynamic> map) {
    final direct = map['thumbnail'];
    if (direct is String && direct.startsWith('http')) return direct;
    final thumbs = map['thumbnails'];
    if (thumbs is List && thumbs.isNotEmpty) {
      final last = thumbs.last;
      if (last is Map && last['url'] is String) {
        final u = last['url'] as String;
        if (u.startsWith('http')) return u;
      }
    }
    return null;
  }

  if (isPlaylist) {
    final entries = data['entries'] as List<dynamic>? ?? const [];
    final videos = <YoutubeVideoItem>[];
    for (final raw in entries) {
      if (raw is! Map) continue;
      final entry = Map<String, dynamic>.from(raw);
      final id = entry['id'];
      if (id is! String || id.trim().isEmpty) continue;
      final dur = entry['duration'];
      videos.add(YoutubeVideoItem(
        videoId: id.trim(),
        title: (entry['title'] as String?) ?? id.trim(),
        author: (entry['uploader'] ?? entry['channel']) as String?,
        duration: dur is num ? Duration(seconds: dur.toInt()) : null,
        thumbnailUrl: bestThumb(entry),
      ));
    }
    final playlistId = (data['id'] as String?) ?? parsedUrl.playlistId;
    final kind = (parsedUrl.videoId != null && playlistId != null)
        ? YoutubeUrlKind.mixed
        : YoutubeUrlKind.playlist;
    return YoutubeSourceInfo(
      kind: kind,
      playlistId: playlistId,
      videoId: parsedUrl.videoId,
      title: (data['title'] as String?) ?? playlistId ?? 'YouTube Playlist',
      author: (data['uploader'] ?? data['channel']) as String?,
      thumbnailUrl:
          bestThumb(data) ?? (videos.isNotEmpty ? videos.first.thumbnailUrl : null),
      videoCount: videos.length,
      videos: videos,
    );
  }

  final videoId = ((data['id'] as String?) ?? parsedUrl.videoId ?? '').trim();
  if (videoId.isEmpty) {
    throw const FormatException('Could not determine video ID from yt-dlp JSON');
  }
  final dur = data['duration'];
  final item = YoutubeVideoItem(
    videoId: videoId,
    title: (data['title'] as String?) ?? videoId,
    author: (data['uploader'] ?? data['channel']) as String?,
    duration: dur is num ? Duration(seconds: dur.toInt()) : null,
    thumbnailUrl: bestThumb(data),
  );
  return YoutubeSourceInfo(
    kind: YoutubeUrlKind.video,
    videoId: videoId,
    title: item.title,
    author: item.author,
    thumbnailUrl: item.thumbnailUrl,
    videoCount: 1,
    videos: [item],
    qualitySizeBytes: estimateYtDlpQualitySizes(data),
  );
}

class MethodChannelYtDlpBridge implements YtDlpBridge {
  static const MethodChannel _method = MethodChannel('com.televault.televault/yt_dlp');
  static const EventChannel _events =
      EventChannel('com.televault.televault/yt_dlp_progress');

  Stream<YtDlpProgressEvent>? _cachedStream;

  @override
  Stream<YtDlpProgressEvent> get progressStream {
    return _cachedStream ??= _events.receiveBroadcastStream().map((raw) {
      final map = Map<Object?, Object?>.from(raw as Map);
      return YtDlpProgressEvent(
        processId: (map['processId'] ?? '').toString(),
        progress: (map['progress'] as num?)?.toDouble() ?? 0.0,
      );
    }).asBroadcastStream();
  }

  static Future<({String status, String version})> updateYtDlp() async {
    final res = await _method.invokeMapMethod<String, Object?>('update');
    return (
      status: (res?['status'] ?? 'unknown').toString(),
      version: (res?['version'] ?? 'unknown').toString(),
    );
  }

  @override
  Future<String> inspect(String url) async {
    final out = await _method.invokeMethod<String>('inspect', {'url': url});
    if (out == null || out.trim().isEmpty) {
      throw const FormatException('Empty inspect result from embedded yt-dlp');
    }
    return out;
  }

  @override
  Future<YtDlpDownloadResult> download({
    required String videoId,
    required int preferredHeight,
    required String outputPath,
    required String processId,
  }) async {
    final res = await _method.invokeMapMethod<String, Object?>('download', {
      'videoId': videoId,
      'preferredHeight': preferredHeight,
      'outputPath': outputPath,
      'processId': processId,
    });
    if (res == null) {
      throw StateError('Embedded yt-dlp returned null download result');
    }
    return YtDlpDownloadResult(
      outputPath: (res['outputPath'] ?? outputPath).toString(),
    );
  }

  @override
  Future<void> cancel(String processId) async {
    await _method.invokeMethod<bool>('cancel', {'processId': processId});
  }

  @override
  Future<int?> getFreeDiskSpace(String path) async {
    try {
      final res = await _method.invokeMethod<int>('getFreeDiskSpace', {'path': path});
      return res;
    } catch (_) {
      return null;
    }
  }
}

/// On-device `yt-dlp` engine backed by embedded `youtubedl-android` on Android.
class NativeYtDlpEngine implements YoutubeDownloaderEngine {
  final YtDlpBridge bridge;
  final Map<String, Map<int, int>> _estimatedSizesByVideoId = {};

  NativeYtDlpEngine({required this.bridge});

  factory NativeYtDlpEngine.android() =>
      NativeYtDlpEngine(bridge: MethodChannelYtDlpBridge());

  static Future<({String status, String version})> updateAndroidYtDlp() =>
      MethodChannelYtDlpBridge.updateYtDlp();

  Future<int?> getFreeDiskSpace(String path) => bridge.getFreeDiskSpace(path);

  @override
  ParsedYoutubeUrl parseUrl(String rawUrl) => parseYoutubeUrl(rawUrl);

  @override
  Future<YoutubeSourceInfo> inspectUrl(String rawUrl) async {
    final jsonOut = await bridge.inspect(rawUrl.trim());
    final info = parseYtDlpInspectJson(jsonOut, rawUrl);
    if (info.videoId != null && info.qualitySizeBytes.isNotEmpty) {
      if (_estimatedSizesByVideoId.length >= 64) {
        _estimatedSizesByVideoId.remove(_estimatedSizesByVideoId.keys.first);
      }
      _estimatedSizesByVideoId[info.videoId!] = info.qualitySizeBytes;
    }
    return info;
  }

  @override
  Future<List<YoutubeVideoItem>> fetchPlaylistVideos(String playlistId) async {
    final info = await inspectUrl(
      'https://www.youtube.com/playlist?list=$playlistId',
    );
    return info.videos;
  }

  @override
  Future<YoutubeDownloadPlan> resolveDownloadPlan(
    String videoId, {
    required int preferredHeight,
  }) async {
    final cachedSizes = _estimatedSizesByVideoId[videoId];
    final estimatedSize = cachedSizes?[preferredHeight] ?? 0;
    return YoutubeDownloadPlan(
      videoStream: YoutubeStreamRef(
        url: Uri(
          scheme: 'ytdlp',
          host: 'video',
          queryParameters: {
            'v': videoId,
            'height': '$preferredHeight',
          },
        ),
        sizeBytes: estimatedSize,
        isMuxed: true,
        qualityLabel: '${preferredHeight}p',
        containerName: 'mp4',
        codec: 'avc1',
        videoHeight: preferredHeight,
      ),
      audioStream: null,
      isMuxedFallback: true,
    );
  }

  @override
  Future<void> downloadStreamToFile(
    YoutubeStreamRef ref,
    File dest, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final videoId = ref.url.queryParameters['v'] ?? ref.url.host;
    final preferredHeight =
        int.tryParse(ref.url.queryParameters['height'] ?? '') ?? 1080;
    final processId = 'yt_${videoId}_${DateTime.now().microsecondsSinceEpoch}';
    var cancelled = false;

    await dest.parent.create(recursive: true);

    final sub = bridge.progressStream.listen((event) {
      if (event.processId != processId) return;
      // youtubedl-android emits negative progress (e.g. -1.0) during ffmpeg muxing.
      if (!event.progress.isFinite || event.progress < 0) return;
      final pct = event.progress.clamp(0.0, 100.0);
      onProgress?.call(pct.round(), 100);
    });

    Timer? cancelTimer;
    if (isCancelled != null) {
      cancelTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
        if (!cancelled && isCancelled()) {
          cancelled = true;
          unawaited(bridge.cancel(processId));
        }
      });
    }

    try {
      if (isCancelled?.call() == true) {
        cancelled = true;
        throw const YoutubeCancelledException();
      }
      final YtDlpDownloadResult result;
      try {
        result = await bridge.download(
          videoId: videoId,
          preferredHeight: preferredHeight,
          outputPath: dest.path,
          processId: processId,
        );
      } catch (_) {
        if (cancelled || isCancelled?.call() == true) {
          throw const YoutubeCancelledException();
        }
        rethrow;
      }
      if (cancelled || isCancelled?.call() == true) {
        final produced = File(result.outputPath);
        if (await produced.exists()) {
          try {
            await produced.delete();
          } catch (_) {}
        }
        throw const YoutubeCancelledException();
      }
      if (result.outputPath != dest.path) {
        final produced = File(result.outputPath);
        if (await produced.exists()) {
          if (await dest.exists()) await dest.delete();
          await produced.rename(dest.path);
        }
      }
      onProgress?.call(100, 100);
    } finally {
      cancelTimer?.cancel();
      await sub.cancel();
    }
  }

  @override
  void dispose() {}
}
