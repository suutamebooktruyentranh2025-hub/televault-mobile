import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/theme/theme_preset_ids.dart';

void main() {
  group('CrawlerTheme Google Drive Palette', () {
    test('light theme has Google Drive blue primary and palette', () {
      const scheme = CrawlerTheme.lightColorScheme;
      expect(scheme.brightness, Brightness.light);
      expect(scheme.primary, const Color(0xFF1A73E8));
      expect(scheme.primaryContainer, const Color(0xFFD3E3FD));
      expect(scheme.surface, const Color(0xFFFFFFFF));
      expect(scheme.onPrimaryContainer, const Color(0xFF041E49));
    });

    test('dark theme has soft blue primary and OLED dark palette', () {
      const scheme = CrawlerTheme.darkColorScheme;
      expect(scheme.brightness, Brightness.dark);
      expect(scheme.primary, const Color(0xFF8AB4F8));
      expect(scheme.primaryContainer, const Color(0xFF394457));
      expect(scheme.surface, const Color(0xFF1E1F20));
      expect(scheme.onPrimaryContainer, const Color(0xFFD3E3FD));
    });
  });

  group('CrawlerTheme Multi-Preset System', () {
    test('normalizeThemePresetId keeps valid IDs and defaults unknown to drive', () {
      expect(kAvailableThemePresetIds.length, 13);
      expect(normalizeThemePresetId(null), kDefaultThemePresetId);
      expect(normalizeThemePresetId('nonexistent'), kDefaultThemePresetId);
      for (final id in kAvailableThemePresetIds) {
        expect(normalizeThemePresetId(id), id);
      }
    });

    test('all 13 presets build light and dark themes with matching schemes', () {
      expect(CrawlerTheme.presets.length, 13);
      for (final preset in CrawlerTheme.presets) {
        final light = CrawlerTheme.light(preset: preset.id);
        final dark = CrawlerTheme.dark(preset: preset.id);
        expect(light.colorScheme.brightness, Brightness.light);
        expect(dark.colorScheme.brightness, Brightness.dark);
        expect(light.colorScheme.primary, preset.lightScheme.primary);
        expect(dark.colorScheme.surface, preset.darkScheme.surface);
      }
    });

    test('violet and oled presets resolve distinct primary and 0-nit dark surface', () {
      final violetLight = CrawlerTheme.light(preset: 'violet');
      final oledDark = CrawlerTheme.dark(preset: 'oled');
      expect(violetLight.colorScheme.primary, const Color(0xFF5B35D5));
      expect(oledDark.colorScheme.surface, const Color(0xFF000000));
    });

    test('all 13 presets expose readable errorContainer contrast and visible middle swatch', () {
      double contrastRatio(Color a, Color b) {
        final la = a.computeLuminance();
        final lb = b.computeLuminance();
        final lighter = la > lb ? la : lb;
        final darker = la > lb ? lb : la;
        return (lighter + 0.05) / (darker + 0.05);
      }

      for (final preset in CrawlerTheme.presets) {
        expect(
          contrastRatio(
            preset.lightScheme.onErrorContainer,
            preset.lightScheme.errorContainer,
          ),
          greaterThanOrEqualTo(4.5),
          reason: '${preset.id} light errorContainer contrast',
        );
        expect(
          contrastRatio(
            preset.darkScheme.onErrorContainer,
            preset.darkScheme.errorContainer,
          ),
          greaterThanOrEqualTo(4.5),
          reason: '${preset.id} dark errorContainer contrast',
        );
        expect(
          preset.lightSwatches[1],
          isNot(preset.lightScheme.surface),
          reason: '${preset.id} light middle swatch must differ from surface',
        );
        expect(
          preset.darkSwatches[1],
          isNot(preset.darkScheme.surface),
          reason: '${preset.id} dark middle swatch must differ from surface',
        );
      }
    });
  });
}
