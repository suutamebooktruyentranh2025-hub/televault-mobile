import 'package:flutter/painting.dart';

/// Video frame fitting mode mapped to [BoxFit] on `media_kit_video`'s `Video`.
enum VideoFitMode {
  contain('contain', BoxFit.contain),
  cover('cover', BoxFit.cover),
  fill('fill', BoxFit.fill);

  const VideoFitMode(this.storageKey, this.boxFit);

  final String storageKey;
  final BoxFit boxFit;

  VideoFitMode get next => switch (this) {
        VideoFitMode.contain => VideoFitMode.cover,
        VideoFitMode.cover => VideoFitMode.fill,
        VideoFitMode.fill => VideoFitMode.contain,
      };

  static VideoFitMode fromStorageKey(String? raw) {
    for (final value in VideoFitMode.values) {
      if (value.storageKey == raw) return value;
    }
    return VideoFitMode.contain;
  }
}

/// Cinema-oriented subtitle font presets persisted in [VideoPlayerPreferences].
enum VideoSubtitleFont {
  system('system', 'Mặc định', 'System', null),
  roboto('roboto', 'Roboto', 'Roboto', 'Roboto'),
  notoSans('noto_sans', 'Noto Sans', 'Noto Sans', 'Noto Sans'),
  beVietnamPro(
    'be_vietnam_pro',
    'Be Vietnam Pro',
    'Be Vietnam Pro',
    'Be Vietnam Pro',
  ),
  barlowCondensed(
    'barlow_condensed',
    'Barlow Condensed',
    'Barlow Condensed',
    'Barlow Condensed',
  ),
  merriweather(
    'merriweather',
    'Merriweather',
    'Merriweather',
    'Merriweather',
  );

  const VideoSubtitleFont(
    this.storageKey,
    this.labelVi,
    this.labelEn,
    this.fallbackFamily,
  );

  final String storageKey;
  final String labelVi;
  final String labelEn;
  final String? fallbackFamily;

  static VideoSubtitleFont fromStorageKey(
    String? raw, {
    VideoSubtitleFont fallback = VideoSubtitleFont.system,
  }) {
    for (final value in VideoSubtitleFont.values) {
      if (value.storageKey == raw) return value;
    }
    return fallback;
  }
}

/// Configurable action for long-press (hold) on the video surface.
enum VideoHoldGestureAction {
  togglePlayPause('toggle_play_pause'),
  pauseWhileHolding('pause_while_holding'),
  speed2x('speed_2x'),
  off('off');

  const VideoHoldGestureAction(this.storageKey);

  final String storageKey;

  static VideoHoldGestureAction fromStorageKey(
    String? raw, {
    VideoHoldGestureAction fallback = VideoHoldGestureAction.speed2x,
  }) {
    for (final value in VideoHoldGestureAction.values) {
      if (value.storageKey == raw) return value;
    }
    return fallback;
  }
}

/// Configurable action for double-tapping the video surface.
enum VideoDoubleTapAction {
  seek('seek'),
  togglePlayPause('toggle_play_pause'),
  off('off');

  const VideoDoubleTapAction(this.storageKey);

  final String storageKey;

  static VideoDoubleTapAction fromStorageKey(
    String? raw, {
    VideoDoubleTapAction fallback = VideoDoubleTapAction.togglePlayPause,
  }) {
    for (final value in VideoDoubleTapAction.values) {
      if (value.storageKey == raw) return value;
    }
    return fallback;
  }
}

/// Configurable action for vertical dragging on the left or right half.
enum VideoVerticalSwipeAction {
  off('off'),
  brightness('brightness'),
  volume('volume');

  const VideoVerticalSwipeAction(this.storageKey);

  final String storageKey;

  static VideoVerticalSwipeAction fromStorageKey(
    String? raw, {
    VideoVerticalSwipeAction fallback = VideoVerticalSwipeAction.off,
  }) {
    for (final value in VideoVerticalSwipeAction.values) {
      if (value.storageKey == raw) return value;
    }
    return fallback;
  }
}

/// Configurable action for horizontal dragging across the video surface.
enum VideoHorizontalSwipeAction {
  seek('seek'),
  off('off');

  const VideoHorizontalSwipeAction(this.storageKey);

  final String storageKey;

  static VideoHorizontalSwipeAction fromStorageKey(
    String? raw, {
    VideoHorizontalSwipeAction fallback = VideoHorizontalSwipeAction.seek,
  }) {
    for (final value in VideoHorizontalSwipeAction.values) {
      if (value.storageKey == raw) return value;
    }
    return fallback;
  }
}

/// Persisted preferences for the in-app pro video player.
///
/// Supports customizable gesture mappings while keeping vertical brightness &
/// volume swipes OFF by default so accidental drags never disrupt playback.
class VideoPlayerPreferences {
  const VideoPlayerPreferences({
    this.holdAction = VideoHoldGestureAction.speed2x,
    this.doubleTapAction = VideoDoubleTapAction.togglePlayPause,
    this.leftSwipeAction = VideoVerticalSwipeAction.off,
    this.rightSwipeAction = VideoVerticalSwipeAction.off,
    this.horizontalSwipeAction = VideoHorizontalSwipeAction.seek,
    this.seekStepSeconds = 10,
    this.playbackSpeed = 1.0,
    this.fitMode = VideoFitMode.contain,
    this.subtitleFont = VideoSubtitleFont.system,
    this.subtitleFontSize = defaultSubtitleFontSize,
    this.backgroundPlayback = false,
    this.loopVideo = false,
    this.autoPlayNext = true,
    bool? brightnessGesture,
    bool? volumeGesture,
    bool? seekGesture,
    bool? doubleTapSeek,
  })  : _legacyBrightness = brightnessGesture,
        _legacyVolume = volumeGesture,
        _legacySeek = seekGesture,
        _legacyDoubleTap = doubleTapSeek;

  static const List<int> allowedSeekSteps = <int>[5, 10, 15, 30];
  static const List<double> allowedSpeeds = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
  ];
  static const double minSpeed = 0.5;
  static const double maxSpeed = 2.0;
  static const double defaultSubtitleFontSize = 32.0;
  static const double minSubtitleFontSize = 20.0;
  static const double maxSubtitleFontSize = 64.0;
  static const List<double> allowedSubtitleFontSizes = <double>[
    24.0,
    32.0,
    40.0,
    48.0,
    56.0,
  ];

  final VideoHoldGestureAction holdAction;
  final VideoDoubleTapAction doubleTapAction;
  final VideoVerticalSwipeAction leftSwipeAction;
  final VideoVerticalSwipeAction rightSwipeAction;
  final VideoHorizontalSwipeAction horizontalSwipeAction;
  final int seekStepSeconds;
  final double playbackSpeed;
  final VideoFitMode fitMode;
  final VideoSubtitleFont subtitleFont;
  final double subtitleFontSize;
  final bool backgroundPlayback;
  final bool loopVideo;
  final bool autoPlayNext;

  final bool? _legacyBrightness;
  final bool? _legacyVolume;
  final bool? _legacySeek;
  final bool? _legacyDoubleTap;

  VideoVerticalSwipeAction get effectiveLeftSwipeAction {
    if (_legacyBrightness != null) {
      return _legacyBrightness
          ? VideoVerticalSwipeAction.brightness
          : VideoVerticalSwipeAction.off;
    }
    return leftSwipeAction;
  }

  VideoVerticalSwipeAction get effectiveRightSwipeAction {
    if (_legacyVolume != null) {
      return _legacyVolume
          ? VideoVerticalSwipeAction.volume
          : VideoVerticalSwipeAction.off;
    }
    return rightSwipeAction;
  }

  VideoHorizontalSwipeAction get effectiveHorizontalSwipeAction {
    if (_legacySeek != null) {
      return _legacySeek
          ? VideoHorizontalSwipeAction.seek
          : VideoHorizontalSwipeAction.off;
    }
    return horizontalSwipeAction;
  }

  VideoDoubleTapAction get effectiveDoubleTapAction {
    if (_legacyDoubleTap != null) {
      return _legacyDoubleTap
          ? VideoDoubleTapAction.seek
          : VideoDoubleTapAction.off;
    }
    return doubleTapAction;
  }

  bool get brightnessGesture =>
      effectiveLeftSwipeAction == VideoVerticalSwipeAction.brightness ||
      effectiveRightSwipeAction == VideoVerticalSwipeAction.brightness;

  bool get volumeGesture =>
      effectiveLeftSwipeAction == VideoVerticalSwipeAction.volume ||
      effectiveRightSwipeAction == VideoVerticalSwipeAction.volume;

  bool get seekGesture =>
      effectiveHorizontalSwipeAction == VideoHorizontalSwipeAction.seek;

  bool get doubleTapSeek =>
      effectiveDoubleTapAction == VideoDoubleTapAction.seek;

  VideoPlayerPreferences copyWith({
    VideoHoldGestureAction? holdAction,
    VideoDoubleTapAction? doubleTapAction,
    VideoVerticalSwipeAction? leftSwipeAction,
    VideoVerticalSwipeAction? rightSwipeAction,
    VideoHorizontalSwipeAction? horizontalSwipeAction,
    bool? brightnessGesture,
    bool? volumeGesture,
    bool? seekGesture,
    bool? doubleTapSeek,
    int? seekStepSeconds,
    double? playbackSpeed,
    VideoFitMode? fitMode,
    VideoSubtitleFont? subtitleFont,
    double? subtitleFontSize,
    bool? backgroundPlayback,
    bool? loopVideo,
    bool? autoPlayNext,
  }) {
    final nextStep = seekStepSeconds ?? this.seekStepSeconds;
    final rawSpeed = playbackSpeed ?? this.playbackSpeed;
    final nextSpeed = rawSpeed.isFinite
        ? rawSpeed.clamp(minSpeed, maxSpeed).toDouble()
        : this.playbackSpeed;
    final rawSubSize = subtitleFontSize ?? this.subtitleFontSize;
    final nextSubSize = rawSubSize.isFinite
        ? rawSubSize.clamp(minSubtitleFontSize, maxSubtitleFontSize).toDouble()
        : this.subtitleFontSize;
    final nextLeft = leftSwipeAction ??
        (brightnessGesture != null
            ? (brightnessGesture
                ? VideoVerticalSwipeAction.brightness
                : VideoVerticalSwipeAction.off)
            : effectiveLeftSwipeAction);
    final nextRight = rightSwipeAction ??
        (volumeGesture != null
            ? (volumeGesture
                ? VideoVerticalSwipeAction.volume
                : VideoVerticalSwipeAction.off)
            : effectiveRightSwipeAction);
    final nextHorizontal = horizontalSwipeAction ??
        (seekGesture != null
            ? (seekGesture
                ? VideoHorizontalSwipeAction.seek
                : VideoHorizontalSwipeAction.off)
            : effectiveHorizontalSwipeAction);
    final nextDoubleTap = doubleTapAction ??
        (doubleTapSeek != null
            ? (doubleTapSeek
                ? VideoDoubleTapAction.seek
                : VideoDoubleTapAction.off)
            : effectiveDoubleTapAction);
    var nextLoop = loopVideo ?? this.loopVideo;
    var nextAutoPlayNext = autoPlayNext ?? this.autoPlayNext;
    if (loopVideo == true && autoPlayNext != true) {
      nextAutoPlayNext = false;
    } else if (autoPlayNext == true && loopVideo != true) {
      nextLoop = false;
    } else if (nextLoop && nextAutoPlayNext) {
      nextAutoPlayNext = false;
    }
    return VideoPlayerPreferences(
      holdAction: holdAction ?? this.holdAction,
      doubleTapAction: nextDoubleTap,
      leftSwipeAction: nextLeft,
      rightSwipeAction: nextRight,
      horizontalSwipeAction: nextHorizontal,
      seekStepSeconds:
          allowedSeekSteps.contains(nextStep) ? nextStep : 10,
      playbackSpeed: nextSpeed,
      fitMode: fitMode ?? this.fitMode,
      subtitleFont: subtitleFont ?? this.subtitleFont,
      subtitleFontSize: nextSubSize,
      backgroundPlayback: backgroundPlayback ?? this.backgroundPlayback,
      loopVideo: nextLoop,
      autoPlayNext: nextAutoPlayNext,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'holdAction': holdAction.storageKey,
        'doubleTapAction': effectiveDoubleTapAction.storageKey,
        'leftSwipeAction': effectiveLeftSwipeAction.storageKey,
        'rightSwipeAction': effectiveRightSwipeAction.storageKey,
        'horizontalSwipeAction': effectiveHorizontalSwipeAction.storageKey,
        'seekStepSeconds': seekStepSeconds,
        'playbackSpeed': playbackSpeed,
        'fitMode': fitMode.storageKey,
        'subtitleFont': subtitleFont.storageKey,
        'subtitleFontSize': subtitleFontSize,
        'backgroundPlayback': backgroundPlayback,
        'loopVideo': loopVideo,
        'autoPlayNext': autoPlayNext,
      };

  factory VideoPlayerPreferences.fromJson(Map<String, dynamic> json) {
    final rawStep = (json['seekStepSeconds'] as num?)?.toInt();
    final step = (rawStep != null && allowedSeekSteps.contains(rawStep))
        ? rawStep
        : 10;
    final rawSpeed = (json['playbackSpeed'] as num?)?.toDouble() ?? 1.0;
    final speed = rawSpeed.isFinite
        ? rawSpeed.clamp(minSpeed, maxSpeed).toDouble()
        : 1.0;

    final hold = VideoHoldGestureAction.fromStorageKey(
      json['holdAction'] as String?,
      fallback: VideoHoldGestureAction.speed2x,
    );

    final doubleTap = json.containsKey('doubleTapAction')
        ? VideoDoubleTapAction.fromStorageKey(
            json['doubleTapAction'] as String?,
          )
        : json.containsKey('doubleTapSeek')
            ? ((json['doubleTapSeek'] as bool? ?? false)
                ? VideoDoubleTapAction.seek
                : VideoDoubleTapAction.off)
            : VideoDoubleTapAction.togglePlayPause;

    final left = json.containsKey('leftSwipeAction')
        ? VideoVerticalSwipeAction.fromStorageKey(
            json['leftSwipeAction'] as String?,
          )
        : ((json['brightnessGesture'] as bool? ?? false)
            ? VideoVerticalSwipeAction.brightness
            : VideoVerticalSwipeAction.off);

    final right = json.containsKey('rightSwipeAction')
        ? VideoVerticalSwipeAction.fromStorageKey(
            json['rightSwipeAction'] as String?,
          )
        : ((json['volumeGesture'] as bool? ?? false)
            ? VideoVerticalSwipeAction.volume
            : VideoVerticalSwipeAction.off);

    final horizontal = json.containsKey('horizontalSwipeAction')
        ? VideoHorizontalSwipeAction.fromStorageKey(
            json['horizontalSwipeAction'] as String?,
          )
        : ((json['seekGesture'] as bool? ?? true)
            ? VideoHorizontalSwipeAction.seek
            : VideoHorizontalSwipeAction.off);

    final rawSubSize =
        (json['subtitleFontSize'] as num?)?.toDouble() ?? defaultSubtitleFontSize;
    final subSize = rawSubSize.isFinite
        ? rawSubSize.clamp(minSubtitleFontSize, maxSubtitleFontSize).toDouble()
        : defaultSubtitleFontSize;

    final parsedLoop = json['loopVideo'] as bool? ?? false;
    final parsedAutoPlayNext =
        parsedLoop ? false : (json['autoPlayNext'] as bool? ?? true);

    return VideoPlayerPreferences(
      holdAction: hold,
      doubleTapAction: doubleTap,
      leftSwipeAction: left,
      rightSwipeAction: right,
      horizontalSwipeAction: horizontal,
      seekStepSeconds: step,
      playbackSpeed: speed,
      fitMode: VideoFitMode.fromStorageKey(json['fitMode'] as String?),
      subtitleFont: VideoSubtitleFont.fromStorageKey(
        json['subtitleFont'] as String?,
      ),
      subtitleFontSize: subSize,
      backgroundPlayback: json['backgroundPlayback'] as bool? ?? false,
      loopVideo: parsedLoop,
      autoPlayNext: parsedAutoPlayNext,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is VideoPlayerPreferences &&
            other.holdAction == holdAction &&
            other.effectiveDoubleTapAction == effectiveDoubleTapAction &&
            other.effectiveLeftSwipeAction == effectiveLeftSwipeAction &&
            other.effectiveRightSwipeAction == effectiveRightSwipeAction &&
            other.effectiveHorizontalSwipeAction ==
                effectiveHorizontalSwipeAction &&
            other.seekStepSeconds == seekStepSeconds &&
            other.playbackSpeed == playbackSpeed &&
            other.fitMode == fitMode &&
            other.subtitleFont == subtitleFont &&
            other.subtitleFontSize == subtitleFontSize &&
            other.backgroundPlayback == backgroundPlayback &&
            other.loopVideo == loopVideo &&
            other.autoPlayNext == autoPlayNext);
  }

  @override
  int get hashCode => Object.hash(
        holdAction,
        effectiveDoubleTapAction,
        effectiveLeftSwipeAction,
        effectiveRightSwipeAction,
        effectiveHorizontalSwipeAction,
        seekStepSeconds,
        playbackSpeed,
        fitMode,
        subtitleFont,
        subtitleFontSize,
        backgroundPlayback,
        loopVideo,
        autoPlayNext,
      );
}
