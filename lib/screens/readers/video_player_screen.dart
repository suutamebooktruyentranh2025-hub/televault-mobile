import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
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
import '../../services/readers/background_playback_platform.dart';
import '../../utils/file_viewer_kind.dart';
import '../../utils/video_playback_resume.dart';
import '../../utils/video_subtitle_discovery.dart';
import '../../utils/video_subtitle_style.dart';
import '../../widgets/readers/pro_video_controls_overlay.dart';
import '../../widgets/readers/up_next_video_tile.dart';

export '../../models/video_overlay_controller.dart'
    show StreamRecovery, VideoPresentationMode;

/// Computes clamp-safe layout geometry for the morphing mini/expanded video sheet.
/// Guarantees `lowerLimit <= upperLimit` for every `.clamp(...)` call even on
/// `miniHeight = 64.0` or narrow split-screen bounds.
({double videoW, double videoH, double videoTop, double detailsTop})
    computeVideoSheetMetrics({
  required double maxW,
  required double maxH,
  required double topPadding,
  required double expandProgress,
}) {
  final safeW = math.max(0.0, maxW);
  final safeH = math.max(0.0, maxH);
  final t = expandProgress.clamp(0.0, 1.0);
  final topSafe = math.max(0.0, topPadding) * t;

  final miniMaxH = math.min(62.0, safeH);
  final miniMinH = math.min(40.0, miniMaxH);
  final miniVideoH = math.max(0.0, safeH - 2.0).clamp(miniMinH, miniMaxH);

  final miniMaxW = math.max(0.0, safeW * 0.45);
  final miniMinW = math.min(64.0, miniMaxW);
  final miniVideoW = (miniVideoH * 16 / 9).clamp(miniMinW, miniMaxW);

  final expandedMinH = math.min(120.0, safeH);
  final expandedVideoH = (safeW * 9 / 16).clamp(expandedMinH, safeH);

  final videoW = ui.lerpDouble(miniVideoW, safeW, t)!.clamp(0.0, safeW);
  final videoH = ui.lerpDouble(miniVideoH, expandedVideoH, t)!.clamp(0.0, safeH);
  final videoTop = topSafe;
  final detailsTop = videoTop + videoH;

  return (
    videoW: videoW,
    videoH: videoH,
    videoTop: videoTop,
    detailsTop: detailsTop,
  );
}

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
  final double expandProgress;
  final ValueChanged<double>? onPresentationDragUpdate;
  final ValueChanged<double>? onPresentationDragEnd;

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
    this.expandProgress = 1.0,
    this.onPresentationDragUpdate,
    this.onPresentationDragEnd,
  });

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen>
    with WidgetsBindingObserver {
  static const Duration _saveInterval = Duration(seconds: 3);
  static const int _maxResumeSeekAttempts = 4;
  static final Map<String, Future<void>> _pendingPersists =
      <String, Future<void>>{};

  String get _progressKey => '${widget.chatId}:${widget.entry.messageId}';

  Player? _player;
  VideoController? _controller;
  final GlobalKey _videoRepaintKey = GlobalKey();
  final List<StreamSubscription<dynamic>> _subs = <StreamSubscription<dynamic>>[];
  Timer? _saveTimer;

  int _targetResumeMs = 0;
  bool _playerOpened = false;
  bool _resumeSeekStarted = false;
  bool _resumeStartupMuted = false;
  bool _resumeSettled = false;
  int _resumeSeekAttempts = 0;
  int _snapBackRecoveries = 0;
  static const int _maxSnapBackRecoveries = 3;
  int _midStreamRecoveries = 0;
  static const int _maxMidStreamRecoveries = 3;
  static const Duration _bufferingStallTimeout = Duration(seconds: 25);
  static const Duration _recoveryCooldown = Duration(milliseconds: 800);
  static const Duration _postRecoveryRecheckDelay = Duration(seconds: 8);
  Timer? _bufferingStallTimer;
  Timer? _recoveryRecheckTimer;
  DateTime? _lastMidStreamRecoveryAt;
  DateTime? _manualSeekToStartGraceUntil;
  DateTime? _lastResumeSeekAt;
  DateTime? _resumeGuardUntil;
  Timer? _resumePlayFallbackTimer;
  VoidCallback? _controllerIdListener;
  bool _userHasSeeked = false;
  bool _isCompleted = false;
  bool _autoAdvancedNext = false;
  int _lastKnownPositionMs = 0;
  int _lastKnownDurationMs = 0;
  bool _wasPlaying = false;
  bool _isLandscapeLocked = false;
  String? _error;
  int _streamOpenRetries = 0;
  static const int _maxStreamOpenRetries = 2;
  bool _bgServiceActive = false;
  bool _bgLastPlaying = false;
  int _bgLastDurationMs = 0;
  DateTime? _bgLastUpdateAt;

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
  bool _sheetDragActive = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _applySystemUiForMode(widget.presentationMode);
    BackgroundPlaybackPlatform.setHandlers(
      onOpenPlayer: () {
        if (mounted && widget.presentationMode == VideoPresentationMode.mini) {
          widget.onExpand?.call();
        }
      },
      onMediaCommand: _handleBackgroundMediaCommand,
    );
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
      unawaited(
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
      );
    } else {
      _isLandscapeLocked = false;
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
        ]),
      );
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

  void _handleBackgroundMediaCommand(String command, {int? positionMs}) {
    final player = _player;
    if (!mounted) return;
    switch (command) {
      case 'play':
        if (player != null) unawaited(player.play());
      case 'pause':
        if (player != null) unawaited(player.pause());
      case 'toggle':
        if (player != null) unawaited(player.playOrPause());
      case 'seek':
        if (player != null && positionMs != null) {
          _userHasSeeked = true;
          _resumeSettled = true;
          _isCompleted = false;
          _midStreamRecoveries = 0;
          if (positionMs < kVideoResumeSeekToleranceMs) {
            _manualSeekToStartGraceUntil =
                DateTime.now().add(const Duration(seconds: 2));
          }
          _lastKnownPositionMs = positionMs;
          unawaited(player.seek(Duration(milliseconds: positionMs)));
          _syncBackgroundPlayback(force: true);
        }
      case 'stop':
        if (widget.onClose != null) {
          unawaited(_closeOverlay());
        } else {
          if (player != null) unawaited(player.pause());
          _bgServiceActive = false;
          unawaited(BackgroundPlaybackPlatform.stop());
        }
    }
  }

  void _syncBackgroundPlayback({bool force = false}) {
    final player = _player;
    final desired = _prefs.backgroundPlayback && player != null;
    if (!desired) {
      if (_bgServiceActive) {
        _bgServiceActive = false;
        _bgLastUpdateAt = null;
        unawaited(BackgroundPlaybackPlatform.stop());
      }
      return;
    }

    final title = widget.displayTitle ?? widget.entry.displayName;
    final playing = player.state.playing;
    final positionMs = player.state.position.inMilliseconds > 0
        ? player.state.position.inMilliseconds
        : _lastKnownPositionMs;
    final durationMs = player.state.duration.inMilliseconds > 0
        ? player.state.duration.inMilliseconds
        : _lastKnownDurationMs;

    if (!_bgServiceActive) {
      _bgServiceActive = true;
      _bgLastPlaying = playing;
      _bgLastDurationMs = durationMs;
      _bgLastUpdateAt = DateTime.now();
      final thumbService = widget.thumbnailService ?? _resolveThumbService();
      final artwork = thumbService?.getCachedBytesForEntry(
        chatId: widget.chatId,
        messageId: widget.entry.messageId,
        isEncrypted: widget.entry.isEncrypted,
      );
      unawaited(
        BackgroundPlaybackPlatform.start(
          title: title,
          playing: playing,
          positionMs: positionMs,
          durationMs: durationMs,
          artwork: artwork,
        ),
      );
      return;
    }

    final now = DateTime.now();
    final stateChanged =
        playing != _bgLastPlaying || durationMs != _bgLastDurationMs;
    final intervalElapsed = _bgLastUpdateAt == null ||
        now.difference(_bgLastUpdateAt!) >= const Duration(seconds: 2);
    if (!force && !stateChanged && !intervalElapsed) return;

    _bgLastPlaying = playing;
    _bgLastDurationMs = durationMs;
    _bgLastUpdateAt = now;
    unawaited(
      BackgroundPlaybackPlatform.update(
        title: title,
        playing: playing,
        positionMs: positionMs,
        durationMs: durationMs,
      ),
    );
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
        buffering: player.state.buffering || _resumeStartupMuted,
        position: (_resumeStartupMuted && !_userHasSeeked && _targetResumeMs > 0)
            ? Duration(milliseconds: _targetResumeMs)
            : player.state.position,
        duration: player.state.duration,
        buffered: player.state.buffer,
        volume: _resumeStartupMuted ? 100.0 : player.state.volume,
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
    bool forceRestore = false,
  }) async {
    final player = _player;
    if (player == null || !mounted) return;
    if (userInitiated) {
      _userSelectedSubtitle = true;
    } else if (!forceRestore && _userSelectedSubtitle) {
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
      final pending = _pendingPersists[_progressKey];
      if (pending != null) {
        await pending;
      }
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
      _playerOpened = false;
      _resumeSeekStarted = false;
      _resumeStartupMuted = _targetResumeMs > 0;
      _resumeSettled = _targetResumeMs == 0;
      _resumeSeekAttempts = 0;
      _snapBackRecoveries = 0;
      _autoAdvancedNext = false;
      _midStreamRecoveries = 0;
      _lastMidStreamRecoveryAt = null;
      _manualSeekToStartGraceUntil = null;
      _lastResumeSeekAt = null;
      _resumeGuardUntil = null;
      _prefs = savedPrefs;
      debugPrint(
        '[VideoResume] loaded $_progressKey target=${_targetResumeMs}ms '
        'raw=${saved?.positionInt ?? 0}/${saved?.totalInt ?? 0}',
      );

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
              if (_targetResumeMs > 0 && !_resumeSettled) {
                if (_playerOpened && !_resumeSeekStarted && !_userHasSeeked) {
                  unawaited(_startInitialResume(player));
                } else if (_playerOpened && _resumeSeekStarted) {
                  _maybeApplyResumeSeek(player, posMs: _lastKnownPositionMs);
                }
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
            _updateBufferingStallWatchdog(player);
            _syncBackgroundPlayback();
            _syncPlaybackState(player);
          }),
        )
        ..add(
          player.stream.completed.listen((completed) {
            if (completed &&
                widget.streaming &&
                isPrematureStreamEnd(
                  lastPositionMs: _lastKnownPositionMs,
                  durationMs: _lastKnownDurationMs,
                )) {
              _isCompleted = false;
              _recoverMidStreamAbort(player, _lastKnownPositionMs);
              return;
            }
            _isCompleted = completed;
            if (completed) {
              unawaited(_persistProgress(completedOverride: true));
              if (!_autoAdvancedNext && widget.onSelectSiblingVideo != null) {
                final nextVideo = resolveNextSiblingVideo(
                  siblingVideos: widget.siblingVideos,
                  currentMessageId: widget.entry.messageId,
                  autoPlayNext: _prefs.autoPlayNext,
                  loopVideo: _prefs.loopVideo,
                );
                if (nextVideo != null) {
                  _autoAdvancedNext = true;
                  widget.onSelectSiblingVideo!(nextVideo);
                }
              }
            }
          }),
        )
        ..add(
          player.stream.buffering.listen((buffering) {
            if (!buffering) {
              _maybeApplyResumeSeek(player, posMs: _lastKnownPositionMs);
            }
            _updateBufferingStallWatchdog(player);
            _syncPlaybackState(player);
          }),
        )
        ..add(
          player.stream.position.listen((position) {
            final posMs = position.inMilliseconds;
            final prevPosMs = _lastKnownPositionMs;
            final now = DateTime.now();
            final inManualStartGrace = _manualSeekToStartGraceUntil != null &&
                now.isBefore(_manualSeekToStartGraceUntil!);
            if (widget.streaming &&
                _resumeSettled &&
                !inManualStartGrace &&
                isUnexpectedMidStreamLoopReset(
                  streaming: widget.streaming,
                  currentPositionMs: posMs,
                  lastPositionMs: prevPosMs,
                  durationMs: _lastKnownDurationMs,
                  userHasSeeked: false,
                )) {
              _recoverMidStreamAbort(player, prevPosMs);
              return;
            }
            if (_midStreamRecoveries > 0 &&
                posMs > kVideoResumeSeekToleranceMs &&
                _lastMidStreamRecoveryAt != null &&
                now.difference(_lastMidStreamRecoveryAt!) >=
                    const Duration(seconds: 12)) {
              _midStreamRecoveries = 0;
            }
            if (posMs > 0 || _userHasSeeked) {
              _lastKnownPositionMs = posMs;
            }
            if (posMs > prevPosMs) {
              _recoveryRecheckTimer?.cancel();
              _recoveryRecheckTimer = null;
              _updateBufferingStallWatchdog(player);
            }
            final withinGuard = _resumeGuardUntil != null &&
                now.isBefore(_resumeGuardUntil!);
            if (_resumeSeekStarted &&
                !_userHasSeeked &&
                _snapBackRecoveries < _maxSnapBackRecoveries &&
                shouldRecoverFromUnexpectedReset(
                  targetResumeMs: _targetResumeMs,
                  currentPositionMs: posMs,
                  lastPositionMs: prevPosMs,
                  durationMs: _lastKnownDurationMs,
                  userHasSeeked: _userHasSeeked,
                  isCompleted: _isCompleted,
                  withinStartupGuardWindow: withinGuard,
                )) {
              _snapBackRecoveries++;
              _lastResumeSeekAt = DateTime.now();
              debugPrint(
                '[VideoResume] recovered surface reset $_progressKey '
                '(#$_snapBackRecoveries) target=${_targetResumeMs}ms pos=${posMs}ms',
              );
              unawaited(player.seek(Duration(milliseconds: _targetResumeMs)));
              return;
            }
            _maybeApplyResumeSeek(player, posMs: posMs);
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
            if (widget.streaming &&
                _lastKnownDurationMs == 0 &&
                _streamOpenRetries < _maxStreamOpenRetries &&
                message.contains('Failed to open')) {
              final attempt = ++_streamOpenRetries;
              debugPrint(
                '[VideoPlayer] Retrying stream open ($attempt/$_maxStreamOpenRetries): $message',
              );
              unawaited(
                Future<void>.delayed(Duration(milliseconds: 600 * attempt))
                    .then((_) {
                  if (!mounted ||
                      _player != player ||
                      _lastKnownDurationMs > 0) {
                    return;
                  }
                  unawaited(
                    player.open(
                      Media(widget.mediaUri),
                      play: true,
                    ),
                  );
                }),
              );
              return;
            }
            setState(() {
              _error = message;
            });
          }),
        );

      _controllerIdListener = () {
        if (controller.id.value == null ||
            _targetResumeMs <= 0 ||
            _userHasSeeked ||
            _resumeSettled) {
          return;
        }
        // `media_kit_video` 1.3.x `AndroidVideoController.widListener` runs
        // `await player.seek(Duration.zero)` right after `VideoOutput.Resize`
        // updates `controller.id` and `wid`. Re-assert our resume target once
        // `widListener` finishes.
        Future<void>.delayed(const Duration(milliseconds: 100), () {
          if (!mounted ||
              _player != player ||
              _userHasSeeked ||
              !_resumeSeekStarted) {
            return;
          }
          final curMs = player.state.position.inMilliseconds;
          if ((curMs - _targetResumeMs).abs() > kVideoResumeSeekToleranceMs &&
              _snapBackRecoveries < _maxSnapBackRecoveries) {
            _snapBackRecoveries++;
            _resumeGuardUntil = DateTime.now().add(const Duration(seconds: 3));
            debugPrint(
              '[VideoResume] re-seeking after Android surface resize '
              '$_progressKey target=${_targetResumeMs}ms cur=${curMs}ms',
            );
            unawaited(player.seek(Duration(milliseconds: _targetResumeMs)));
          }
        });
      };
      controller.id.addListener(_controllerIdListener!);

      if (_targetResumeMs > 0) {
        await player.setVolume(0.0);
      }
      await player.open(
        Media(widget.mediaUri),
        play: true,
      );
      if (!mounted) {
        await player.dispose();
        return;
      }
      if ((_prefs.playbackSpeed - 1.0).abs() > 0.01) {
        await player.setRate(_prefs.playbackSpeed);
      }
      if (_prefs.loopVideo) {
        await player.setPlaylistMode(PlaylistMode.single);
      }
      if (!mounted) {
        await player.dispose();
        return;
      }
      _playerOpened = true;

      _saveTimer = Timer.periodic(_saveInterval, (_) {
        unawaited(_persistProgress());
      });

      setState(() {
        _player = player;
        _controller = controller;
      });
      _syncBackgroundPlayback(force: true);
      if (_targetResumeMs > 0) {
        final knownDuration = player.state.duration.inMilliseconds;
        if (knownDuration > 0) {
          _lastKnownDurationMs = knownDuration;
        }
        if (_lastKnownDurationMs > 0) {
          unawaited(_startInitialResume(player));
        } else {
          _resumePlayFallbackTimer?.cancel();
          _resumePlayFallbackTimer = Timer(const Duration(seconds: 6), () {
            if (mounted && _player == player && !_resumeSeekStarted) {
              _resumeStartupMuted = false;
              unawaited(player.setVolume(100.0));
              if (!player.state.playing && !_userHasSeeked) {
                unawaited(player.play());
              }
              _syncPlaybackState(player);
            }
          });
        }
      }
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
    if ((shot == null || shot.isEmpty) &&
        Platform.isAndroid &&
        !widget.streaming &&
        widget.localSourcePath != null &&
        mounted) {
      shot = await OfflineThumbnailService.tryExtractNativeVideoThumbnail(
        widget.localSourcePath!,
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

  void _updateBufferingStallWatchdog(Player player) {
    _bufferingStallTimer?.cancel();
    _bufferingStallTimer = null;
    if (!widget.streaming ||
        !mounted ||
        _player != player ||
        _error != null ||
        !player.state.playing ||
        !player.state.buffering ||
        _lastKnownDurationMs <= 0 ||
        _lastKnownPositionMs <= kVideoResumeSeekToleranceMs) {
      return;
    }
    _bufferingStallTimer = Timer(_bufferingStallTimeout, () {
      if (!mounted || _player != player || _error != null) return;
      if (!player.state.playing || !player.state.buffering) return;
      _recoverMidStreamAbort(player, _lastKnownPositionMs, forceReopen: true);
    });
  }

  void _scheduleRecoveryRecheck(
    Player player,
    int stalledAtMs,
    Duration delay,
  ) {
    _recoveryRecheckTimer?.cancel();
    _recoveryRecheckTimer = Timer(delay, () {
      _recoveryRecheckTimer = null;
      if (!mounted || _player != player || _error != null) return;
      if (shouldEscalateStalledRecovery(
        streaming: widget.streaming,
        hasError: _error != null,
        playing: player.state.playing,
        buffering: player.state.buffering,
        completed: player.state.completed,
        currentPositionMs: player.state.position.inMilliseconds,
        stalledAtMs: stalledAtMs,
      )) {
        _recoverMidStreamAbort(player, stalledAtMs, forceReopen: true);
      }
    });
  }

  void _recoverMidStreamAbort(
    Player player,
    int resumeAtMs, {
    bool forceReopen = false,
  }) {
    if (resumeAtMs <= kVideoResumeSeekToleranceMs) return;
    _bufferingStallTimer?.cancel();
    _bufferingStallTimer = null;
    unawaited(_persistProgress(positionOverrideMs: resumeAtMs));
    final now = DateTime.now();
    if (_lastMidStreamRecoveryAt != null &&
        now.difference(_lastMidStreamRecoveryAt!) < _recoveryCooldown) {
      final remaining = _recoveryCooldown -
          now.difference(_lastMidStreamRecoveryAt!) +
          const Duration(milliseconds: 50);
      _scheduleRecoveryRecheck(player, resumeAtMs, remaining);
      return;
    }
    _recoveryRecheckTimer?.cancel();
    _recoveryRecheckTimer = null;
    _lastMidStreamRecoveryAt = now;
    if (_midStreamRecoveries < _maxMidStreamRecoveries) {
      _midStreamRecoveries++;
      final shouldReopen = forceReopen || _midStreamRecoveries >= 2;
      _lastKnownPositionMs = resumeAtMs;
      if (shouldReopen) {
        final restoreSubId = _activeExternalSubtitleId;
        debugPrint(
          '[VideoStream] stalled/EOF $_progressKey (#$_midStreamRecoveries) '
          '— reopening stream at ${resumeAtMs}ms',
        );
        _externalMpvTrackIds.clear();
        _pendingExternalCandidateId = null;
        _targetResumeMs = resumeAtMs;
        _resumeSeekStarted = false;
        _resumeSettled = false;
        _resumeSeekAttempts = 0;
        _snapBackRecoveries = 0;
        _userHasSeeked = false;
        _isCompleted = false;
        _scheduleRecoveryRecheck(player, resumeAtMs, _postRecoveryRecheckDelay);
        unawaited(
          player.open(Media(widget.mediaUri), play: true).then((_) async {
            if (!mounted || _player != player) return;
            if ((_prefs.playbackSpeed - 1.0).abs() > 0.01) {
              await player.setRate(_prefs.playbackSpeed);
            }
            if (_prefs.loopVideo) {
              await player.setPlaylistMode(PlaylistMode.single);
            }
            if (_lastKnownDurationMs > 0) {
              unawaited(_startInitialResume(player));
            }
            if (restoreSubId != null) {
              final match = widget.externalSubtitles
                  .where((c) => c.id == restoreSubId)
                  .firstOrNull;
              if (match != null && mounted && _player == player) {
                unawaited(
                  _selectExternalSubtitle(
                    match,
                    userInitiated: false,
                    forceRestore: true,
                  ),
                );
              }
            }
            _updateBufferingStallWatchdog(player);
          }).catchError((Object e) {
            debugPrint('[VideoStream] reopen failed $_progressKey: $e');
            if (mounted && _player == player) {
              _scheduleRecoveryRecheck(player, resumeAtMs, _recoveryCooldown);
            }
          }),
        );
      } else {
        debugPrint(
          '[VideoStream] premature EOF $_progressKey (#$_midStreamRecoveries) '
          '— re-seeking to ${resumeAtMs}ms',
        );
        _scheduleRecoveryRecheck(player, resumeAtMs, _postRecoveryRecheckDelay);
        unawaited(
          player.seek(Duration(milliseconds: resumeAtMs)).then((_) {
            if (mounted && _player == player && !player.state.playing) {
              return player.play();
            }
            return null;
          }).catchError((Object e) {
            debugPrint('[VideoStream] recovery seek failed $_progressKey: $e');
            if (mounted && _player == player) {
              _scheduleRecoveryRecheck(player, resumeAtMs, _recoveryCooldown);
            }
            return null;
          }),
        );
      }
      return;
    }
    debugPrint(
      '[VideoStream] abort recovery exhausted $_progressKey at ${resumeAtMs}ms',
    );
    unawaited(player.pause());
    if (mounted) {
      final ts = formatVideoDuration(Duration(milliseconds: resumeAtMs));
      setState(() {
        _error = 'Stream interrupted at $ts';
      });
    }
  }

  Future<void> _handleBack() async {
    await _persistProgress();
    if (!mounted) return;
    await Navigator.of(context).maybePop();
  }

  Future<void> _waitForAndroidSurfaceReady(VideoController? controller) async {
    if (!Platform.isAndroid || controller == null) return;
    try {
      await controller.waitUntilFirstFrameRendered.timeout(
        const Duration(milliseconds: 2500),
      );
    } catch (_) {}
    if (!mounted) return;
    if (controller.id.value == null) {
      final completer = Completer<void>();
      void listener() {
        if (controller.id.value != null && !completer.isCompleted) {
          completer.complete();
        }
      }

      controller.id.addListener(listener);
      try {
        await completer.future.timeout(const Duration(milliseconds: 800));
      } catch (_) {
      } finally {
        controller.id.removeListener(listener);
      }
    }
    // Let `AndroidVideoController.widListener` finish its internal
    // `await player.seek(Duration.zero)` before we issue our resume seek.
    await Future<void>.delayed(const Duration(milliseconds: 90));
  }

  Future<void> _startInitialResume(Player player) async {
    if (!_playerOpened ||
        _resumeSeekStarted ||
        _targetResumeMs <= 0 ||
        _userHasSeeked) {
      return;
    }
    _resumeSeekStarted = true;
    _resumePlayFallbackTimer?.cancel();
    try {
      if (_lastKnownDurationMs > 0 &&
          _targetResumeMs >= _lastKnownDurationMs - kVideoResumeEndMarginMs) {
        _resumeSettled = true;
        return;
      }
      await _waitForAndroidSurfaceReady(_controller);
      if (!mounted || _player != player || _userHasSeeked) return;
      _resumeSeekAttempts = 1;
      _lastResumeSeekAt = DateTime.now();
      _resumeGuardUntil = DateTime.now().add(const Duration(seconds: 4));
      debugPrint(
        '[VideoResume] initial seek $_progressKey target=${_targetResumeMs}ms',
      );
      await player.seek(Duration(milliseconds: _targetResumeMs));
      if (!mounted || _player != player) return;
      if (!player.state.playing) {
        await player.play();
      }
    } finally {
      _resumeStartupMuted = false;
      if (mounted && _player == player) {
        unawaited(player.setVolume(100.0));
        _syncPlaybackState(player);
      }
    }
  }

  void _maybeApplyResumeSeek(Player player, {required int posMs}) {
    if (!_playerOpened ||
        !_resumeSeekStarted ||
        _targetResumeMs <= 0 ||
        _resumeSettled ||
        _userHasSeeked ||
        _lastKnownDurationMs <= 0) {
      return;
    }
    if (_targetResumeMs >= _lastKnownDurationMs - kVideoResumeEndMarginMs) {
      _resumeSettled = true;
      return;
    }
    if ((posMs - _targetResumeMs).abs() <= kVideoResumeSeekToleranceMs) {
      final guardExpired = _resumeGuardUntil == null ||
          !DateTime.now().isBefore(_resumeGuardUntil!);
      if (guardExpired) {
        _resumeSettled = true;
      }
      return;
    }
    if (_resumeSeekAttempts >= _maxResumeSeekAttempts) {
      _resumeSettled = true;
      return;
    }
    final now = DateTime.now();
    if (_lastResumeSeekAt != null &&
        now.difference(_lastResumeSeekAt!) < const Duration(milliseconds: 700)) {
      return;
    }
    if (_resumeSeekAttempts > 0 && player.state.buffering) {
      return;
    }
    _resumeSeekAttempts++;
    _lastResumeSeekAt = now;
    debugPrint(
      '[VideoResume] seek $_progressKey attempt=$_resumeSeekAttempts '
      'target=${_targetResumeMs}ms current=${posMs}ms',
    );
    unawaited(player.seek(Duration(milliseconds: _targetResumeMs)));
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
    final key = _progressKey;
    final progress = ReadingProgress.compute(
      chatId: widget.chatId,
      messageId: widget.entry.messageId,
      kind: ViewerKind.video,
      positionInt: persistedMs,
      totalInt: durationMs,
    );
    final previous = _pendingPersists[key];
    late final Future<void> writeFuture;
    writeFuture = (previous ?? Future<void>.value()).then((_) async {
      try {
        await widget.progressDb.upsertReadingProgress(progress);
        debugPrint(
          '[VideoResume] saved $key pos=${persistedMs}ms/${durationMs}ms',
        );
      } catch (e) {
        debugPrint('[VideoResume] save failed $key: $e');
      }
    }).whenComplete(() {
      if (identical(_pendingPersists[key], writeFuture)) {
        _pendingPersists.remove(key);
      }
    });
    _pendingPersists[key] = writeFuture;
    await writeFuture;
  }

  void _updatePreferences(VideoPlayerPreferences next) {
    final loopChanged = next.loopVideo != _prefs.loopVideo;
    setState(() => _prefs = next);
    _syncBackgroundPlayback(force: true);
    if (loopChanged) {
      unawaited(
        _player?.setPlaylistMode(
          next.loopVideo ? PlaylistMode.single : PlaylistMode.none,
        ),
      );
    }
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
    _bufferingStallTimer?.cancel();
    _bufferingStallTimer = null;
    _recoveryRecheckTimer?.cancel();
    _recoveryRecheckTimer = null;
    _resumePlayFallbackTimer?.cancel();
    if (_controllerIdListener != null) {
      _controller?.id.removeListener(_controllerIdListener!);
      _controllerIdListener = null;
    }
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    unawaited(_setWakelock(false));
    BackgroundPlaybackPlatform.clearHandlers();
    if (_bgServiceActive) {
      _bgServiceActive = false;
      unawaited(BackgroundPlaybackPlatform.stop());
    }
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
    return Opacity(
      opacity: _resumeStartupMuted ? 0.0 : 1.0,
      child: RepaintBoundary(
        key: _videoRepaintKey,
        child: Video(
          controller: controller,
          controls: NoVideoControls,
          fit: _prefs.fitMode.boxFit,
          pauseUponEnteringBackgroundMode: !_prefs.backgroundPlayback,
          subtitleViewConfiguration: buildVideoSubtitleViewConfiguration(_prefs),
        ),
      ),
    );
  }

  Widget _buildControlsOverlay(
    Player player,
    String title, {
    required bool isFullscreen,
    required VoidCallback onBack,
    required VoidCallback onToggleOrientation,
    VoidCallback? onRotateOrientation,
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
        _midStreamRecoveries = 0;
        if (target.inMilliseconds < kVideoResumeSeekToleranceMs) {
          _manualSeekToStartGraceUntil =
              DateTime.now().add(const Duration(seconds: 2));
        }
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
      onRotateOrientation: onRotateOrientation,
      onSwipeUpFullscreen: onSwipeUpFullscreen,
      onSwipeDownExit: onSwipeDownExit,
      onPresentationDragUpdate: widget.onPresentationDragUpdate,
      onPresentationDragEnd: widget.onPresentationDragEnd,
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

    if (widget.presentationMode != VideoPresentationMode.fullscreen) {
      final t = widget.presentationMode == VideoPresentationMode.mini &&
              widget.expandProgress >= 0.999
          ? 0.0
          : widget.expandProgress.clamp(0.0, 1.0);
      final durationMs = _playbackState.duration.inMilliseconds;
      final progress = durationMs > 0
          ? (_playbackState.position.inMilliseconds / durationMs).clamp(0.0, 1.0)
          : 0.0;
      final miniOpacity = (1.0 - (t / 0.35)).clamp(0.0, 1.0);
      final controlsOpacity = ((t - 0.65) / 0.35).clamp(0.0, 1.0);
      final detailsOpacity = ((t - 0.35) / 0.45).clamp(0.0, 1.0);

      final bgColor = Color.lerp(cs.surfaceContainerHigh, cs.surface, t)!;

      return Material(
        key: const ValueKey('video-sheet-player'),
        color: bgColor,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxW = constraints.maxWidth;
            final maxH = constraints.maxHeight;
            final metrics = computeVideoSheetMetrics(
              maxW: maxW,
              maxH: maxH,
              topPadding: MediaQuery.paddingOf(context).top,
              expandProgress: t,
            );
            final videoW = metrics.videoW;
            final videoH = metrics.videoH;
            final videoTop = metrics.videoTop;
            final detailsTop = metrics.detailsTop;

            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onVerticalDragStart: (d) {
                if (widget.presentationMode == VideoPresentationMode.expanded &&
                    maxH > 160 &&
                    (d.localPosition.dy < 24 ||
                        d.localPosition.dy > maxH - 36)) {
                  _sheetDragActive = false;
                  return;
                }
                _sheetDragActive = true;
                _miniDragDy = 0.0;
              },
              onVerticalDragUpdate: (d) {
                if (!_sheetDragActive) return;
                _miniDragDy += d.delta.dy;
                widget.onPresentationDragUpdate?.call(d.delta.dy);
              },
              onVerticalDragEnd: (d) {
                if (!_sheetDragActive) return;
                _sheetDragActive = false;
                if (widget.onPresentationDragEnd != null) {
                  widget.onPresentationDragEnd!(d.velocity.pixelsPerSecond.dy);
                } else if (widget.presentationMode ==
                        VideoPresentationMode.mini &&
                    _miniDragDy < -28) {
                  widget.onExpand?.call();
                } else if (widget.presentationMode ==
                        VideoPresentationMode.expanded &&
                    _miniDragDy > 48) {
                  widget.onMinimize?.call();
                }
                _miniDragDy = 0.0;
              },
              onVerticalDragCancel: () {
                if (!_sheetDragActive) return;
                _sheetDragActive = false;
                widget.onPresentationDragEnd?.call(0.0);
                _miniDragDy = 0.0;
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                // Top safe-area black backdrop when expanded
                if (t > 0.01)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: videoTop + videoH,
                    child: Opacity(
                      opacity: t,
                      child: const ColoredBox(color: Colors.black),
                    ),
                  ),

                // Single live video surface morphing smoothly from mini -> expanded
                Positioned(
                  top: videoTop,
                  left: 0,
                  width: videoW,
                  height: videoH,
                  child: ColoredBox(
                    color: Colors.black,
                    child: controller == null || player == null
                        ? const Center(
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: Colors.white,
                              ),
                            ),
                          )
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              _buildVideoSurface(controller),
                              if (controlsOpacity > 0.01)
                                IgnorePointer(
                                  ignoring: t < 0.85,
                                  child: Opacity(
                                    opacity: controlsOpacity,
                                    child: _buildControlsOverlay(
                                      player,
                                      title,
                                      isFullscreen: false,
                                      onBack: () => widget.onMinimize?.call(),
                                      onToggleOrientation: () =>
                                          widget.onEnterFullscreen?.call(),
                                      onSwipeUpFullscreen:
                                          widget.onEnterFullscreen,
                                      onSwipeDownExit: widget.onMinimize,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                  ),
                ),

                // Mini-player metadata & controls (fades out as sheet expands)
                if (miniOpacity > 0.01)
                  Positioned(
                    key: const ValueKey('video-mini-player'),
                    top: 0,
                    left: videoW,
                    right: 0,
                    bottom: 2,
                    child: IgnorePointer(
                      ignoring: t > 0.2,
                      child: Opacity(
                        opacity: miniOpacity,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.onExpand,
                          child: Row(
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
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
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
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
                      ),
                    ),
                  ),

                // Mini-player bottom hairline progress bar
                if (miniOpacity > 0.01)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 2,
                    child: Opacity(
                      opacity: miniOpacity,
                      child: LinearProgressIndicator(
                        value: durationMs > 0 ? progress : null,
                        minHeight: 2,
                        backgroundColor: Colors.transparent,
                      ),
                    ),
                  ),

                // Expanded details & sibling playlist below the video
                if (detailsOpacity > 0.01 && maxH - detailsTop > 80)
                  Positioned(
                    key: const ValueKey('video-expanded-player'),
                    top: detailsTop,
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      ignoring: t < 0.75,
                      child: Opacity(
                        opacity: detailsOpacity,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          title,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleMedium
                                              ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          s['video_pro_swipe_hint']!,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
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
                                    icon: const Icon(
                                      Icons.keyboard_arrow_down_rounded,
                                    ),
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
                            Divider(
                              height: 1,
                              color: cs.outlineVariant.withValues(alpha: 0.4),
                            ),
                            if (widget.siblingVideos.isNotEmpty) ...[
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 12, 16, 6),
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
                                  padding:
                                      const EdgeInsets.fromLTRB(12, 0, 12, 24),
                                  itemCount: widget.siblingVideos.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 4),
                                  itemBuilder: (context, index) {
                                    final item = widget.siblingVideos[index];
                                    final isCurrent =
                                        item.messageId == widget.entry.messageId;
                                    return UpNextVideoTile(
                                      chatId: widget.chatId,
                                      entry: item,
                                      isCurrent: isCurrent,
                                      thumbnailService: widget.thumbnailService ??
                                          _resolveThumbService(),
                                      onTap: isCurrent
                                          ? null
                                          : () => widget.onSelectSiblingVideo
                                              ?.call(item),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
              ),
            );
          },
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
                  onRotateOrientation: (isOverlayFullscreen && _isMobilePlatform)
                      ? _toggleOrientation
                      : null,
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
