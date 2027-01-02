import 'dart:async';
import 'dart:io';

import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// Parsed intent from a pasted YouTube URL.
enum YoutubeUrlKind { playlist, video, mixed }

/// User-selected intent when a URL contains both a video ID and a playlist ID.
enum YoutubeMixedScope { videoOnly, playlist }

class ParsedYoutubeUrl {
  final YoutubeUrlKind kind;
  final String? playlistId;
  final String? videoId;

  const ParsedYoutubeUrl({
    required this.kind,
    this.playlistId,
    this.videoId,
  });
}

class YoutubeVideoItem {
  final String videoId;
  final String title;
  final String? author;
  final Duration? duration;
  final String? thumbnailUrl;

  const YoutubeVideoItem({
    required this.videoId,
    required this.title,
    this.author,
    this.duration,
    this.thumbnailUrl,
  });
}

class YoutubeSourceInfo {
  final YoutubeUrlKind kind;
  final String? playlistId;
  final String? videoId;
  final String title;
  final String? author;
  final String? thumbnailUrl;
  final int videoCount;
  final List<YoutubeVideoItem> videos;
  final Map<int, int> qualitySizeBytes;

  const YoutubeSourceInfo({
    required this.kind,
    this.playlistId,
    this.videoId,
    required this.title,
    this.author,
    this.thumbnailUrl,
    required this.videoCount,
    this.videos = const [],
    this.qualitySizeBytes = const {},
  });
}

class YoutubeStreamRef {
  final Uri url;
  final int sizeBytes;
  final bool isMuxed;
  final String qualityLabel;
  final String containerName;
  final String codec;
  final int? videoHeight;
  final StreamInfo? nativeStreamInfo;

  const YoutubeStreamRef({
    required this.url,
    required this.sizeBytes,
    required this.isMuxed,
    required this.qualityLabel,
    required this.containerName,
    this.codec = '',
    this.videoHeight,
    this.nativeStreamInfo,
  });
}

class YoutubeDownloadPlan {
  final YoutubeStreamRef videoStream;
  final YoutubeStreamRef? audioStream;
  final bool isMuxedFallback;

  const YoutubeDownloadPlan({
    required this.videoStream,
    this.audioStream,
    required this.isMuxedFallback,
  });

  int get totalBytes => videoStream.sizeBytes + (audioStream?.sizeBytes ?? 0);
}

class YoutubeCancelledException implements Exception {
  const YoutubeCancelledException();
}

/// Abstract extraction & download engine so desktop (`yt-dlp`) and mobile
/// (`youtube_explode_dart`) share the same sync orchestrator and vault schema.
abstract class YoutubeDownloaderEngine {
  ParsedYoutubeUrl parseUrl(String rawUrl);

  Future<YoutubeSourceInfo> inspectUrl(String rawUrl);

  Future<List<YoutubeVideoItem>> fetchPlaylistVideos(String playlistId);

  Future<YoutubeDownloadPlan> resolveDownloadPlan(
    String videoId, {
    required int preferredHeight,
  });

  Future<void> downloadStreamToFile(
    YoutubeStreamRef ref,
    File dest, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  });

  void dispose();
}

/// Parses playlist, single video, shorts, and mixed YouTube URLs.
ParsedYoutubeUrl parseYoutubeUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('Empty YouTube URL');
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || (!uri.hasScheme && !trimmed.contains('youtu'))) {
    throw FormatException('Invalid YouTube URL: $trimmed');
  }

  final normalized = uri.hasScheme ? uri : Uri.parse('https://$trimmed');
  final host = normalized.host.toLowerCase();
  final isYoutubeHost = host == 'youtube.com' ||
      host.endsWith('.youtube.com') ||
      host == 'youtu.be';
  if (!isYoutubeHost) {
    throw FormatException('Not a YouTube URL: $trimmed');
  }

  String? videoId;
  final listId = normalized.queryParameters['list']?.trim();
  if (host == 'youtu.be') {
    if (normalized.pathSegments.isNotEmpty) {
      videoId = normalized.pathSegments.first.trim();
    }
  } else if (normalized.pathSegments.length >= 2 &&
      (normalized.pathSegments.first == 'shorts' ||
          normalized.pathSegments.first == 'embed' ||
          normalized.pathSegments.first == 'live')) {
    videoId = normalized.pathSegments[1].trim();
  } else {
    videoId = normalized.queryParameters['v']?.trim();
  }

  final hasList = listId != null && listId.isNotEmpty;
  final hasVideo = videoId != null && videoId.isNotEmpty;
  if (hasList && hasVideo) {
    return ParsedYoutubeUrl(
      kind: YoutubeUrlKind.mixed,
      playlistId: listId,
      videoId: videoId,
    );
  }
  if (hasList) {
    return ParsedYoutubeUrl(kind: YoutubeUrlKind.playlist, playlistId: listId);
  }
  if (hasVideo) {
    return ParsedYoutubeUrl(kind: YoutubeUrlKind.video, videoId: videoId);
  }
  throw FormatException('Could not extract YouTube video or playlist ID: $trimmed');
}

/// Resolves a parsed YouTube URL to a concrete [YoutubeUrlKind.video] or
/// [YoutubeUrlKind.playlist]. For [YoutubeUrlKind.mixed], defaults to
/// [YoutubeMixedScope.videoOnly] so the selected `videoId` is never lost.
ParsedYoutubeUrl resolveParsedYoutubeScope(
  ParsedYoutubeUrl parsed, {
  YoutubeMixedScope mixedScope = YoutubeMixedScope.videoOnly,
}) {
  if (parsed.kind == YoutubeUrlKind.mixed) {
    if (mixedScope == YoutubeMixedScope.playlist && parsed.playlistId != null) {
      return ParsedYoutubeUrl(
        kind: YoutubeUrlKind.playlist,
        playlistId: parsed.playlistId,
      );
    }
    if (parsed.videoId != null) {
      return ParsedYoutubeUrl(
        kind: YoutubeUrlKind.video,
        videoId: parsed.videoId,
      );
    }
  }
  return parsed;
}

/// Canonicalizes a YouTube URL according to [mixedScope], stripping tracking
/// parameters such as `si`, `pp`, `feature`, `index`, and `t`.
String canonicalizeYoutubeUrl(
  String rawUrl, {
  YoutubeMixedScope mixedScope = YoutubeMixedScope.videoOnly,
}) {
  final scoped = resolveParsedYoutubeScope(
    parseYoutubeUrl(rawUrl),
    mixedScope: mixedScope,
  );
  if (scoped.kind == YoutubeUrlKind.playlist && scoped.playlistId != null) {
    return Uri.https(
      'www.youtube.com',
      '/playlist',
      {'list': scoped.playlistId!},
    ).toString();
  }
  if (scoped.videoId != null) {
    return Uri.https(
      'www.youtube.com',
      '/watch',
      {'v': scoped.videoId!},
    ).toString();
  }
  throw FormatException('Could not canonicalize YouTube URL: $rawUrl');
}

/// Pure selector for native passthrough MP4 compatibility (H.264 + AAC),
/// falling back to the highest muxed MP4 stream if no compatible pair exists.
YoutubeDownloadPlan selectBestMp4Plan({
  required List<YoutubeStreamRef> videoOnlyStreams,
  required List<YoutubeStreamRef> audioOnlyStreams,
  required List<YoutubeStreamRef> muxedStreams,
  required int preferredHeight,
}) {
  bool isMp4Container(YoutubeStreamRef s) =>
      s.containerName.toLowerCase() == 'mp4';

  bool isH264(YoutubeStreamRef s) {
    final c = s.codec.toLowerCase();
    return c.startsWith('avc') || c.contains('h264');
  }

  bool isAac(YoutubeStreamRef s) {
    final c = s.codec.toLowerCase();
    return c.isEmpty || c.startsWith('mp4a') || c.contains('aac');
  }

  final compatVideos = videoOnlyStreams
      .where((s) => isMp4Container(s) && isH264(s))
      .toList();
  final compatAudios = audioOnlyStreams
      .where((s) => isMp4Container(s) && isAac(s))
      .toList();

  if (compatVideos.isNotEmpty && compatAudios.isNotEmpty) {
    final underOrEqual = compatVideos
        .where((s) => (s.videoHeight ?? 0) <= preferredHeight)
        .toList();
    final pool = underOrEqual.isNotEmpty ? underOrEqual : compatVideos;
    pool.sort((a, b) {
      final hCmp = (b.videoHeight ?? 0).compareTo(a.videoHeight ?? 0);
      if (hCmp != 0) return hCmp;
      return b.sizeBytes.compareTo(a.sizeBytes);
    });
    compatAudios.sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
    return YoutubeDownloadPlan(
      videoStream: pool.first,
      audioStream: compatAudios.first,
      isMuxedFallback: false,
    );
  }

  if (muxedStreams.isNotEmpty) {
    final sorted = [...muxedStreams]..sort((a, b) {
        final mp4Cmp =
            (isMp4Container(b) ? 1 : 0).compareTo(isMp4Container(a) ? 1 : 0);
        if (mp4Cmp != 0) return mp4Cmp;
        final hCmp = (b.videoHeight ?? 0).compareTo(a.videoHeight ?? 0);
        if (hCmp != 0) return hCmp;
        return b.sizeBytes.compareTo(a.sizeBytes);
      });
    return YoutubeDownloadPlan(
      videoStream: sorted.first,
      audioStream: null,
      isMuxedFallback: true,
    );
  }

  throw StateError('No compatible MP4 video/audio streams available');
}

/// Ordered client fallback chain for stream manifest extraction.
/// Prefers `androidVr` and `ios` because they return direct H.264 + AAC streams
/// without requiring a watch page or JS deciphering, and avoids `androidSdkless`
/// HTTP 403 rejections on `itag 18` for many mobile/regional IPs.
final List<({List<YoutubeApiClient> clients, bool requireWatchPage})>
    kYoutubeManifestFallbackChain = [
  (clients: [YoutubeApiClient.androidVr], requireWatchPage: false),
  (clients: [YoutubeApiClient.ios], requireWatchPage: false),
  (clients: [YoutubeApiClient.androidSdkless], requireWatchPage: false),
  (clients: [YoutubeApiClient.androidSdkless], requireWatchPage: true),
  (clients: [YoutubeApiClient.tv], requireWatchPage: true),
];

/// Runs [attempt] against [candidates] in order, returning the first success.
/// Rethrows [YoutubeCancelledException] immediately without trying further
/// candidates, and rethrows the last error if every candidate fails.
Future<T> runWithFallback<T, C>(
  List<C> candidates,
  Future<T> Function(C candidate) attempt,
) async {
  if (candidates.isEmpty) {
    throw StateError('No fallback candidates provided');
  }
  Object? lastError;
  StackTrace? lastStack;
  for (final candidate in candidates) {
    try {
      return await attempt(candidate);
    } on YoutubeCancelledException {
      rethrow;
    } catch (e, s) {
      lastError = e;
      lastStack = s;
    }
  }
  Error.throwWithStackTrace(lastError!, lastStack!);
}

class YoutubeExplodeEngine implements YoutubeDownloaderEngine {
  final YoutubeExplode _yt;

  YoutubeExplodeEngine({
    YoutubeExplode? yt,
  }) : _yt = yt ?? YoutubeExplode();

  @override
  ParsedYoutubeUrl parseUrl(String rawUrl) => parseYoutubeUrl(rawUrl);

  @override
  Future<YoutubeSourceInfo> inspectUrl(String rawUrl) async {
    final parsed = parseYoutubeUrl(rawUrl);
    if (parsed.kind == YoutubeUrlKind.playlist ||
        parsed.kind == YoutubeUrlKind.mixed) {
      final playlist = await _yt.playlists.get(parsed.playlistId!);
      final videos = await fetchPlaylistVideos(parsed.playlistId!);
      return YoutubeSourceInfo(
        kind: parsed.kind,
        playlistId: parsed.playlistId,
        videoId: parsed.videoId,
        title: playlist.title,
        author: playlist.author,
        thumbnailUrl: playlist.thumbnails.highResUrl.isNotEmpty
            ? playlist.thumbnails.highResUrl
            : playlist.thumbnails.mediumResUrl,
        videoCount: videos.length,
        videos: videos,
      );
    }

    final video = await _yt.videos.get(parsed.videoId!);
    return YoutubeSourceInfo(
      kind: YoutubeUrlKind.video,
      videoId: video.id.value,
      title: video.title,
      author: video.author,
      thumbnailUrl: video.thumbnails.highResUrl.isNotEmpty
          ? video.thumbnails.highResUrl
          : video.thumbnails.mediumResUrl,
      videoCount: 1,
      videos: [
        YoutubeVideoItem(
          videoId: video.id.value,
          title: video.title,
          author: video.author,
          duration: video.duration,
          thumbnailUrl: video.thumbnails.mediumResUrl,
        ),
      ],
    );
  }

  @override
  Future<List<YoutubeVideoItem>> fetchPlaylistVideos(String playlistId) async {
    final items = <YoutubeVideoItem>[];
    await for (final video in _yt.playlists.getVideos(playlistId)) {
      items.add(YoutubeVideoItem(
        videoId: video.id.value,
        title: video.title,
        author: video.author,
        duration: video.duration,
        thumbnailUrl: video.thumbnails.mediumResUrl,
      ));
    }
    return items;
  }

  @override
  Future<YoutubeDownloadPlan> resolveDownloadPlan(
    String videoId, {
    required int preferredHeight,
  }) {
    return runWithFallback(kYoutubeManifestFallbackChain, (step) async {
      final manifest = await _yt.videos.streamsClient.getManifest(
        videoId,
        ytClients: step.clients,
        requireWatchPage: step.requireWatchPage,
      );
      // Exclude HLS (.m3u8) streams so native MP4 passthrough muxers only
      // receive direct progressive/adaptive MP4 tracks.
      final hlsUrls = manifest.hls.map((s) => s.url).toSet();
      final videoOnly = manifest.videoOnly
          .where((s) => !hlsUrls.contains(s.url))
          .map((s) => YoutubeStreamRef(
                url: s.url,
                sizeBytes: s.size.totalBytes,
                isMuxed: false,
                qualityLabel: s.qualityLabel,
                containerName: s.container.name,
                codec: s.videoCodec,
                videoHeight: s.videoResolution.height,
                nativeStreamInfo: s,
              ))
          .toList(growable: false);
      final audioOnly = manifest.audioOnly
          .where((s) => !hlsUrls.contains(s.url))
          .map((s) => YoutubeStreamRef(
                url: s.url,
                sizeBytes: s.size.totalBytes,
                isMuxed: false,
                qualityLabel: '${s.bitrate.kiloBitsPerSecond.round()}kbps',
                containerName: s.container.name,
                codec: s.audioCodec,
                nativeStreamInfo: s,
              ))
          .toList(growable: false);
      final muxed = manifest.muxed
          .where((s) => !hlsUrls.contains(s.url))
          .map((s) => YoutubeStreamRef(
                url: s.url,
                sizeBytes: s.size.totalBytes,
                isMuxed: true,
                qualityLabel: s.qualityLabel,
                containerName: s.container.name,
                codec: s.videoCodec,
                videoHeight: s.videoResolution.height,
                nativeStreamInfo: s,
              ))
          .toList(growable: false);
      return selectBestMp4Plan(
        videoOnlyStreams: videoOnly,
        audioOnlyStreams: audioOnly,
        muxedStreams: muxed,
        preferredHeight: preferredHeight,
      );
    });
  }

  @override
  Future<void> downloadStreamToFile(
    YoutubeStreamRef ref,
    File dest, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final info = ref.nativeStreamInfo;
    if (info == null) {
      throw StateError('Missing StreamInfo for YouTube stream: ${ref.url}');
    }

    await dest.parent.create(recursive: true);
    final tempFile = File('${dest.path}.part');
    if (await tempFile.exists()) await tempFile.delete();
    final sink = tempFile.openWrite();
    var received = 0;
    final total = info.size.totalBytes > 0 ? info.size.totalBytes : ref.sizeBytes;
    try {
      final stream = _yt.videos.streamsClient.get(info);
      await for (final chunk
          in stream.timeout(const Duration(seconds: 45))) {
        if (isCancelled?.call() == true) {
          throw const YoutubeCancelledException();
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(total > 0 ? received.clamp(0, total) : received, total);
      }
      await sink.flush();
      await sink.close();
      if (await dest.exists()) await dest.delete();
      await tempFile.rename(dest.path);
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  @override
  void dispose() {
    _yt.close();
  }
}
