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
import '../../utils/video_playback_resume.dart';
import '../../utils/video_subtitle_discovery.dart';
import '../../utils/video_subtitle_style.dart';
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
  final List<ExternalSubtitleCandidate> externalSubtitles;
  final Future<String?> Function(ExternalSubtitleCandidate candidate)?
      onLoadExternalSubtitle;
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
    this.externalSubtitles = const <ExternalSubtitleCandidate>[],
    this.onLoadExternalSubtitle,
    this.onDisposeAsync,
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_isMobilePlatform) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    }
    _initPlayer();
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
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          unawaited(_persistProgress());
        }
      },
      child: Scaffold(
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
                    subtitleViewConfiguration:
                        buildVideoSubtitleViewConfiguration(_prefs),
                  ),
                ),
                ProVideoControlsOverlay(
                  title: title,
                  isEncrypted: widget.entry.isEncrypted,
                  state: _playbackState,
                  preferences: _prefs,
                  onBack: () => unawaited(_handleBack()),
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
                      final candidateId =
                          id.substring(_externalTrackPrefix.length);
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
                  onToggleOrientation: _toggleOrientation,
                ),
              ],
            ),
      ),
    );
  }
}
