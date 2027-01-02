import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/video_player_preferences.dart';
import '../../providers/app_settings_provider.dart';
import '../../services/readers/device_media_controls_platform.dart';
import '../../settings/app_settings.dart';
import '../../utils/video_subtitle_style.dart';
import '../app_ui_components.dart';

/// Selectable audio or subtitle track exposed by the underlying player.
class ProVideoTrackOption {
  const ProVideoTrackOption({
    required this.id,
    required this.label,
  });

  final String id;
  final String label;
}

/// Snapshot of playback state rendered by [ProVideoControlsOverlay].
class ProVideoPlaybackState {
  const ProVideoPlaybackState({
    required this.playing,
    required this.buffering,
    required this.position,
    required this.duration,
    required this.buffered,
    required this.volume,
    required this.speed,
    this.audioTracks = const <ProVideoTrackOption>[],
    this.activeAudioId,
    this.subtitleTracks = const <ProVideoTrackOption>[],
    this.activeSubtitleId,
    this.loadingSubtitleId,
  });

  final bool playing;
  final bool buffering;
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final double volume;
  final double speed;
  final List<ProVideoTrackOption> audioTracks;
  final String? activeAudioId;
  final List<ProVideoTrackOption> subtitleTracks;
  final String? activeSubtitleId;
  final String? loadingSubtitleId;
}

/// Returns true when [localPosition] lies inside the top or bottom OS system
/// gesture exclusion strip (notification shade pull or swipe-to-Home edge).
bool isInVideoSystemEdgeZone({
  required Offset localPosition,
  required Size overlaySize,
  required EdgeInsets systemGestureInsets,
  double minBottomPx = 28.0,
  double minTopPx = 24.0,
}) {
  if (overlaySize.height <= 0) return false;
  var topGuard = math.max(minTopPx, systemGestureInsets.top);
  var bottomGuard = math.max(minBottomPx, systemGestureInsets.bottom);
  if (topGuard + bottomGuard >= overlaySize.height * 0.5) {
    topGuard = overlaySize.height * 0.2;
    bottomGuard = overlaySize.height * 0.2;
  }
  return localPosition.dy < topGuard ||
      localPosition.dy > overlaySize.height - bottomGuard;
}

/// Formats a [Duration] as `mm:ss` or `hh:mm:ss`.
String formatVideoDuration(Duration duration) {
  final totalSeconds = duration.inSeconds.clamp(0, 359999);
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mm:$ss';
  return '$mm:$ss';
}

/// Formats a playback speed like `1.0x`, `1.25x`, `1.5x`.
String formatPlaybackSpeed(double speed) {
  if (speed == speed.roundToDouble()) return '${speed.toStringAsFixed(1)}x';
  final raw = speed.toStringAsFixed(2);
  return '${raw.endsWith('0') ? raw.substring(0, raw.length - 1) : raw}x';
}

/// Full-bleed cinema video controls overlay (Infuse / VLC / MX Player style)
/// with configurable, independent gesture toggles (brightness & volume OFF by default).
class ProVideoControlsOverlay extends StatefulWidget {
  const ProVideoControlsOverlay({
    super.key,
    required this.title,
    required this.state,
    required this.preferences,
    required this.onBack,
    required this.onTogglePlay,
    required this.onSeek,
    required this.onVolumeChange,
    required this.onSpeedChange,
    required this.onPreferencesChanged,
    required this.onSelectAudioTrack,
    required this.onSelectSubtitleTrack,
    required this.onToggleOrientation,
    this.onRotateOrientation,
    this.isEncrypted = false,
    this.isFullscreen = true,
    this.onSwipeUpFullscreen,
    this.onSwipeDownExit,
    this.onPresentationDragUpdate,
    this.onPresentationDragEnd,
  });

  final String title;
  final bool isEncrypted;
  final bool isFullscreen;
  final ProVideoPlaybackState state;
  final VideoPlayerPreferences preferences;
  final VoidCallback onBack;
  final VoidCallback onTogglePlay;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<double> onVolumeChange;
  final ValueChanged<double> onSpeedChange;
  final ValueChanged<VideoPlayerPreferences> onPreferencesChanged;
  final ValueChanged<String> onSelectAudioTrack;
  final ValueChanged<String?> onSelectSubtitleTrack;
  final VoidCallback onToggleOrientation;
  final VoidCallback? onRotateOrientation;
  final VoidCallback? onSwipeUpFullscreen;
  final VoidCallback? onSwipeDownExit;
  final ValueChanged<double>? onPresentationDragUpdate;
  final ValueChanged<double>? onPresentationDragEnd;

  @override
  State<ProVideoControlsOverlay> createState() =>
      _ProVideoControlsOverlayState();
}

enum _DragMode { none, brightness, volume, seek, presentationSwipe }

class _ProVideoControlsOverlayState extends State<ProVideoControlsOverlay> {
  static const Duration _autoHideDelay = Duration(milliseconds: 3500);
  static const Duration _hudHideDelay = Duration(milliseconds: 900);
  static const double _seekDeadzonePx = 12.0;
  static const double _presentationSwipeThresholdPx = 72.0;
  static const double _holdSwipeDownThresholdPx = 56.0;
  static const double _sideGestureFraction = 0.25;

  bool _controlsVisible = true;
  bool _locked = false;
  bool _sliderDidMove = false;
  double _nativeBrightness = 1.0;
  double _softwareBrightness = 1.0;
  double _deviceVolume = 0.5;
  bool _systemBrightnessActive = false;
  bool get _isMobilePlatform => Platform.isAndroid || Platform.isIOS;

  _DragMode _dragMode = _DragMode.none;
  double _dragStartValue = 0.0;
  Duration _dragStartPosition = Duration.zero;
  Duration? _scrubPreviewPosition;
  bool _scrubActivated = false;
  double _dragAccumulatedDx = 0.0;
  double _dragAccumulatedDy = 0.0;

  // Side-edge vertical meter state (left = brightness, right = volume).
  bool? _sideMeterIsLeft;
  IconData? _sideMeterIcon;
  double? _sideMeterProgress;
  int _sideMeterPercent = 0;

  // Hold (long-press) gesture state.
  bool _holdActive = false;
  bool _pausedByHold = false;
  double? _speedBeforeHold;
  Offset? _holdStartPos;
  bool _speed2xLocked = false;
  bool _holdSwipeToggledThisGesture = false;
  double? _lockedRestoreSpeed;
  String? _holdPillText;
  IconData? _holdPillIcon;

  Timer? _hideControlsTimer;
  Timer? _hideSideMeterTimer;
  Timer? _hideHoldPillTimer;
  bool _sliderDragging = false;
  Offset? _doubleTapDownPos;

  @override
  void initState() {
    super.initState();
    if (_isMobilePlatform) {
      unawaited(
        DeviceMediaControlsPlatform.getScreenBrightness().then((v) {
          if (mounted && v != null && !_systemBrightnessActive) {
            _nativeBrightness = v;
          }
        }),
      );
      unawaited(
        DeviceMediaControlsPlatform.getSystemVolume().then((v) {
          if (mounted && v != null) {
            _deviceVolume = v;
          }
        }),
      );
    }
    _scheduleAutoHide();
  }

  @override
  void didUpdateWidget(covariant ProVideoControlsOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_speed2xLocked &&
        !_holdActive &&
        (widget.state.speed - 2.0).abs() > 0.05) {
      _speed2xLocked = false;
      _lockedRestoreSpeed = null;
    }
    if (oldWidget.state.playing != widget.state.playing) {
      if (widget.state.playing) {
        _scheduleAutoHide();
      } else {
        _hideControlsTimer?.cancel();
      }
    }
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    _hideSideMeterTimer?.cancel();
    _hideHoldPillTimer?.cancel();
    if (_systemBrightnessActive) {
      unawaited(DeviceMediaControlsPlatform.resetScreenBrightness());
    }
    if (_dragMode == _DragMode.presentationSwipe) {
      widget.onPresentationDragEnd?.call(0.0);
    }
    super.dispose();
  }

  void _scheduleAutoHide() {
    _hideControlsTimer?.cancel();
    if (!_controlsVisible || _sliderDragging || _dragMode != _DragMode.none) {
      return;
    }
    if (!widget.state.playing && !_locked) return;
    _hideControlsTimer = Timer(_autoHideDelay, () {
      if (mounted) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showSideMeter({
    required bool isLeft,
    required IconData icon,
    required double progress,
    required int percent,
  }) {
    _hideSideMeterTimer?.cancel();
    setState(() {
      _sideMeterIsLeft = isLeft;
      _sideMeterIcon = icon;
      _sideMeterProgress = progress.clamp(0.0, 1.0);
      _sideMeterPercent = percent;
    });
    _hideSideMeterTimer = Timer(_hudHideDelay, () {
      if (mounted) {
        setState(() {
          _sideMeterIsLeft = null;
          _sideMeterIcon = null;
          _sideMeterProgress = null;
        });
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleAutoHide();
  }

  void _seekRelative(int deltaSeconds) {
    final durationMs = widget.state.duration.inMilliseconds;
    if (durationMs <= 0) return;
    final targetMs = (widget.state.position.inMilliseconds +
            deltaSeconds * 1000)
        .clamp(0, durationMs);
    widget.onSeek(Duration(milliseconds: targetMs));
    _scheduleAutoHide();
  }

  Size _overlaySize() {
    final box = context.findRenderObject() as RenderBox?;
    return (box != null && box.hasSize) ? box.size : Size.zero;
  }

  bool _isInSystemEdgeZone(Offset localPosition) {
    if (!widget.isFullscreen) return false;
    return isInVideoSystemEdgeZone(
      localPosition: localPosition,
      overlaySize: _overlaySize(),
      systemGestureInsets: MediaQuery.systemGestureInsetsOf(context),
    );
  }

  void _handleDoubleTap() {
    if (_locked) return;
    final tapPos = _doubleTapDownPos;
    if (tapPos != null && _isInSystemEdgeZone(tapPos)) return;
    switch (widget.preferences.effectiveDoubleTapAction) {
      case VideoDoubleTapAction.off:
        return;
      case VideoDoubleTapAction.togglePlayPause:
        widget.onTogglePlay();
        _showHoldPill(
          icon: widget.state.playing
              ? Icons.pause_rounded
              : Icons.play_arrow_rounded,
          text: widget.state.playing
              ? context.read<AppSettingsProvider>().t('video_pro_hold_paused')
              : context.read<AppSettingsProvider>().t('video_pro_hold_playing'),
          autoDismiss: true,
        );
        _scheduleAutoHide();
      case VideoDoubleTapAction.seek:
        final width = _overlaySize().width;
        final tapX = _doubleTapDownPos?.dx ?? (width / 2);
        final isLeft = width > 0 && tapX < width * 0.5;
        final step = widget.preferences.seekStepSeconds;
        _seekRelative(isLeft ? -step : step);
    }
  }

  void _showHoldPill({
    required IconData icon,
    required String text,
    required bool autoDismiss,
  }) {
    _hideHoldPillTimer?.cancel();
    setState(() {
      _holdPillIcon = icon;
      _holdPillText = text;
    });
    if (autoDismiss) {
      _hideHoldPillTimer = Timer(_hudHideDelay, () {
        if (mounted) {
          setState(() {
            _holdPillText = null;
            _holdPillIcon = null;
          });
        }
      });
    }
  }

  void _clearHoldPill() {
    _hideHoldPillTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _holdPillText = null;
      _holdPillIcon = null;
    });
  }

  void _handleLongPressStart(LongPressStartDetails details) {
    if (_locked || _dragMode != _DragMode.none) return;
    if (_isInSystemEdgeZone(details.localPosition)) return;
    final action = widget.preferences.holdAction;
    if (action == VideoHoldGestureAction.off) return;
    final settings = context.read<AppSettingsProvider>();

    _holdActive = true;
    _holdStartPos = details.localPosition;
    _holdSwipeToggledThisGesture = false;
    switch (action) {
      case VideoHoldGestureAction.togglePlayPause:
        final wasPlaying = widget.state.playing;
        widget.onTogglePlay();
        _showHoldPill(
          icon: wasPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
          text: wasPlaying
              ? settings.t('video_pro_hold_paused')
              : settings.t('video_pro_hold_playing'),
          autoDismiss: true,
        );
        _holdActive = false;
      case VideoHoldGestureAction.pauseWhileHolding:
        if (widget.state.playing) {
          _pausedByHold = true;
          widget.onTogglePlay();
        }
        _showHoldPill(
          icon: Icons.pause_rounded,
          text: settings.t('video_pro_hold_holding_pause'),
          autoDismiss: false,
        );
      case VideoHoldGestureAction.speed2x:
        if (_speed2xLocked) {
          _showHoldPill(
            icon: Icons.lock_rounded,
            text: settings.t('video_pro_hold_speed_2x_locked'),
            autoDismiss: false,
          );
        } else {
          _speedBeforeHold = widget.state.speed;
          widget.onSpeedChange(2.0);
          _showHoldPill(
            icon: Icons.fast_forward_rounded,
            text: settings.t('video_pro_hold_speed_2x'),
            autoDismiss: false,
          );
        }
      case VideoHoldGestureAction.off:
        _holdActive = false;
    }
  }

  void _handleLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    if (!_holdActive ||
        widget.preferences.holdAction != VideoHoldGestureAction.speed2x ||
        _holdSwipeToggledThisGesture ||
        _holdStartPos == null) {
      return;
    }
    if (details.localPosition.dy - _holdStartPos!.dy <
        _holdSwipeDownThresholdPx) {
      return;
    }
    _holdSwipeToggledThisGesture = true;
    final settings = context.read<AppSettingsProvider>();
    if (!_speed2xLocked) {
      _speed2xLocked = true;
      _lockedRestoreSpeed =
          (_speedBeforeHold != null && _speedBeforeHold! < 1.99)
              ? _speedBeforeHold
              : 1.0;
      widget.onSpeedChange(2.0);
      _showHoldPill(
        icon: Icons.lock_rounded,
        text: settings.t('video_pro_hold_speed_2x_locked'),
        autoDismiss: true,
      );
    } else {
      _speed2xLocked = false;
      final restore = _lockedRestoreSpeed ?? 1.0;
      _lockedRestoreSpeed = null;
      widget.onSpeedChange(restore);
      _showHoldPill(
        icon: Icons.speed_rounded,
        text: settings.t('video_pro_hold_speed_normal'),
        autoDismiss: true,
      );
    }
  }

  void _finishHoldIfActive() {
    if (!_holdActive) return;
    _holdActive = false;
    _holdStartPos = null;
    final action = widget.preferences.holdAction;
    if (action == VideoHoldGestureAction.pauseWhileHolding) {
      if (_pausedByHold) {
        _pausedByHold = false;
        widget.onTogglePlay();
      }
      _clearHoldPill();
    } else if (action == VideoHoldGestureAction.speed2x) {
      if (_speed2xLocked) {
        if (!_holdSwipeToggledThisGesture) {
          _clearHoldPill();
        }
      } else if (!_holdSwipeToggledThisGesture) {
        final restore = _speedBeforeHold;
        if (restore != null) {
          widget.onSpeedChange(restore);
        }
        _clearHoldPill();
      }
      _speedBeforeHold = null;
      _holdSwipeToggledThisGesture = false;
    }
    _scheduleAutoHide();
  }

  void _handleVerticalDragStart(DragStartDetails details) {
    if (_locked) return;
    if (_isInSystemEdgeZone(details.localPosition)) {
      _dragMode = _DragMode.none;
      return;
    }
    final width = _overlaySize().width;
    final VideoVerticalSwipeAction action;
    if (width > 0 && details.localPosition.dx < width * _sideGestureFraction) {
      action = widget.preferences.effectiveLeftSwipeAction;
    } else if (width > 0 &&
        details.localPosition.dx > width * (1.0 - _sideGestureFraction)) {
      action = widget.preferences.effectiveRightSwipeAction;
    } else {
      // Reserve center 50% band for swipe up/down presentation gestures.
      action = VideoVerticalSwipeAction.off;
    }

    switch (action) {
      case VideoVerticalSwipeAction.brightness:
        _dragMode = _DragMode.brightness;
        _dragStartValue =
            _isMobilePlatform ? _nativeBrightness : _softwareBrightness;
        _dragAccumulatedDy = 0.0;
        if (_isMobilePlatform && !_systemBrightnessActive) {
          unawaited(
            DeviceMediaControlsPlatform.getScreenBrightness().then((v) {
              if (mounted &&
                  v != null &&
                  _dragMode == _DragMode.brightness &&
                  _dragAccumulatedDy.abs() < 4.0) {
                _nativeBrightness = v;
                _dragStartValue = v;
              }
            }),
          );
        }
      case VideoVerticalSwipeAction.volume:
        _dragMode = _DragMode.volume;
        _dragStartValue = _isMobilePlatform
            ? (_deviceVolume * 100.0).clamp(0.0, 100.0)
            : widget.state.volume.clamp(0.0, 100.0);
        _dragAccumulatedDy = 0.0;
        if (_isMobilePlatform) {
          unawaited(
            DeviceMediaControlsPlatform.getSystemVolume().then((v) {
              if (mounted &&
                  v != null &&
                  _dragMode == _DragMode.volume &&
                  _dragAccumulatedDy.abs() < 4.0) {
                _deviceVolume = v;
                _dragStartValue = v * 100.0;
              }
            }),
          );
        }
      case VideoVerticalSwipeAction.off:
        if (widget.onSwipeUpFullscreen != null ||
            widget.onSwipeDownExit != null ||
            widget.onPresentationDragUpdate != null ||
            widget.onPresentationDragEnd != null) {
          _dragMode = _DragMode.presentationSwipe;
          _dragAccumulatedDy = 0.0;
        } else {
          _dragMode = _DragMode.none;
        }
    }
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    if (_locked || _dragMode == _DragMode.none) return;
    if (_dragMode == _DragMode.presentationSwipe) {
      _dragAccumulatedDy += details.delta.dy;
      widget.onPresentationDragUpdate?.call(details.delta.dy);
      return;
    }
    final height = _overlaySize().height.clamp(180.0, 1000.0);
    _dragAccumulatedDy -= details.delta.dy;
    final deltaFraction = _dragAccumulatedDy / (height * 0.6);

    if (_dragMode == _DragMode.brightness) {
      final minVal = _isMobilePlatform ? 0.01 : 0.15;
      final next = (_dragStartValue + deltaFraction).clamp(minVal, 1.0);
      final percent = (next * 100).round();
      if (_isMobilePlatform) {
        _nativeBrightness = next;
        _systemBrightnessActive = true;
        unawaited(DeviceMediaControlsPlatform.setScreenBrightness(next));
      } else {
        setState(() => _softwareBrightness = next);
      }
      _showSideMeter(
        isLeft: true,
        icon: Icons.brightness_6_rounded,
        progress: next,
        percent: percent,
      );
    } else if (_dragMode == _DragMode.volume) {
      final next = (_dragStartValue + deltaFraction * 100).clamp(0.0, 100.0);
      if (_isMobilePlatform) {
        _deviceVolume = next / 100.0;
        unawaited(DeviceMediaControlsPlatform.setSystemVolume(_deviceVolume));
        if (widget.state.volume < 99.5) {
          widget.onVolumeChange(100.0);
        }
      } else {
        widget.onVolumeChange(next);
      }
      final percent = next.round();
      _showSideMeter(
        isLeft: false,
        icon: next <= 0.5
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        progress: next / 100.0,
        percent: percent,
      );
    }
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (_locked || !widget.preferences.seekGesture) return;
    if (_isInSystemEdgeZone(details.localPosition)) {
      _dragMode = _DragMode.none;
      return;
    }
    if (widget.state.duration <= Duration.zero) return;
    _dragMode = _DragMode.seek;
    _dragStartPosition = widget.state.position;
    _dragAccumulatedDx = 0.0;
    _scrubActivated = false;
    _hideControlsTimer?.cancel();
  }

  void _handleHorizontalDragUpdate(DragUpdateDetails details) {
    if (_locked || _dragMode != _DragMode.seek) return;
    _dragAccumulatedDx += details.delta.dx;
    if (!_scrubActivated) {
      if (_dragAccumulatedDx.abs() < _seekDeadzonePx) return;
      _scrubActivated = true;
    }
    final width = _overlaySize().width.clamp(200.0, 1600.0);
    final durationMs = widget.state.duration.inMilliseconds;
    // Full width drag scrubs up to 120s (or full duration if shorter).
    final maxDeltaMs = durationMs.clamp(10000, 120000);
    final deltaMs = (_dragAccumulatedDx / width * maxDeltaMs).round();
    final targetMs =
        (_dragStartPosition.inMilliseconds + deltaMs).clamp(0, durationMs);
    final preview = Duration(milliseconds: targetMs);
    setState(() {
      _scrubPreviewPosition = preview;
    });
  }

  void _handleDragEnd(DragEndDetails details) {
    if (_dragMode == _DragMode.seek &&
        _scrubActivated &&
        _scrubPreviewPosition != null) {
      widget.onSeek(_scrubPreviewPosition!);
    } else if (_dragMode == _DragMode.presentationSwipe) {
      final dragEnd = widget.onPresentationDragEnd;
      if (dragEnd != null) {
        dragEnd(details.velocity.pixelsPerSecond.dy);
      } else if (_dragAccumulatedDy <= -_presentationSwipeThresholdPx &&
          widget.onSwipeUpFullscreen != null) {
        widget.onSwipeUpFullscreen!();
      } else if (_dragAccumulatedDy >= _presentationSwipeThresholdPx &&
          widget.onSwipeDownExit != null) {
        widget.onSwipeDownExit!();
      }
    }
    setState(() {
      _dragMode = _DragMode.none;
      _scrubPreviewPosition = null;
      _scrubActivated = false;
      _dragAccumulatedDy = 0.0;
    });
    _scheduleAutoHide();
  }

  void _handleDragCancel() {
    if (_dragMode == _DragMode.presentationSwipe) {
      widget.onPresentationDragEnd?.call(0.0);
    }
    if (_dragMode == _DragMode.none && _scrubPreviewPosition == null) return;
    setState(() {
      _dragMode = _DragMode.none;
      _scrubPreviewPosition = null;
      _scrubActivated = false;
    });
    _scheduleAutoHide();
  }

  void _openSettingsSheet() {
    _hideControlsTimer?.cancel();
    final cs = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      constraints: const BoxConstraints(maxWidth: 960),
      backgroundColor: cs.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppUiTokens.sheetRadius),
        ),
      ),
      builder: (sheetCtx) {
        return _ProSettingsSheet(
          preferences: widget.preferences,
          state: widget.state,
          onPreferencesChanged: (next) {
            widget.onPreferencesChanged(next);
          },
          onSpeedChange: widget.onSpeedChange,
          onSelectAudioTrack: widget.onSelectAudioTrack,
          onSelectSubtitleTrack: widget.onSelectSubtitleTrack,
        );
      },
    ).whenComplete(() {
      if (mounted) _scheduleAutoHide();
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final state = widget.state;
    final displayPos = _scrubPreviewPosition ?? state.position;
    final durationMs = state.duration.inMilliseconds;
    final sliderMax = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final sliderVal = displayPos.inMilliseconds
        .clamp(0, durationMs > 0 ? durationMs : 1)
        .toDouble();

    final handleVerticalHere =
        widget.isFullscreen || widget.onPresentationDragUpdate == null;

    return Stack(
      fit: StackFit.expand,
      children: [
        // Gesture capture surface
        GestureDetector(
          key: const ValueKey('video-pro-gesture-surface'),
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          onDoubleTapDown: (d) => _doubleTapDownPos = d.localPosition,
          onDoubleTap: _handleDoubleTap,
          onLongPressStart: _handleLongPressStart,
          onLongPressMoveUpdate: _handleLongPressMoveUpdate,
          onLongPressEnd: (_) => _finishHoldIfActive(),
          onLongPressCancel: _finishHoldIfActive,
          onVerticalDragStart:
              handleVerticalHere ? _handleVerticalDragStart : null,
          onVerticalDragUpdate:
              handleVerticalHere ? _handleVerticalDragUpdate : null,
          onVerticalDragEnd: handleVerticalHere ? _handleDragEnd : null,
          onVerticalDragCancel: handleVerticalHere ? _handleDragCancel : null,
          onHorizontalDragStart: _handleHorizontalDragStart,
          onHorizontalDragUpdate: _handleHorizontalDragUpdate,
          onHorizontalDragEnd: _handleDragEnd,
          onHorizontalDragCancel: _handleDragCancel,
          child: const SizedBox.expand(),
        ),

        // In-player brightness dimming overlay (fallback for desktop/tests)
        if (!_isMobilePlatform && _softwareBrightness < 0.999)
          IgnorePointer(
            child: ColoredBox(
              key: const ValueKey('video-pro-software-dimmer'),
              color: Colors.black.withValues(
                alpha: ((1.0 - _softwareBrightness) * 0.78).clamp(0.0, 0.78),
              ),
            ),
          ),

        // Locked mode: show only floating Unlock pill when controls are visible
        if (_locked && _controlsVisible)
          Positioned(
            left: 16,
            bottom: 24,
            child: SafeArea(
              child: FilledButton.tonalIcon(
                key: const ValueKey('video-pro-unlock-btn'),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.black.withValues(alpha: 0.72),
                  foregroundColor: Colors.white,
                  shape: const StadiumBorder(),
                  side: BorderSide(
                    color: Colors.white.withValues(alpha: 0.25),
                  ),
                ),
                onPressed: () {
                  setState(() {
                    _locked = false;
                    _controlsVisible = true;
                  });
                  _scheduleAutoHide();
                },
                icon: const Icon(Icons.lock_open_rounded, size: 18),
                label: Text(s['video_pro_unlock_button']!),
              ),
            ),
          ),

        // Unlocked Cinema Controls Overlay
        if (!_locked && _controlsVisible) ...[
          // Top gradient bar
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.78),
                    Colors.transparent,
                  ],
                ),
              ),
              child: SafeArea(
                top: widget.isFullscreen,
                bottom: false,
                child: Padding(
                  padding: widget.isFullscreen
                      ? const EdgeInsets.fromLTRB(4, 4, 8, 16)
                      : const EdgeInsets.fromLTRB(4, 2, 4, 8),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(
                          Icons.arrow_back_rounded,
                          color: Colors.white,
                        ),
                        onPressed: widget.onBack,
                      ),
                      Expanded(
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (widget.isEncrypted) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.3),
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.lock_rounded,
                                size: 11,
                                color: Colors.white,
                              ),
                              SizedBox(width: 3),
                              Text(
                                'TVENC1',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(width: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: _openSettingsSheet,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            formatPlaybackSpeed(state.speed),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: s['video_pro_fit_tooltip'],
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.aspect_ratio_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: () {
                          widget.onPreferencesChanged(
                            widget.preferences.copyWith(
                              fitMode: widget.preferences.fitMode.next,
                            ),
                          );
                          _scheduleAutoHide();
                        },
                      ),
                      IconButton(
                        key: const ValueKey('video-pro-settings-btn'),
                        tooltip: s['video_pro_settings_tooltip'],
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.settings_outlined,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: _openSettingsSheet,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Bottom gradient bar (YouTube-style 2-row layout keeping the seek bar
          // safely above the OS bottom swipe-to-Home gesture edge in fullscreen).
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Builder(
              builder: (context) {
                final mq = MediaQuery.of(context);
                final bottomInset = math.max(
                  mq.padding.bottom,
                  mq.systemGestureInsets.bottom,
                );
                final bottomPad =
                    widget.isFullscreen ? math.max(bottomInset, 20.0) : 4.0;
                final bufferedVal = state.buffered.inMilliseconds
                    .clamp(0, durationMs > 0 ? durationMs : 1)
                    .toDouble();
                return DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.85),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    bottom: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        widget.isFullscreen ? 12 : 10,
                        widget.isFullscreen ? 14 : 4,
                        widget.isFullscreen ? 8 : 6,
                        bottomPad,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            height: 28,
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6,
                                ),
                                overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 14,
                                ),
                                activeTrackColor:
                                    Theme.of(context).colorScheme.primary,
                                secondaryActiveTrackColor:
                                    Colors.white.withValues(alpha: 0.45),
                                inactiveTrackColor:
                                    Colors.white.withValues(alpha: 0.25),
                                thumbColor: Colors.white,
                              ),
                              child: Slider(
                                key: const ValueKey('video-pro-seek-slider'),
                                value: sliderVal,
                                secondaryTrackValue:
                                    durationMs > 0 ? bufferedVal : null,
                                min: 0,
                                max: sliderMax,
                                allowedInteraction: SliderInteraction.slideOnly,
                                onChangeStart: (_) {
                                  _sliderDragging = true;
                                  _sliderDidMove = false;
                                  _hideControlsTimer?.cancel();
                                },
                                onChanged: (v) {
                                  if ((v - sliderVal).abs() >= 1.0) {
                                    _sliderDidMove = true;
                                  }
                                  setState(() {
                                    _scrubPreviewPosition = Duration(
                                      milliseconds: v.round(),
                                    );
                                  });
                                },
                                onChangeEnd: (v) {
                                  final shouldSeek = _sliderDidMove;
                                  _sliderDragging = false;
                                  _sliderDidMove = false;
                                  setState(() => _scrubPreviewPosition = null);
                                  if (shouldSeek) {
                                    widget.onSeek(
                                      Duration(milliseconds: v.round()),
                                    );
                                  }
                                  _scheduleAutoHide();
                                },
                              ),
                            ),
                          ),
                          Row(
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(
                                        text: formatVideoDuration(displayPos),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                          fontFeatures: [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                      TextSpan(
                                        text:
                                            ' / ${formatVideoDuration(state.duration)}',
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 12,
                                          fontFeatures: [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const Spacer(),
                              IconButton(
                                key: const ValueKey('video-pro-lock-btn'),
                                tooltip: s['video_pro_lock_tooltip'],
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.lock_outline_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                                onPressed: () {
                                  setState(() {
                                    _locked = true;
                                    _controlsVisible = true;
                                  });
                                  _scheduleAutoHide();
                                },
                              ),
                              if (widget.isFullscreen &&
                                  widget.onRotateOrientation != null &&
                                  (widget.onSwipeUpFullscreen != null ||
                                      widget.onSwipeDownExit != null))
                                IconButton(
                                  key: const ValueKey('video-pro-rotate-btn'),
                                  tooltip: s['video_pro_rotate_tooltip'],
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(
                                    Icons.screen_rotation_rounded,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    widget.onRotateOrientation!();
                                    _scheduleAutoHide();
                                  },
                                ),
                              IconButton(
                                tooltip: (widget.onSwipeUpFullscreen != null ||
                                        widget.onSwipeDownExit != null)
                                    ? (widget.isFullscreen
                                        ? s['video_pro_exit_fullscreen_tooltip']
                                        : s['video_pro_fullscreen_tooltip'])
                                    : s['video_pro_rotate_tooltip'],
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  (widget.onSwipeUpFullscreen != null ||
                                          widget.onSwipeDownExit != null)
                                      ? (widget.isFullscreen
                                          ? Icons.fullscreen_exit_rounded
                                          : Icons.fullscreen_rounded)
                                      : Icons.screen_rotation_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                                onPressed: () {
                                  widget.onToggleOrientation();
                                  _scheduleAutoHide();
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

          // Center playback buttons placed above top/bottom bars so Play/Pause
          // is always tappable even inside a compact 16:9 portrait container.
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  iconSize: widget.isFullscreen ? 30 : 24,
                  color: Colors.white,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withValues(alpha: 0.35),
                  ),
                  icon: Icon(switch (widget.preferences.seekStepSeconds) {
                    5 => Icons.replay_5_rounded,
                    10 => Icons.replay_10_rounded,
                    30 => Icons.replay_30_rounded,
                    _ => Icons.fast_rewind_rounded,
                  }),
                  onPressed: () =>
                      _seekRelative(-widget.preferences.seekStepSeconds),
                ),
                SizedBox(width: widget.isFullscreen ? 24 : 18),
                Material(
                  color: Colors.black.withValues(alpha: 0.55),
                  shape: const CircleBorder(),
                  child: InkWell(
                    key: const ValueKey('video-pro-play-pause-btn'),
                    customBorder: const CircleBorder(),
                    onTap: () {
                      widget.onTogglePlay();
                      _scheduleAutoHide();
                    },
                    child: SizedBox(
                      width: widget.isFullscreen ? 60 : 48,
                      height: widget.isFullscreen ? 60 : 48,
                      child: Center(
                        child: state.buffering
                            ? SizedBox(
                                width: widget.isFullscreen ? 26 : 22,
                                height: widget.isFullscreen ? 26 : 22,
                                child: const CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.white,
                                ),
                              )
                            : Icon(
                                state.playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: widget.isFullscreen ? 36 : 28,
                                color: Colors.white,
                              ),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: widget.isFullscreen ? 24 : 18),
                IconButton(
                  iconSize: widget.isFullscreen ? 30 : 24,
                  color: Colors.white,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withValues(alpha: 0.35),
                  ),
                  icon: Icon(switch (widget.preferences.seekStepSeconds) {
                    5 => Icons.forward_5_rounded,
                    10 => Icons.forward_10_rounded,
                    30 => Icons.forward_30_rounded,
                    _ => Icons.fast_forward_rounded,
                  }),
                  onPressed: () =>
                      _seekRelative(widget.preferences.seekStepSeconds),
                ),
              ],
            ),
          ),
        ],

        // Top-edge pill for hold (long-press) / double-tap play-pause feedback
        if (_holdPillText != null)
          Positioned(
            top: 14,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: SafeArea(
                bottom: false,
                child: Center(
                  child: Container(
                    key: const ValueKey('video-pro-hold-pill'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_holdPillIcon != null) ...[
                          Icon(_holdPillIcon, color: Colors.white, size: 16),
                          const SizedBox(width: 6),
                        ],
                        Text(
                          _holdPillText!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),

        // Edge-anchored vertical meter for brightness (left) or volume (right)
        if (_sideMeterIsLeft != null && _sideMeterProgress != null)
          Positioned(
            left: _sideMeterIsLeft! ? 18 : null,
            right: _sideMeterIsLeft! ? null : 18,
            top: 0,
            bottom: 0,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  key: const ValueKey('video-pro-side-meter'),
                  width: 44,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.62),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _sideMeterIcon ?? Icons.volume_up_rounded,
                        color: Colors.white,
                        size: 18,
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: 4,
                        height: 84,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: Stack(
                            alignment: Alignment.bottomCenter,
                            children: [
                              Container(
                                color: Colors.white.withValues(alpha: 0.24),
                              ),
                              FractionallySizedBox(
                                heightFactor: _sideMeterProgress!.clamp(0.0, 1.0),
                                child: Container(
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '$_sideMeterPercent%',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

        // Double-tap seek and horizontal swipe scrubbing run silently
        // without showing a floating popup.
        // without displaying a floating popup.
      ],
    );
  }
}

class _ProSettingsSheet extends StatefulWidget {
  const _ProSettingsSheet({
    required this.preferences,
    required this.state,
    required this.onPreferencesChanged,
    required this.onSpeedChange,
    required this.onSelectAudioTrack,
    required this.onSelectSubtitleTrack,
  });

  final VideoPlayerPreferences preferences;
  final ProVideoPlaybackState state;
  final ValueChanged<VideoPlayerPreferences> onPreferencesChanged;
  final ValueChanged<double> onSpeedChange;
  final ValueChanged<String> onSelectAudioTrack;
  final ValueChanged<String?> onSelectSubtitleTrack;

  @override
  State<_ProSettingsSheet> createState() => _ProSettingsSheetState();
}

class _ProSettingsSheetState extends State<_ProSettingsSheet> {
  late VideoPlayerPreferences _prefs = widget.preferences;

  void _update(VideoPlayerPreferences next) {
    setState(() => _prefs = next);
    widget.onPreferencesChanged(next);
  }

  Widget _buildGestureRow<T>(
    BuildContext context, {
    required Key dropdownKey,
    required IconData icon,
    required String label,
    required T value,
    required List<({T value, String label})> options,
    required ValueChanged<T> onChanged,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.55),
                ),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<T>(
                  key: dropdownKey,
                  value: value,
                  isDense: true,
                  isExpanded: true,
                  borderRadius: BorderRadius.circular(12),
                  icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
                  items: [
                    for (final opt in options)
                      DropdownMenuItem<T>(
                        value: opt.value,
                        child: Text(
                          opt.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                  onChanged: (next) {
                    if (next != null) onChanged(next);
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hairline(ColorScheme cs) => Divider(
        height: 1,
        indent: 14,
        endIndent: 14,
        color: cs.outlineVariant.withValues(alpha: AppUiTokens.hairlineAlpha),
      );

  Widget _buildChoiceChip(
    BuildContext context, {
    Key? key,
    required String label,
    required bool selected,
    required VoidCallback onSelected,
    bool loading = false,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    return ChoiceChip(
      key: key,
      label: loading
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.8),
                ),
                const SizedBox(width: 6),
                Text(label),
              ],
            )
          : Text(label),
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      selectedColor: AppUiTokens.softPrimaryFill(cs, brightness),
      backgroundColor: cs.surfaceContainerLow,
      side: BorderSide(
        color: selected
            ? AppUiTokens.softPrimaryBorder(cs, brightness)
            : cs.outlineVariant.withValues(alpha: 0.45),
      ),
      labelStyle: theme.textTheme.labelMedium?.copyWith(
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: selected ? cs.primary : cs.onSurface,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppUiTokens.badgeRadius),
      ),
      onSelected: (_) => onSelected(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final gestures = <Widget>[
      _SectionLabel(s['video_pro_section_gestures']!),
      const SizedBox(height: 8),
      DecoratedBox(
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildGestureRow<VideoHoldGestureAction>(
              context,
              dropdownKey: const ValueKey('video-pro-gesture-hold'),
              icon: Icons.touch_app_rounded,
              label: s['video_pro_gesture_hold_label']!,
              value: _prefs.holdAction,
              options: [
                (
                  value: VideoHoldGestureAction.speed2x,
                  label: s['video_pro_action_speed_2x']!,
                ),
                (
                  value: VideoHoldGestureAction.togglePlayPause,
                  label: s['video_pro_action_toggle_play']!,
                ),
                (
                  value: VideoHoldGestureAction.pauseWhileHolding,
                  label: s['video_pro_action_pause_hold']!,
                ),
                (
                  value: VideoHoldGestureAction.off,
                  label: s['video_pro_action_off']!,
                ),
              ],
              onChanged: (v) => _update(_prefs.copyWith(holdAction: v)),
            ),
            _hairline(cs),
            _buildGestureRow<VideoDoubleTapAction>(
              context,
              dropdownKey: const ValueKey('video-pro-gesture-double-tap'),
              icon: Icons.ads_click_rounded,
              label: s['video_pro_gesture_double_tap_label']!,
              value: _prefs.effectiveDoubleTapAction,
              options: [
                (
                  value: VideoDoubleTapAction.togglePlayPause,
                  label: s['video_pro_action_toggle_play']!,
                ),
                (
                  value: VideoDoubleTapAction.seek,
                  label: s['video_pro_action_seek_sides']!,
                ),
                (
                  value: VideoDoubleTapAction.off,
                  label: s['video_pro_action_off']!,
                ),
              ],
              onChanged: (v) => _update(_prefs.copyWith(doubleTapAction: v)),
            ),
            _hairline(cs),
            _buildGestureRow<VideoVerticalSwipeAction>(
              context,
              dropdownKey: const ValueKey('video-pro-gesture-left-swipe'),
              icon: Icons.swipe_vertical_rounded,
              label: s['video_pro_gesture_left_label']!,
              value: _prefs.effectiveLeftSwipeAction,
              options: [
                (
                  value: VideoVerticalSwipeAction.off,
                  label: s['video_pro_action_off']!,
                ),
                (
                  value: VideoVerticalSwipeAction.brightness,
                  label: s['video_pro_action_brightness']!,
                ),
                (
                  value: VideoVerticalSwipeAction.volume,
                  label: s['video_pro_action_volume']!,
                ),
              ],
              onChanged: (v) => _update(_prefs.copyWith(leftSwipeAction: v)),
            ),
            _hairline(cs),
            _buildGestureRow<VideoVerticalSwipeAction>(
              context,
              dropdownKey: const ValueKey('video-pro-gesture-right-swipe'),
              icon: Icons.swipe_vertical_rounded,
              label: s['video_pro_gesture_right_label']!,
              value: _prefs.effectiveRightSwipeAction,
              options: [
                (
                  value: VideoVerticalSwipeAction.off,
                  label: s['video_pro_action_off']!,
                ),
                (
                  value: VideoVerticalSwipeAction.volume,
                  label: s['video_pro_action_volume']!,
                ),
                (
                  value: VideoVerticalSwipeAction.brightness,
                  label: s['video_pro_action_brightness']!,
                ),
              ],
              onChanged: (v) => _update(_prefs.copyWith(rightSwipeAction: v)),
            ),
            _hairline(cs),
            _buildGestureRow<VideoHorizontalSwipeAction>(
              context,
              dropdownKey: const ValueKey('video-pro-gesture-horizontal'),
              icon: Icons.swipe_rounded,
              label: s['video_pro_gesture_horizontal_label']!,
              value: _prefs.effectiveHorizontalSwipeAction,
              options: [
                (
                  value: VideoHorizontalSwipeAction.seek,
                  label: s['video_pro_action_scrub']!,
                ),
                (
                  value: VideoHorizontalSwipeAction.off,
                  label: s['video_pro_action_off']!,
                ),
              ],
              onChanged: (v) =>
                  _update(_prefs.copyWith(horizontalSwipeAction: v)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
    ];
    final playback = <Widget>[
      _SectionLabel(s['video_pro_section_speed']!),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final speed in VideoPlayerPreferences.allowedSpeeds)
            _buildChoiceChip(
              context,
              key: ValueKey('video-pro-speed-$speed'),
              label: formatPlaybackSpeed(speed),
              selected: (_prefs.playbackSpeed - speed).abs() < 0.01,
              onSelected: () {
                widget.onSpeedChange(speed);
                _update(_prefs.copyWith(playbackSpeed: speed));
              },
            ),
        ],
      ),
      const SizedBox(height: 14),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s['video_pro_background_playback']!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s['video_pro_background_playback_subtitle']!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(
              key: const ValueKey('video-pro-bg-playback-switch'),
              value: _prefs.backgroundPlayback,
              onChanged: (v) =>
                  _update(_prefs.copyWith(backgroundPlayback: v)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s['video_pro_loop_video']!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s['video_pro_loop_video_subtitle']!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(
              key: const ValueKey('video-pro-loop-switch'),
              value: _prefs.loopVideo,
              onChanged: (v) => _update(_prefs.copyWith(loopVideo: v)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s['video_pro_auto_play_next']!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s['video_pro_auto_play_next_subtitle']!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(
              key: const ValueKey('video-pro-auto-play-next-switch'),
              value: _prefs.autoPlayNext,
              onChanged: (v) => _update(_prefs.copyWith(autoPlayNext: v)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      _SectionLabel(s['video_pro_section_fit']!),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final mode in VideoFitMode.values)
            _buildChoiceChip(
              context,
              key: ValueKey('video-pro-fit-${mode.storageKey}'),
              label: switch (mode) {
                VideoFitMode.contain => s['video_pro_fit_contain']!,
                VideoFitMode.cover => s['video_pro_fit_cover']!,
                VideoFitMode.fill => s['video_pro_fit_fill']!,
              },
              selected: _prefs.fitMode == mode,
              onSelected: () => _update(_prefs.copyWith(fitMode: mode)),
            ),
        ],
      ),
      const SizedBox(height: 14),
      _SectionLabel(s['video_pro_section_seek_step']!),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final step in VideoPlayerPreferences.allowedSeekSteps)
            _buildChoiceChip(
              context,
              label: '${step}s',
              selected: _prefs.seekStepSeconds == step,
              onSelected: () => _update(_prefs.copyWith(seekStepSeconds: step)),
            ),
        ],
      ),
      if (widget.state.audioTracks.isNotEmpty) ...[
        const SizedBox(height: 14),
        _SectionLabel(s['video_pro_section_audio']!),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final track in widget.state.audioTracks)
              _buildChoiceChip(
                context,
                label: track.label,
                selected: widget.state.activeAudioId == track.id,
                onSelected: () {
                  widget.onSelectAudioTrack(track.id);
                  Navigator.of(context).pop();
                },
              ),
          ],
        ),
      ],
      if (widget.state.subtitleTracks.isNotEmpty) ...[
        const SizedBox(height: 14),
        _SectionLabel(s['video_pro_section_subtitle']!),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _buildChoiceChip(
              context,
              key: const ValueKey('video-subtitle-chip-off'),
              label: s['video_pro_subtitle_off']!,
              selected: widget.state.activeSubtitleId == null,
              onSelected: () {
                widget.onSelectSubtitleTrack(null);
                Navigator.of(context).pop();
              },
            ),
            for (final track in widget.state.subtitleTracks)
              _buildChoiceChip(
                context,
                key: ValueKey('video-subtitle-chip-${track.id}'),
                label: track.label,
                selected: widget.state.activeSubtitleId == track.id,
                loading: widget.state.loadingSubtitleId == track.id,
                onSelected: () {
                  widget.onSelectSubtitleTrack(track.id);
                  Navigator.of(context).pop();
                },
              ),
          ],
        ),
      ],
      const SizedBox(height: 14),
      DecoratedBox(
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
        ),
        child: _buildGestureRow<VideoSubtitleFont>(
          context,
          dropdownKey: const ValueKey('video-sub-font-dropdown'),
          icon: Icons.font_download_outlined,
          label: s['video_pro_section_subtitle_font']!,
          value: _prefs.subtitleFont,
          options: [
            for (final font in VideoSubtitleFont.values)
              (
                value: font,
                label: font == VideoSubtitleFont.system
                    ? s['video_pro_subtitle_font_system']!
                    : (settings.locale == AppLocale.vi
                        ? font.labelVi
                        : font.labelEn),
              ),
          ],
          onChanged: (font) => _update(_prefs.copyWith(subtitleFont: font)),
        ),
      ),
      const SizedBox(height: 14),
      _SectionLabel(s['video_pro_section_subtitle_size']!),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final size in VideoPlayerPreferences.allowedSubtitleFontSizes)
            _buildChoiceChip(
              context,
              key: ValueKey('video-sub-size-${size.round()}'),
              label: switch (size.round()) {
                24 => s['video_pro_subtitle_size_small']!,
                32 => s['video_pro_subtitle_size_medium']!,
                40 => s['video_pro_subtitle_size_large']!,
                48 => s['video_pro_subtitle_size_xl']!,
                56 => s['video_pro_subtitle_size_xxl']!,
                _ => '${size.round()}px',
              },
              selected: (_prefs.subtitleFontSize - size).abs() < 0.5,
              onSelected: () =>
                  _update(_prefs.copyWith(subtitleFontSize: size)),
            ),
        ],
      ),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(10),
        ),
        alignment: Alignment.center,
        child: Text(
          s['video_pro_subtitle_preview']!,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: buildVideoSubtitleTextStyle(
            font: _prefs.subtitleFont,
            fontSize: (_prefs.subtitleFontSize * 0.45).clamp(12.0, 26.0),
          ),
        ),
      ),
      const SizedBox(height: 20),
    ];

    Widget pane(List<Widget> children) => SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.only(top: 10, bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );

    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, bounds) {
          final split = landscape && bounds.maxWidth >= 620;
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: landscape ? 960 : 640,
              maxHeight: bounds.maxHeight * (landscape ? 0.96 : 0.72),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, landscape ? 4 : 10, 16, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!landscape)
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: cs.outlineVariant.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      const AppIconBadge(
                        icon: Icons.tune_rounded,
                        size: 34,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          s['video_pro_settings_title']!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 20),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  if (!landscape) const SizedBox(height: 10),
                  Divider(
                    height: 1,
                    color: cs.outlineVariant.withValues(
                      alpha: AppUiTokens.hairlineAlpha,
                    ),
                  ),
                  Flexible(
                    child: split
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: pane(playback)),
                              const SizedBox(width: 16),
                              Expanded(child: pane(gestures)),
                            ],
                          )
                        : pane([...playback, ...gestures]),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.labelMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.4,
      ),
    );
  }
}
