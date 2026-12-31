import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../models/reading_progress.dart';
import '../../models/vault_entry.dart';
import '../../models/video_player_preferences.dart';
import '../../providers/app_settings_provider.dart';
import '../../services/index_db.dart';
import '../../services/offline_thumbnail_service.dart';
import '../../utils/file_viewer_kind.dart';
import '../../widgets/readers/pro_video_controls_overlay.dart';

enum StreamRecovery { retry, download }

/// Resumable in-app pro cinema video player wrapping `media_kit`.
///
/// Accepts either a local `'file://...'` URI or a loopback HTTP stream URI
/// (e.g. `'http://127.0.0.1:<port>/...'`).
class VideoPlayerScreen extends StatefulWidget {
  final int chatId;
  final VaultEntry entry;
  final String mediaUri;
  final bool streaming;
  final String? localSourcePath;
  final OfflineThumbnailService? thumbnailService;
  final IndexDb progressDb;
  final String? displayTitle;
  final Future<void> Function()? onDisposeAsync;

  const VideoPlayerScreen({
    super.key,
    required this.chatId,
    required this.entry,
    required this.mediaUri,
    this.streaming = false,
    this.localSourcePath,
    this.thumbnailService,
    required this.progressDb,
    this.displayTitle,
    this.onDisposeAsync,
  });

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  static const int _resumeEndMarginMs = 3000;
  static const Duration _saveInterval = Duration(seconds: 5);

  Player? _player;
  VideoController? _controller;
  final GlobalKey _videoRepaintKey = GlobalKey();
  final List<StreamSubscription<dynamic>> _subs = <StreamSubscription<dynamic>>[];
  Timer? _saveTimer;

  int _savedPositionMs = 0;
  bool _didResumeSeek = false;
  bool _isLandscapeLocked = false;
  String? _error;

  VideoPlayerPreferences _prefs = const VideoPlayerPreferences();
  ProVideoPlaybackState _playbackState = const ProVideoPlaybackState(
    playing: false,
    buffering: true,
    position: Duration.zero,
    duration: Duration.zero,
    buffered: Duration.zero,
    volume: 100.0,
    speed: 1.0,
  );

  bool get _isMobilePlatform => Platform.isAndroid || Platform.isIOS;

  @override
  void initState() {
    super.initState();
    if (_isMobilePlatform) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    }
    _initPlayer();
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  void _syncPlaybackState(Player player) {
    if (!mounted) return;
    final audioTracks = player.state.tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .map(
          (t) => ProVideoTrackOption(
            id: t.id,
            label: _trackLabel(t.title, t.language, t.id),
          ),
        )
        .toList();
    final subtitleTracks = player.state.tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .map(
          (t) => ProVideoTrackOption(
            id: t.id,
            label: _trackLabel(t.title, t.language, t.id),
          ),
        )
        .toList();
    final activeSubId = player.state.track.subtitle.id;
    setState(() {
      _playbackState = ProVideoPlaybackState(
        playing: player.state.playing,
        buffering: player.state.buffering,
        position: player.state.position,
        duration: player.state.duration,
        buffered: player.state.buffer,
        volume: player.state.volume,
        speed: player.state.rate,
        audioTracks: audioTracks,
        activeAudioId: player.state.track.audio.id,
        subtitleTracks: subtitleTracks,
        activeSubtitleId:
            (activeSubId == 'no' || activeSubId == 'auto') ? null : activeSubId,
      );
    });
  }

  String _trackLabel(String? title, String? language, String id) {
    final parts = <String>[
      if (title != null && title.trim().isNotEmpty) title.trim(),
      if (language != null && language.trim().isNotEmpty)
        language.trim().toUpperCase(),
    ];
    return parts.isEmpty ? 'Track $id' : parts.join(' · ');
  }

  Future<void> _initPlayer() async {
    Player? localPlayer;
    try {
      final saved = await widget.progressDb.getReadingProgress(
        widget.chatId,
        widget.entry.messageId,
      );
      final savedPrefs = await widget.progressDb.getVideoPlayerPreferences();
      if (!mounted) return;
      _savedPositionMs = saved?.positionInt ?? 0;
      _prefs = savedPrefs;

      MediaKit.ensureInitialized();
      final player = widget.streaming
          ? Player(configuration: const PlayerConfiguration(bufferSize: 8 * 1024 * 1024))
          : Player();
      localPlayer = player;
      final controller = VideoController(player);

      _subs
        ..add(
          player.stream.duration.listen((duration) {
            if (!_didResumeSeek && duration > Duration.zero) {
              _didResumeSeek = true;
              if (_savedPositionMs > 0 &&
                  _savedPositionMs <
                      duration.inMilliseconds - _resumeEndMarginMs) {
                unawaited(
                  player.seek(Duration(milliseconds: _savedPositionMs)),
                );
              }
            }
            _syncPlaybackState(player);
          }),
        )
        ..add(
          player.stream.playing.listen((playing) {
            unawaited(_setWakelock(playing));
            _syncPlaybackState(player);
          }),
        )
        ..add(player.stream.buffering.listen((_) => _syncPlaybackState(player)))
        ..add(player.stream.position.listen((_) => _syncPlaybackState(player)))
        ..add(player.stream.buffer.listen((_) => _syncPlaybackState(player)))
        ..add(player.stream.volume.listen((_) => _syncPlaybackState(player)))
        ..add(player.stream.rate.listen((_) => _syncPlaybackState(player)))
        ..add(player.stream.tracks.listen((_) => _syncPlaybackState(player)))
        ..add(player.stream.track.listen((_) => _syncPlaybackState(player)))
        ..add(
          player.stream.error.listen((message) {
            if (message.isEmpty) return;
            debugPrint('[VideoPlayer] $message');
            if (!mounted) return;
            setState(() {
              _error = message;
            });
          }),
        );

      await player.open(Media(widget.mediaUri));
      if (!mounted) {
        await player.dispose();
        return;
      }
      if ((_prefs.playbackSpeed - 1.0).abs() > 0.01) {
        unawaited(player.setRate(_prefs.playbackSpeed));
      }

      _saveTimer = Timer.periodic(_saveInterval, (_) {
        unawaited(_persistProgress());
      });

      setState(() {
        _player = player;
        _controller = controller;
      });
      _syncPlaybackState(player);
      _ensurePlaybackThumbnail(player, controller);
    } catch (e) {
      if (localPlayer != null && _player == null) {
        unawaited(localPlayer.dispose());
      }
      if (!mounted) return;
      setState(() {
        _error = '$e';
      });
    }
  }

  OfflineThumbnailService? _resolveThumbService() {
    try {
      return context.read<OfflineThumbnailService?>();
    } catch (_) {
      return null;
    }
  }

  void _ensurePlaybackThumbnail(Player player, VideoController controller) {
    final service = widget.thumbnailService ?? _resolveThumbService();
    if (service == null) return;
    unawaited(
      service.ensurePlaybackThumbnail(
        chatId: widget.chatId,
        messageId: widget.entry.messageId,
        offlinePath:
            widget.localSourcePath ?? _localFilePathFromUri(widget.mediaUri),
        isEncrypted: widget.entry.isEncrypted,
        capture: () => _captureLiveThumbnailWhenReady(player, controller),
      ),
    );
  }

  Future<Uint8List?> _captureLiveThumbnailWhenReady(
    Player player,
    VideoController controller,
  ) async {
    if (!mounted) return null;
    try {
      await controller.waitUntilFirstFrameRendered.timeout(
        const Duration(seconds: 6),
      );
    } catch (_) {}
    if (!mounted) return null;
    try {
      await player.stream.position
          .firstWhere((pos) => pos > Duration.zero)
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (!mounted) return null;
    var shot = await player
        .screenshot(format: 'image/jpeg')
        .timeout(const Duration(seconds: 4));
    if ((shot == null || shot.isEmpty) && mounted) {
      await Future<void>.delayed(const Duration(milliseconds: 450));
      if (!mounted) return null;
      shot = await player
          .screenshot(format: 'image/jpeg')
          .timeout(const Duration(seconds: 4));
      if ((shot == null || shot.isEmpty) && mounted) {
        shot = await player.screenshot().timeout(const Duration(seconds: 4));
      }
    }
    if ((shot == null || shot.isEmpty) && Platform.isAndroid && mounted) {
      shot = await OfflineThumbnailService.tryExtractNativeVideoThumbnail(
        widget.mediaUri,
      );
    }
    if ((shot == null || shot.isEmpty) && mounted) {
      shot = await _captureVideoRepaintBoundary();
    }
    return mounted ? shot : null;
  }

  Future<Uint8List?> _captureVideoRepaintBoundary() async {
    final boundary = _videoRepaintKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;
    if (boundary == null || !boundary.hasSize) return null;
    ui.Image? image;
    try {
      image = await boundary.toImage(pixelRatio: 0.35);
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) return null;
      final buf = rgba.buffer.asUint8List();
      var nonBlackPixels = 0;
      final step = (buf.length ~/ 512).clamp(4, 256) & ~3;
      for (var i = 0; i + 3 < buf.length; i += (step == 0 ? 4 : step)) {
        final r = buf[i];
        final g = buf[i + 1];
        final b = buf[i + 2];
        final a = buf[i + 3];
        if (a > 0 && (r > 12 || g > 12 || b > 12)) {
          nonBlackPixels++;
          if (nonBlackPixels >= 16) break;
        }
      }
      if (nonBlackPixels < 16) return null;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      return png?.buffer.asUint8List();
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
    }
  }

  String _localFilePathFromUri(String uri) {
    if (uri.startsWith('file://')) {
      try {
        return Uri.parse(uri).toFilePath();
      } catch (_) {
        return uri.substring('file://'.length);
      }
    }
    return uri;
  }

  Future<void> _persistProgress() async {
    final player = _player;
    if (player == null) return;
    final durationMs = player.state.duration.inMilliseconds;
    if (durationMs <= 0) return;
    final positionMs =
        player.state.position.inMilliseconds.clamp(0, durationMs);
    final progress = ReadingProgress.compute(
      chatId: widget.chatId,
      messageId: widget.entry.messageId,
      kind: ViewerKind.video,
      positionInt: positionMs,
      totalInt: durationMs,
    );
    await widget.progressDb.upsertReadingProgress(progress);
  }

  void _updatePreferences(VideoPlayerPreferences next) {
    setState(() => _prefs = next);
    unawaited(widget.progressDb.setVideoPlayerPreferences(next));
  }

  void _toggleOrientation() {
    if (!_isMobilePlatform) return;
    _isLandscapeLocked = !_isLandscapeLocked;
    if (_isLandscapeLocked) {
      unawaited(
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
      );
    } else {
      unawaited(
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
        ]),
      );
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    unawaited(_setWakelock(false));
    if (_isMobilePlatform) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(SystemChrome.setPreferredOrientations(const []));
    }
    final player = _player;
    final onDisposeAsync = widget.onDisposeAsync;
    if (player != null) {
      final durationMs = player.state.duration.inMilliseconds;
      if (durationMs > 0) {
        final positionMs =
            player.state.position.inMilliseconds.clamp(0, durationMs);
        unawaited(
          widget.progressDb.upsertReadingProgress(
            ReadingProgress.compute(
              chatId: widget.chatId,
              messageId: widget.entry.messageId,
              kind: ViewerKind.video,
              positionInt: positionMs,
              totalInt: durationMs,
            ),
          ),
        );
      }
      final disposeFuture = player.dispose();
      if (onDisposeAsync != null) {
        unawaited(disposeFuture.whenComplete(onDisposeAsync));
      } else {
        unawaited(disposeFuture);
      }
    } else if (onDisposeAsync != null) {
      unawaited(onDisposeAsync());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final title = widget.displayTitle ?? widget.entry.displayName;

    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Center(
          child: Card(
            margin: const EdgeInsets.all(24),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 48,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    settings.t('reader_video_error_title'),
                    style: theme.textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  if (widget.streaming) ...[
                    Text(
                      _error!,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(context, StreamRecovery.retry),
                          child: Text(settings.t('transfer_retry')),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(context, StreamRecovery.download),
                          child: Text(settings.t('action_download')),
                        ),
                      ],
                    ),
                  ]
                  else
                    Text(
                      _error!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final controller = _controller;
    final player = _player;
    return Scaffold(
      backgroundColor: Colors.black,
      body: controller == null || player == null
          ? const Center(
              child: CircularProgressIndicator(color: Colors.white),
            )
          : Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  key: _videoRepaintKey,
                  child: Video(
                    controller: controller,
                    controls: NoVideoControls,
                    fit: _prefs.fitMode.boxFit,
                  ),
                ),
                ProVideoControlsOverlay(
                  title: title,
                  isEncrypted: widget.entry.isEncrypted,
                  state: _playbackState,
                  preferences: _prefs,
                  onBack: () => Navigator.of(context).maybePop(),
                  onTogglePlay: () => unawaited(player.playOrPause()),
                  onSeek: (target) => unawaited(player.seek(target)),
                  onVolumeChange: (vol) => unawaited(player.setVolume(vol)),
                  onSpeedChange: (speed) => unawaited(player.setRate(speed)),
                  onPreferencesChanged: _updatePreferences,
                  onSelectAudioTrack: (id) {
                    final match = player.state.tracks.audio
                        .where((t) => t.id == id)
                        .firstOrNull;
                    if (match != null) {
                      unawaited(player.setAudioTrack(match));
                    }
                  },
                  onSelectSubtitleTrack: (id) {
                    if (id == null) {
                      unawaited(player.setSubtitleTrack(SubtitleTrack.no()));
                      return;
                    }
                    final match = player.state.tracks.subtitle
                        .where((t) => t.id == id)
                        .firstOrNull;
                    if (match != null) {
                      unawaited(player.setSubtitleTrack(match));
                    }
                  },
                  onToggleOrientation: _toggleOrientation,
                ),
              ],
            ),
    );
  }
}
