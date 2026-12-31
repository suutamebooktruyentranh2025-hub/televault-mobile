import 'package:flutter/services.dart';

/// Zero-reencode passthrough MP4 muxer combining separate video + audio tracks.
abstract class MediaMuxer {
  Future<void> muxMp4({
    required String videoPath,
    required String audioPath,
    required String outputPath,
  });
}

/// Platform MethodChannel implementation backed by:
/// - iOS / macOS: `AVMutableComposition` + `AVAssetExportSession(Passthrough)`
/// (Android uses `youtubedl-android` with bundled `ffmpeg` instead.)
class MethodChannelMediaMuxer implements MediaMuxer {
  static const MethodChannel _channel =
      MethodChannel('com.televault.televault/media_muxer');

  const MethodChannelMediaMuxer();

  @override
  Future<void> muxMp4({
    required String videoPath,
    required String audioPath,
    required String outputPath,
  }) async {
    await _channel.invokeMethod<void>('muxMp4', <String, String>{
      'videoPath': videoPath,
      'audioPath': audioPath,
      'outputPath': outputPath,
    });
  }
}
