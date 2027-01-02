import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/youtube/youtube_engine.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() {
  test('parseYoutubeUrl handles playlist, video, youtu.be, shorts, and mixed URLs', () {
    final pl = parseYoutubeUrl('https://www.youtube.com/playlist?list=PL12345');
    expect(pl.kind, YoutubeUrlKind.playlist);
    expect(pl.playlistId, 'PL12345');

    final vid = parseYoutubeUrl('https://www.youtube.com/watch?v=abc123');
    expect(vid.kind, YoutubeUrlKind.video);
    expect(vid.videoId, 'abc123');

    final shortUrl = parseYoutubeUrl('https://youtu.be/xyz789');
    expect(shortUrl.kind, YoutubeUrlKind.video);
    expect(shortUrl.videoId, 'xyz789');

    final shorts = parseYoutubeUrl('https://www.youtube.com/shorts/sh001');
    expect(shorts.kind, YoutubeUrlKind.video);
    expect(shorts.videoId, 'sh001');

    final mixed = parseYoutubeUrl('https://www.youtube.com/watch?v=v1&list=PL99');
    expect(mixed.kind, YoutubeUrlKind.mixed);
    expect(mixed.videoId, 'v1');
    expect(mixed.playlistId, 'PL99');

    final live = parseYoutubeUrl('https://www.youtube.com/live/lv123456');
    expect(live.kind, YoutubeUrlKind.video);
    expect(live.videoId, 'lv123456');

    expect(() => parseYoutubeUrl('https://example.com/foo'), throwsFormatException);
    expect(() => parseYoutubeUrl('https://evil-youtube.com/watch?v=abc123'), throwsFormatException);
    expect(() => parseYoutubeUrl('https://youtu.be.attacker.com/abc123'), throwsFormatException);
  });

  test('selectBestMp4Plan prefers H.264 + AAC under preferredHeight and falls back to muxed', () {
    final plan = selectBestMp4Plan(
      videoOnlyStreams: [
        YoutubeStreamRef(
          url: Uri.parse('https://example.com/v1080-vp9'),
          sizeBytes: 500,
          isMuxed: false,
          qualityLabel: '1080p',
          containerName: 'webm',
          codec: 'vp9',
          videoHeight: 1080,
        ),
        YoutubeStreamRef(
          url: Uri.parse('https://example.com/v1080-avc'),
          sizeBytes: 400,
          isMuxed: false,
          qualityLabel: '1080p',
          containerName: 'mp4',
          codec: 'avc1.640028',
          videoHeight: 1080,
        ),
        YoutubeStreamRef(
          url: Uri.parse('https://example.com/v720-avc'),
          sizeBytes: 250,
          isMuxed: false,
          qualityLabel: '720p',
          containerName: 'mp4',
          codec: 'avc1.4d401f',
          videoHeight: 720,
        ),
      ],
      audioOnlyStreams: [
        YoutubeStreamRef(
          url: Uri.parse('https://example.com/a-opus'),
          sizeBytes: 90,
          isMuxed: false,
          qualityLabel: '160kbps',
          containerName: 'webm',
          codec: 'opus',
        ),
        YoutubeStreamRef(
          url: Uri.parse('https://example.com/a-aac'),
          sizeBytes: 80,
          isMuxed: false,
          qualityLabel: '128kbps',
          containerName: 'mp4',
          codec: 'mp4a.40.2',
        ),
      ],
      muxedStreams: [
        YoutubeStreamRef(
          url: Uri.parse('https://example.com/muxed'),
          sizeBytes: 120,
          isMuxed: true,
          qualityLabel: '360p',
          containerName: 'mp4',
          codec: 'avc1.42001E',
          videoHeight: 360,
        ),
      ],
      preferredHeight: 720,
    );
    expect(plan.isMuxedFallback, isFalse);
    expect(plan.videoStream.qualityLabel, '720p');
    expect(plan.audioStream?.containerName, 'mp4');
    expect(plan.totalBytes, 330);

    final fallback = selectBestMp4Plan(
      videoOnlyStreams: const [],
      audioOnlyStreams: const [],
      muxedStreams: [
        YoutubeStreamRef(
          url: Uri.parse('https://example.com/muxed'),
          sizeBytes: 120,
          isMuxed: true,
          qualityLabel: '360p',
          containerName: 'mp4',
          codec: 'avc1',
          videoHeight: 360,
        ),
      ],
      preferredHeight: 1080,
    );
    expect(fallback.isMuxedFallback, isTrue);
    expect(fallback.audioStream, isNull);
  });

  test('runWithFallback tries candidates in order and recovers from 403', () async {
    final attempts = <String>[];
    final result = await runWithFallback<String, String>(
      ['androidVr', 'ios', 'androidSdkless'],
      (client) async {
        attempts.add(client);
        if (client != 'ios') {
          throw YoutubeExplodeException('Video X returned 403 (stream: 18)');
        }
        return 'ok-from-$client';
      },
    );
    expect(result, 'ok-from-ios');
    expect(attempts, ['androidVr', 'ios']);
  });

  test('runWithFallback rethrows last error and stops immediately on cancel', () async {
    final attempts = <String>[];
    await expectLater(
      runWithFallback<String, String>(
        ['c1', 'c2', 'c3'],
        (c) async {
          attempts.add(c);
          throw YoutubeExplodeException('fail-$c');
        },
      ),
      throwsA(isA<YoutubeExplodeException>().having(
        (e) => e.message,
        'message',
        'fail-c3',
      )),
    );
    expect(attempts, ['c1', 'c2', 'c3']);

    final cancelAttempts = <String>[];
    await expectLater(
      runWithFallback<String, String>(
        ['c1', 'c2'],
        (c) async {
          cancelAttempts.add(c);
          throw const YoutubeCancelledException();
        },
      ),
      throwsA(isA<YoutubeCancelledException>()),
    );
    expect(cancelAttempts, ['c1']);
  });

  test('kYoutubeManifestFallbackChain prefers androidVr and includes ios and androidSdkless', () {
    expect(kYoutubeManifestFallbackChain.first.clients, [YoutubeApiClient.androidVr]);
    final allClients = kYoutubeManifestFallbackChain.expand((s) => s.clients).toSet();
    expect(allClients, contains(YoutubeApiClient.ios));
    expect(allClients, contains(YoutubeApiClient.androidSdkless));
  });

  test('resolveParsedYoutubeScope and canonicalizeYoutubeUrl handle mixed, tracking params, and shorts', () {
    // Watch with tracking params
    expect(
      canonicalizeYoutubeUrl(
        'https://www.youtube.com/watch?v=abc123&si=track&pp=xyz&feature=share&t=30',
      ),
      'https://www.youtube.com/watch?v=abc123',
    );

    // youtu.be
    expect(
      canonicalizeYoutubeUrl('https://youtu.be/xyz789?si=abc'),
      'https://www.youtube.com/watch?v=xyz789',
    );

    // Shorts
    expect(
      canonicalizeYoutubeUrl('https://www.youtube.com/shorts/sh001?feature=share'),
      'https://www.youtube.com/watch?v=sh001',
    );

    // Playlist
    expect(
      canonicalizeYoutubeUrl('https://www.youtube.com/playlist?list=PL12345&si=abc'),
      'https://www.youtube.com/playlist?list=PL12345',
    );

    // Mixed defaults to videoOnly and NEVER drops the selected videoId
    const mixedUrl = 'https://www.youtube.com/watch?v=selVid&list=PL99&index=4&si=trk';
    final parsedMixed = parseYoutubeUrl(mixedUrl);
    final videoScoped = resolveParsedYoutubeScope(parsedMixed);
    expect(videoScoped.kind, YoutubeUrlKind.video);
    expect(videoScoped.videoId, 'selVid');
    expect(videoScoped.playlistId, isNull);
    expect(
      canonicalizeYoutubeUrl(mixedUrl),
      'https://www.youtube.com/watch?v=selVid',
    );

    // Mixed with explicit playlist scope
    final plScoped = resolveParsedYoutubeScope(
      parsedMixed,
      mixedScope: YoutubeMixedScope.playlist,
    );
    expect(plScoped.kind, YoutubeUrlKind.playlist);
    expect(plScoped.playlistId, 'PL99');
    expect(plScoped.videoId, isNull);
    expect(
      canonicalizeYoutubeUrl(mixedUrl, mixedScope: YoutubeMixedScope.playlist),
      'https://www.youtube.com/playlist?list=PL99',
    );

    // Invalid URL throws
    expect(() => canonicalizeYoutubeUrl('https://example.com/nope'), throwsFormatException);
  });
}
