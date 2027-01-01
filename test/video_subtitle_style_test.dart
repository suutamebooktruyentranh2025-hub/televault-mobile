import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/video_player_preferences.dart';
import 'package:televault/utils/video_subtitle_style.dart';

void main() {
  group('VideoSubtitleFont', () {
    test('fromStorageKey resolves every font and falls back to system', () {
      for (final font in VideoSubtitleFont.values) {
        expect(VideoSubtitleFont.fromStorageKey(font.storageKey), font);
      }
      expect(
        VideoSubtitleFont.fromStorageKey('unknown_font'),
        VideoSubtitleFont.system,
      );
      expect(
        VideoSubtitleFont.fromStorageKey(null),
        VideoSubtitleFont.system,
      );
    });
  });

  group('VideoPlayerPreferences subtitle fields', () {
    test('defaults, copyWith, toJson/fromJson, equality, and hashCode', () {
      const defaults = VideoPlayerPreferences();
      expect(defaults.subtitleFont, VideoSubtitleFont.system);
      expect(defaults.subtitleFontSize, 32.0);

      final custom = defaults.copyWith(
        subtitleFont: VideoSubtitleFont.barlowCondensed,
        subtitleFontSize: 48.0,
      );
      expect(custom.subtitleFont, VideoSubtitleFont.barlowCondensed);
      expect(custom.subtitleFontSize, 48.0);
      expect(custom, isNot(defaults));

      final json = custom.toJson();
      final decoded = VideoPlayerPreferences.fromJson(json);
      expect(decoded, custom);
      expect(decoded.hashCode, custom.hashCode);
    });

    test('clamps out-of-range and non-finite subtitleFontSize', () {
      const defaults = VideoPlayerPreferences();
      expect(defaults.copyWith(subtitleFontSize: 5.0).subtitleFontSize, 20.0);
      expect(defaults.copyWith(subtitleFontSize: 999.0).subtitleFontSize, 64.0);
      expect(
        defaults.copyWith(subtitleFontSize: double.nan).subtitleFontSize,
        32.0,
      );

      expect(
        VideoPlayerPreferences.fromJson(const {'subtitleFontSize': 10.0})
            .subtitleFontSize,
        20.0,
      );
      expect(
        VideoPlayerPreferences.fromJson(const {'subtitleFontSize': 120.0})
            .subtitleFontSize,
        64.0,
      );
    });

    test('legacy JSON without subtitle keys defaults cleanly', () {
      final legacy = VideoPlayerPreferences.fromJson(const {
        'playbackSpeed': 1.25,
        'seekStepSeconds': 15,
      });
      expect(legacy.subtitleFont, VideoSubtitleFont.system);
      expect(legacy.subtitleFontSize, 32.0);
      expect(legacy.playbackSpeed, 1.25);
      expect(legacy.seekStepSeconds, 15);
    });
  });

  group('buildVideoSubtitleTextStyle', () {
    test('returns distinct font families and cinema contrast shadows', () {
      final families = <String?>{};
      for (final font in VideoSubtitleFont.values) {
        final style = buildVideoSubtitleTextStyle(
          font: font,
          fontSize: 40.0,
          allowGoogleFonts: false,
        );
        expect(style.fontSize, 40.0);
        expect(style.color, Colors.white);
        expect(style.shadows, isNotEmpty);
        families.add(style.fontFamily);
      }
      expect(families.length, VideoSubtitleFont.values.length);
    });

    test('clamps fontSize within allowed bounds', () {
      expect(
        buildVideoSubtitleTextStyle(
          font: VideoSubtitleFont.roboto,
          fontSize: 8.0,
          allowGoogleFonts: false,
        ).fontSize,
        20.0,
      );
      expect(
        buildVideoSubtitleTextStyle(
          font: VideoSubtitleFont.merriweather,
          fontSize: 100.0,
          allowGoogleFonts: false,
        ).fontSize,
        64.0,
      );
    });
  });

  group('buildVideoSubtitleViewConfiguration', () {
    test('maps VideoPlayerPreferences to SubtitleViewConfiguration', () {
      const prefs = VideoPlayerPreferences(
        subtitleFont: VideoSubtitleFont.beVietnamPro,
        subtitleFontSize: 48.0,
      );
      final config = buildVideoSubtitleViewConfiguration(prefs);
      expect(config.visible, isTrue);
      expect(config.style.fontSize, 48.0);
      expect(config.style.fontFamily, 'Be Vietnam Pro');
      expect(config.padding.bottom, greaterThan(0));
    });
  });
}
