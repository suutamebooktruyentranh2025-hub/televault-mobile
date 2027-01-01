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
import '../../models/video_overlay_controller.dart';
import '../../models/video_player_preferences.dart';
import '../../providers/app_settings_provider.dart';
import '../../services/index_db.dart';
import '../../services/offline_thumbnail_service.dart';
import '../../utils/file_viewer_kind.dart';
import '../../utils/video_playback_resume.dart';
import '../../utils/video_subtitle_discovery.dart';
import '../../utils/video_subtitle_style.dart';
import '../../widgets/readers/pro_video_controls_overlay.dart';

export '../../models/video_overlay_controller.dart'
    show StreamRecovery, VideoPresentationMode;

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
  final List<ExternalSubtitleCandidate> externalSubtitles;
  final Future<String?> Function(ExternalSubtitleCandidate candidate)?
      onLoadExternalSubtitle;
  final Future<void> Function()? onDisposeAsync;
  final VideoPresentationMode presentationMode;
  final VoidCallback? onMinimize;
  final VoidCallback? onExpand;
  final VoidCallback? onEnterFullscreen;
  final VoidCallback? onExitFullscreen;
  final VoidCallback? onClose;
  final List<VaultEntry> siblingVideos;
  final ValueChanged<VaultEntry>? onSelectSiblingVideo;
  final ValueChanged<StreamRecovery>? onStreamRecovery;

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
    this.externalSubtitles = const <ExternalSubtitleCandidate>[],
    this.onLoadExternalSubtitle,
    this.onDisposeAsync,
    this.presentationMode = VideoPresentationMode.fullscreen,
    this.onMinimize,
    this.onExpand,
    this.onEnterFullscreen,
    this.onExitFullscreen,
    this.onClose,
    this.siblingVideos = const <VaultEntry>[],
    this.onSelectSiblingVideo,
    this.onStreamRecovery,
  });

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen>
    with WidgetsBindingObserver {
  static const Duration _saveInterval = Duration(seconds: 3);

  Player? _player;
  VideoController? _controller;
  final GlobalKey _videoRepaintKey = GlobalKey();
  final List<StreamSubscription<dynamic>> _subs = <StreamSubscription<dynamic>>[];
  Timer? _saveTimer;

  int _targetResumeMs = 0;
  bool _resumeSettled = false;
  bool _didFallbackSeek = false;
  bool _didShowResumeNotice = false;
  bool _userHasSeeked = false;
  bool _isCompleted = false;
  int _lastKnownPositionMs = 0;
  int _lastKnownDurationMs = 0;
  bool _wasPlaying = false;
  bool _isLandscapeLocked = false;
  String? _error;

  final Map<String, String> _externalMpvTrackIds = <String, String>{};
  String? _activeExternalSubtitleId;
  String? _loadingExternalSubtitleId;
  String? _pendingExternalCandidateId;
  Set<String> _mpvTrackIdsBeforeAdd = const <String>{};
  bool _didAutoLoadSubtitle = false;
  bool _userSelectedSubtitle = false;
  int _externalLoadSeq = 0;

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

  double _miniDragDy = 0.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _applySystemUiForMode(widget.presentationMode);
    _initPlayer();
  }

  @override
  void didUpdateWidget(covariant VideoPlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.presentationMode != widget.presentationMode) {
      _applySystemUiForMode(widget.presentationMode);
    }
  }

  void _applySystemUiForMode(VideoPresentationMode mode) {
    if (!_isMobilePlatform) return;
    if (mode == VideoPresentationMode.fullscreen) {
      _isLandscapeLocked = true;
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
      if (widget.onEnterFullscreen != null || widget.onExitFullscreen != null) {
        unawaited(
          SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]),
        );
      }
    } else {
      _isLandscapeLocked = false;
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(SystemChrome.setPreferredOrientations(const []));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_persistProgress());
    }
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

  static const String _externalTrackPrefix = 'ext:';

  void _syncPlaybackState(Player player) {
    if (!mounted) return;
    final rawSubTracks = player.state.tracks.subtitle;
    final pendingCandidateId = _pendingExternalCandidateId;
    if (pendingCandidateId != null) {
      for (final t in rawSubTracks) {
        if (t.id == 'auto' || t.id == 'no' || t.uri) continue;
        if (!_mpvTrackIdsBeforeAdd.contains(t.id) &&
            !_externalMpvTrackIds.values.contains(t.id)) {
          _externalMpvTrackIds[pendingCandidateId] = t.id;
          _pendingExternalCandidateId = null;
          break;
        }
      }
    }

    final audioTracks = player.state.tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .map(
          (t) => ProVideoTrackOption(
            id: t.id,
            label: _trackLabel(t.title, t.language, t.id),
          ),
        )
        .toList();
    final externalMpvIds = _externalMpvTrackIds.values.toSet();
    final embeddedSubtitleTracks = rawSubTracks
        .where(
          (t) =>
              t.id != 'auto' &&
              t.id != 'no' &&
              !t.uri &&
              !externalMpvIds.contains(t.id),
        )
        .map(
          (t) => ProVideoTrackOption(
            id: t.id,
            label: _trackLabel(t.title, t.language, t.id),
          ),
        )
        .toList();
    final externalSubtitleOptions = widget.externalSubtitles
        .map(
          (c) => ProVideoTrackOption(
            id: '$_externalTrackPrefix${c.id}',
            label: c.label,
          ),
        )
        .toList();
    final rawActiveSubId = player.state.track.subtitle.id;
    final String? activeSubtitleId;
    if (_activeExternalSubtitleId != null) {
      activeSubtitleId = '$_externalTrackPrefix$_activeExternalSubtitleId';
    } else if (rawActiveSubId == 'no' ||
        rawActiveSubId == 'auto' ||
        externalMpvIds.contains(rawActiveSubId)) {
      activeSubtitleId = null;
    } else {
      activeSubtitleId = rawActiveSubId;
    }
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
        subtitleTracks: [
          ...embeddedSubtitleTracks,
          ...externalSubtitleOptions,
        ],
        activeSubtitleId: activeSubtitleId,
        loadingSubtitleId: _loadingExternalSubtitleId != null
            ? '$_externalTrackPrefix$_loadingExternalSubtitleId'
            : null,
      );
    });
  }

  Future<void> _selectExternalSubtitle(
    ExternalSubtitleCandidate candidate, {
    required bool userInitiated,
  }) async {
    final player = _player;
    if (player == null || !mounted) return;
    if (userInitiated) {
      _userSelectedSubtitle = true;
    } else if (_userSelectedSubtitle) {
      return;
    }

    final seq = ++_externalLoadSeq;
    _pendingExternalCandidateId = null;

    final existingMpvId = _externalMpvTrackIds[candidate.id];
    if (existingMpvId != null) {
      final existingTrack = player.state.tracks.subtitle
          .where((t) => t.id == existingMpvId)
          .firstOrNull;
      if (existingTrack != null) {
        if (!mounted || seq != _externalLoadSeq) return;
        setState(() {
          _activeExternalSubtitleId = candidate.id;
          _loadingExternalSubtitleId = null;
        });
        await player.setSubtitleTrack(existingTrack);
        if (mounted) _syncPlaybackState(player);
        return;
      } else {
        _externalMpvTrackIds.remove(candidate.id);
      }
    }

    setState(() {
      _loadingExternalSubtitleId = candidate.id;
    });
    _syncPlaybackState(player);

    String? localPath;
    try {
      final loader = widget.onLoadExternalSubtitle;
      localPath = loader != null
          ? await loader(candidate)
          : candidate.localPath;
    } catch (e) {
      debugPrint('[VideoPlayer] external subtitle load failed: $e');
      localPath = null;
    }

    if (!mounted ||
        seq != _externalLoadSeq ||
        (!userInitiated && _userSelectedSubtitle)) {
      return;
    }

    if (localPath == null || localPath.isEmpty || !File(localPath).existsSync()) {
      setState(() {
        if (_loadingExternalSubtitleId == candidate.id) {
          _loadingExternalSubtitleId = null;
        }
      });
      _syncPlaybackState(player);
      if (userInitiated && mounted) {
        final settings = context.read<AppSettingsProvider>();
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(settings.t('video_pro_subtitle_load_failed')),
          ),
        );
      }
      return;
    }

    try {
      _mpvTrackIdsBeforeAdd =
          player.state.tracks.subtitle.map((t) => t.id).toSet();
      _pendingExternalCandidateId = candidate.id;
      await player.setSubtitleTrack(
        SubtitleTrack.uri(
          Uri.file(localPath).toString(),
          title: candidate.label,
          language: candidate.languageCode,
        ),
      );
      if (!mounted || seq != _externalLoadSeq) return;
      setState(() {
        _activeExternalSubtitleId = candidate.id;
        _loadingExternalSubtitleId = null;
      });
      _syncPlaybackState(player);
    } catch (e) {
      _pendingExternalCandidateId = null;
      debugPrint('[VideoPlayer] setSubtitleTrack failed: $e');
      if (!mounted || seq != _externalLoadSeq) return;
      setState(() {
        if (_loadingExternalSubtitleId == candidate.id) {
          _loadingExternalSubtitleId = null;
        }
      });
      _syncPlaybackState(player);
      if (userInitiated && mounted) {
        final settings = context.read<AppSettingsProvider>();
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(settings.t('video_pro_subtitle_load_failed')),
          ),
        );
      }
    }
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
      _targetResumeMs = saved == null
          ? 0
          : resolveResumePositionMs(
              savedPositionMs: saved.positionInt,
              savedDurationMs: saved.totalInt,
            );
      _resumeSettled = _targetResumeMs == 0;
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
            if (duration > Duration.zero) {
              _lastKnownDurationMs = duration.inMilliseconds;
              if (_targetResumeMs > 0 &&
                  !_resumeSettled &&
                  _targetResumeMs >=
                      duration.inMilliseconds - kVideoResumeEndMarginMs) {
                _resumeSettled = true;
              }
              if (!_didAutoLoadSubtitle) {
                _didAutoLoadSubtitle = true;
                final best = widget.externalSubtitles
                    .where((c) => c.shouldAutoSelect)
                    .firstOrNull;
                if (best != null && !_userSelectedSubtitle) {
                  unawaited(_selectExternalSubtitle(best, userInitiated: false));
                }
              }
            }
            _syncPlaybackState(player);
          }),
        )
        ..add(
          player.stream.playing.listen((playing) {
            if (_wasPlaying && !playing) {
              unawaited(_persistProgress());
            }
            _wasPlaying = playing;
            unawaited(_setWakelock(playing));
            _syncPlaybackState(player);
          }),
        )
        ..add(
          player.stream.completed.listen((completed) {
            _isCompleted = completed;
            if (completed) {
              unawaited(_persistProgress(completedOverride: true));
            }
          }),
        )
        ..add(player.stream.buffering.listen((_) => _syncPlaybackState(player)))
        ..add(
          player.stream.position.listen((position) {
            final posMs = position.inMilliseconds;
            if (posMs > 0 || _userHasSeeked) {
              _lastKnownPositionMs = posMs;
            }
            if (_targetResumeMs > 0 && !_resumeSettled) {
              if ((posMs - _targetResumeMs).abs() <=
                  kVideoResumeSeekToleranceMs) {
                _resumeSettled = true;
                _showResumeNoticeIfNeeded(player);
              } else if (!_didFallbackSeek &&
                  _lastKnownDurationMs > 0 &&
                  posMs > 0 &&
                  shouldApplyFallbackSeek(
                    targetResumeMs: _targetResumeMs,
                    currentPositionMs: posMs,
                    durationMs: _lastKnownDurationMs,
                    userHasSeeked: _userHasSeeked,
                  )) {
                _didFallbackSeek = true;
                unawaited(player.seek(Duration(milliseconds: _targetResumeMs)));
              }
            }
            _syncPlaybackState(player);
          }),
        )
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

      await player.open(
        Media(
          widget.mediaUri,
          start: _targetResumeMs > 0
              ? Duration(milliseconds: _targetResumeMs)
              : null,
        ),
      );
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

  void _showResumeNoticeIfNeeded(Player player) {
    if (_targetResumeMs < kVideoResumeMinToastMs ||
        _didShowResumeNotice ||
        !mounted) {
      return;
    }
    _didShowResumeNotice = true;
    final settings = context.read<AppSettingsProvider>();
    final formatted =
        formatVideoDuration(Duration(milliseconds: _targetResumeMs));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
        content: Text(
          settings.t('video_pro_resumed_from', {'position': formatted}),
        ),
        action: SnackBarAction(
          label: settings.t('video_pro_start_over'),
          onPressed: () {
            _userHasSeeked = true;
            _resumeSettled = true;
            _isCompleted = false;
            _lastKnownPositionMs = 0;
            unawaited(player.seek(Duration.zero));
            unawaited(_persistProgress(positionOverrideMs: 0));
          },
        ),
      ),
    );
  }

  Future<void> _handleBack() async {
    await _persistProgress();
    if (!mounted) return;
    await Navigator.of(context).maybePop();
  }

  Future<void> _persistProgress({
    int? positionOverrideMs,
    bool completedOverride = false,
  }) async {
    final player = _player;
    final durationMs = (player != null && player.state.duration.inMilliseconds > 0)
        ? player.state.duration.inMilliseconds
        : _lastKnownDurationMs;
    if (durationMs <= 0) return;

    final rawPositionMs = positionOverrideMs ??
        ((player != null && player.state.position.inMilliseconds > 0)
            ? player.state.position.inMilliseconds
            : _lastKnownPositionMs);

    final completed = completedOverride || _isCompleted;
    if (!completed &&
        !shouldPersistPlaybackPosition(
          positionMs: rawPositionMs,
          durationMs: durationMs,
          pendingResumeMs: _targetResumeMs,
          resumeSettled: _resumeSettled,
          userHasSeeked: _userHasSeeked,
        )) {
      return;
    }

    final persistedMs = computePersistedPositionMs(
      positionMs: rawPositionMs,
      durationMs: durationMs,
      completed: completed,
    );
    final progress = ReadingProgress.compute(
      chatId: widget.chatId,
      messageId: widget.entry.messageId,
      kind: ViewerKind.video,
      positionInt: persistedMs,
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
    WidgetsBinding.instance.removeObserver(this);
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
    unawaited(_persistProgress());
    if (player != null) {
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

  Widget _buildVideoSurface(VideoController controller) {
    return RepaintBoundary(
      key: _videoRepaintKey,
      child: Video(
        controller: controller,
        controls: NoVideoControls,
        fit: _prefs.fitMode.boxFit,
        subtitleViewConfiguration: buildVideoSubtitleViewConfiguration(_prefs),
      ),
    );
  }

  Widget _buildControlsOverlay(
    Player player,
    String title, {
    required bool isFullscreen,
    required VoidCallback onBack,
    required VoidCallback onToggleOrientation,
    VoidCallback? onSwipeUpFullscreen,
    VoidCallback? onSwipeDownExit,
  }) {
    return ProVideoControlsOverlay(
      title: title,
      isEncrypted: widget.entry.isEncrypted,
      isFullscreen: isFullscreen,
      state: _playbackState,
      preferences: _prefs,
      onBack: onBack,
      onTogglePlay: () => unawaited(player.playOrPause()),
      onSeek: (target) {
        _userHasSeeked = true;
        _resumeSettled = true;
        _isCompleted = false;
        _lastKnownPositionMs = target.inMilliseconds;
        unawaited(player.seek(target));
        unawaited(
          _persistProgress(positionOverrideMs: target.inMilliseconds),
        );
      },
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
          _userSelectedSubtitle = true;
          _externalLoadSeq++;
          _pendingExternalCandidateId = null;
          setState(() {
            _activeExternalSubtitleId = null;
            _loadingExternalSubtitleId = null;
          });
          unawaited(player.setSubtitleTrack(SubtitleTrack.no()));
          _syncPlaybackState(player);
          return;
        }
        if (id.startsWith(_externalTrackPrefix)) {
          final candidateId = id.substring(_externalTrackPrefix.length);
          final candidate = widget.externalSubtitles
              .where((c) => c.id == candidateId)
              .firstOrNull;
          if (candidate != null) {
            unawaited(
              _selectExternalSubtitle(
                candidate,
                userInitiated: true,
              ),
            );
          }
          return;
        }
        final match = player.state.tracks.subtitle
            .where((t) => t.id == id)
            .firstOrNull;
        if (match != null) {
          _userSelectedSubtitle = true;
          _externalLoadSeq++;
          _pendingExternalCandidateId = null;
          setState(() {
            _activeExternalSubtitleId = null;
            _loadingExternalSubtitleId = null;
          });
          unawaited(player.setSubtitleTrack(match));
          _syncPlaybackState(player);
        }
      },
      onToggleOrientation: onToggleOrientation,
      onSwipeUpFullscreen: onSwipeUpFullscreen,
      onSwipeDownExit: onSwipeDownExit,
    );
  }

  Future<void> _closeOverlay() async {
    await _persistProgress();
    widget.onClose?.call();
  }

  void _triggerRecovery(StreamRecovery action) {
    final cb = widget.onStreamRecovery;
    if (cb != null) {
      cb(action);
    } else {
      Navigator.pop(context, action);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final title = widget.displayTitle ?? widget.entry.displayName;
    final controller = _controller;
    final player = _player;

    if (_error != null) {
      if (widget.presentationMode == VideoPresentationMode.mini) {
        return Material(
          elevation: 6,
          borderRadius: BorderRadius.circular(12),
          color: cs.errorContainer,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.error_outline, color: cs.onErrorContainer),
            title: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: cs.onErrorContainer),
            ),
            trailing: IconButton(
              icon: Icon(Icons.close_rounded, color: cs.onErrorContainer),
              onPressed: () => unawaited(_closeOverlay()),
            ),
            onTap: widget.onExpand,
          ),
        );
      }
      return Scaffold(
        appBar: AppBar(
          leading: widget.onClose != null
              ? IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => unawaited(_closeOverlay()),
                )
              : null,
          title: Text(title),
        ),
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
                    color: cs.error,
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
                        color: cs.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        TextButton(
                          onPressed: () => _triggerRecovery(StreamRecovery.retry),
                          child: Text(settings.t('transfer_retry')),
                        ),
                        TextButton(
                          onPressed: () =>
                              _triggerRecovery(StreamRecovery.download),
                          child: Text(settings.t('action_download')),
                        ),
                      ],
                    ),
                  ] else
                    Text(
                      _error!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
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

    if (widget.presentationMode == VideoPresentationMode.mini) {
      final durationMs = _playbackState.duration.inMilliseconds;
      final progress = durationMs > 0
          ? (_playbackState.position.inMilliseconds / durationMs).clamp(0.0, 1.0)
          : 0.0;
      return GestureDetector(
        onVerticalDragStart: (_) => _miniDragDy = 0.0,
        onVerticalDragUpdate: (d) => _miniDragDy += d.delta.dy,
        onVerticalDragEnd: (_) {
          if (_miniDragDy < -28) {
            widget.onExpand?.call();
          }
          _miniDragDy = 0.0;
        },
        child: Material(
          key: const ValueKey('video-mini-player'),
          elevation: 8,
          shadowColor: Colors.black.withValues(alpha: 0.35),
          color: cs.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: cs.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: 64,
            child: Column(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      GestureDetector(
                        onTap: widget.onExpand,
                        child: AspectRatio(
                          aspectRatio: 16 / 9,
                          child: ColoredBox(
                            color: Colors.black,
                            child: controller == null
                                ? const Center(
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    ),
                                  )
                                : _buildVideoSurface(controller),
                          ),
                        ),
                      ),
                      Expanded(
                        child: InkWell(
                          onTap: widget.onExpand,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  durationMs > 0
                                      ? '${formatVideoDuration(_playbackState.position)} / ${formatVideoDuration(_playbackState.duration)}'
                                      : formatVideoDuration(
                                          _playbackState.position,
                                        ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          _playbackState.playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        onPressed: player == null
                            ? null
                            : () => unawaited(player.playOrPause()),
                      ),
                      IconButton(
                        key: const ValueKey('video-mini-close-btn'),
                        tooltip: s['video_pro_close_tooltip'],
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close_rounded, size: 20),
                        onPressed: () => unawaited(_closeOverlay()),
                      ),
                    ],
                  ),
                ),
                LinearProgressIndicator(
                  value: durationMs > 0 ? progress : null,
                  minHeight: 2,
                  backgroundColor: Colors.transparent,
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (widget.presentationMode == VideoPresentationMode.expanded) {
      return Material(
        key: const ValueKey('video-expanded-player'),
        color: cs.surface,
        child: Column(
          children: [
            ColoredBox(
              color: Colors.black,
              child: SafeArea(
                bottom: false,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: controller == null || player == null
                      ? const Center(
                          child: CircularProgressIndicator(color: Colors.white),
                        )
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            _buildVideoSurface(controller),
                            _buildControlsOverlay(
                              player,
                              title,
                              isFullscreen: false,
                              onBack: () => widget.onMinimize?.call(),
                              onToggleOrientation: () =>
                                  widget.onEnterFullscreen?.call(),
                              onSwipeUpFullscreen: widget.onEnterFullscreen,
                              onSwipeDownExit: widget.onMinimize,
                            ),
                          ],
                        ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                s['video_pro_swipe_hint']!,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: s['video_pro_fullscreen_tooltip'],
                          icon: const Icon(Icons.fullscreen_rounded),
                          onPressed: widget.onEnterFullscreen,
                        ),
                        IconButton(
                          tooltip: s['video_pro_minimize_tooltip'],
                          icon: const Icon(Icons.keyboard_arrow_down_rounded),
                          onPressed: widget.onMinimize,
                        ),
                        IconButton(
                          tooltip: s['video_pro_close_tooltip'],
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => unawaited(_closeOverlay()),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.4)),
                  if (widget.siblingVideos.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                      child: Text(
                        s['video_pro_up_next']!,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                        itemCount: widget.siblingVideos.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 4),
                        itemBuilder: (context, index) {
                          final item = widget.siblingVideos[index];
                          final isCurrent =
                              item.messageId == widget.entry.messageId;
                          return ListTile(
                            dense: true,
                            selected: isCurrent,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            leading: Icon(
                              isCurrent
                                  ? Icons.play_circle_filled_rounded
                                  : Icons.movie_outlined,
                              color: isCurrent
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                            title: Text(
                              item.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: isCurrent
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                            onTap: isCurrent
                                ? null
                                : () => widget.onSelectSiblingVideo?.call(item),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    final isOverlayFullscreen = widget.onExitFullscreen != null;
    final body = Scaffold(
      backgroundColor: Colors.black,
      body: controller == null || player == null
          ? const Center(
              child: CircularProgressIndicator(color: Colors.white),
            )
          : Stack(
              fit: StackFit.expand,
              children: [
                _buildVideoSurface(controller),
                _buildControlsOverlay(
                  player,
                  title,
                  isFullscreen: true,
                  onBack: isOverlayFullscreen
                      ? widget.onExitFullscreen!
                      : () => unawaited(_handleBack()),
                  onToggleOrientation: isOverlayFullscreen
                      ? widget.onExitFullscreen!
                      : _toggleOrientation,
                  onSwipeDownExit: widget.onExitFullscreen,
                ),
              ],
            ),
    );
    if (isOverlayFullscreen) {
      return body;
    }
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          unawaited(_persistProgress());
        }
      },
      child: body,
    );
  }
}
