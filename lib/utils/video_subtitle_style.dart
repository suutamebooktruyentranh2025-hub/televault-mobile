import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/video_player_preferences.dart';
import '../theme/crawler_theme.dart';

bool _isTestEnvironment() {
  if (!CrawlerTheme.useGoogleFonts) return true;
  try {
    return WidgetsBinding.instance.runtimeType.toString().contains('Test');
  } catch (_) {
    return true;
  }
}

/// Builds a cinema-readable [TextStyle] for video subtitles with strong
/// contrast shadows and optional [GoogleFonts] typography.
TextStyle buildVideoSubtitleTextStyle({
  required VideoSubtitleFont font,
  required double fontSize,
  bool allowGoogleFonts = true,
}) {
  final clampedSize = fontSize.isFinite
      ? fontSize
          .clamp(
            VideoPlayerPreferences.minSubtitleFontSize,
            VideoPlayerPreferences.maxSubtitleFontSize,
          )
          .toDouble()
      : VideoPlayerPreferences.defaultSubtitleFontSize;

  final baseStyle = TextStyle(
    fontFamily: font.fallbackFamily,
    fontSize: clampedSize,
    height: 1.35,
    color: Colors.white,
    fontWeight: FontWeight.w500,
    backgroundColor: const Color(0x73000000),
    shadows: const <Shadow>[
      Shadow(
        blurRadius: 4.0,
        offset: Offset(0, 1.5),
        color: Color(0xE6000000),
      ),
      Shadow(
        blurRadius: 10.0,
        color: Color(0xB3000000),
      ),
    ],
  );

  if (font == VideoSubtitleFont.system ||
      !allowGoogleFonts ||
      _isTestEnvironment()) {
    return baseStyle;
  }

  try {
    return switch (font) {
      VideoSubtitleFont.system => baseStyle,
      VideoSubtitleFont.roboto => GoogleFonts.roboto(textStyle: baseStyle),
      VideoSubtitleFont.notoSans => GoogleFonts.notoSans(textStyle: baseStyle),
      VideoSubtitleFont.beVietnamPro =>
        GoogleFonts.beVietnamPro(textStyle: baseStyle),
      VideoSubtitleFont.barlowCondensed =>
        GoogleFonts.barlowCondensed(textStyle: baseStyle),
      VideoSubtitleFont.merriweather =>
        GoogleFonts.merriweather(textStyle: baseStyle),
    };
  } catch (_) {
    return baseStyle;
  }
}

/// Builds a [SubtitleViewConfiguration] for `media_kit_video`'s [Video] widget
/// from the persisted [VideoPlayerPreferences].
SubtitleViewConfiguration buildVideoSubtitleViewConfiguration(
  VideoPlayerPreferences prefs,
) {
  return SubtitleViewConfiguration(
    style: buildVideoSubtitleTextStyle(
      font: prefs.subtitleFont,
      fontSize: prefs.subtitleFontSize,
    ),
    padding: const EdgeInsets.fromLTRB(16.0, 0.0, 16.0, 28.0),
  );
}
