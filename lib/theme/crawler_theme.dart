import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'theme_preset_ids.dart';

/// Descriptor for one of the curated TeleVault / Crawler theme presets.
final class ThemePresetDescriptor {
  const ThemePresetDescriptor({
    required this.id,
    required this.nameKey,
    required this.descKey,
    required this.lightSwatches,
    required this.darkSwatches,
    required this.lightScheme,
    required this.darkScheme,
  });

  final String id;
  final String nameKey;
  final String descKey;
  final List<Color> lightSwatches;
  final List<Color> darkSwatches;
  final ColorScheme lightScheme;
  final ColorScheme darkScheme;
}

final class _PaletteTokens {
  const _PaletteTokens({
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.secondary,
    required this.onSecondary,
    required this.secondaryContainer,
    required this.onSecondaryContainer,
    required this.tertiary,
    required this.onTertiary,
    required this.tertiaryContainer,
    required this.onTertiaryContainer,
    required this.error,
    required this.onError,
    required this.errorContainer,
    required this.onErrorContainer,
    required this.surface,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.outline,
    required this.outlineVariant,
    required this.surfaceContainerLowest,
    required this.surfaceContainerLow,
    required this.surfaceContainer,
    required this.surfaceContainerHigh,
    required this.surfaceContainerHighest,
  });

  final Color primary;
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color secondary;
  final Color onSecondary;
  final Color secondaryContainer;
  final Color onSecondaryContainer;
  final Color tertiary;
  final Color onTertiary;
  final Color tertiaryContainer;
  final Color onTertiaryContainer;
  final Color error;
  final Color onError;
  final Color errorContainer;
  final Color onErrorContainer;
  final Color surface;
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color outline;
  final Color outlineVariant;
  final Color surfaceContainerLowest;
  final Color surfaceContainerLow;
  final Color surfaceContainer;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;

  ColorScheme toColorScheme({
    required Brightness brightness,
    required _PaletteTokens inversePeer,
  }) {
    return ColorScheme(
      brightness: brightness,
      primary: primary,
      onPrimary: onPrimary,
      primaryContainer: primaryContainer,
      onPrimaryContainer: onPrimaryContainer,
      secondary: secondary,
      onSecondary: onSecondary,
      secondaryContainer: secondaryContainer,
      onSecondaryContainer: onSecondaryContainer,
      tertiary: tertiary,
      onTertiary: onTertiary,
      tertiaryContainer: tertiaryContainer,
      onTertiaryContainer: onTertiaryContainer,
      error: error,
      onError: onError,
      errorContainer: errorContainer,
      onErrorContainer: onErrorContainer,
      surface: surface,
      onSurface: onSurface,
      onSurfaceVariant: onSurfaceVariant,
      outline: outline,
      outlineVariant: outlineVariant,
      surfaceContainerLowest: surfaceContainerLowest,
      surfaceContainerLow: surfaceContainerLow,
      surfaceContainer: surfaceContainer,
      surfaceContainerHigh: surfaceContainerHigh,
      surfaceContainerHighest: surfaceContainerHighest,
      inverseSurface: inversePeer.surface,
      onInverseSurface: inversePeer.onSurface,
      inversePrimary: inversePeer.primary,
      shadow: const Color(0xFF000000),
      scrim: const Color(0xFF000000),
    );
  }
}

ThemePresetDescriptor _buildPreset({
  required String id,
  required _PaletteTokens light,
  required _PaletteTokens dark,
}) {
  final ColorScheme lightScheme =
      light.toColorScheme(brightness: Brightness.light, inversePeer: dark);
  final ColorScheme darkScheme =
      dark.toColorScheme(brightness: Brightness.dark, inversePeer: light);
  return ThemePresetDescriptor(
    id: id,
    nameKey: 'theme_preset_$id',
    descKey: 'theme_preset_${id}_desc',
    lightSwatches: <Color>[
      lightScheme.primary,
      lightScheme.surfaceContainerHighest,
      lightScheme.secondary,
    ],
    darkSwatches: <Color>[
      darkScheme.primary,
      darkScheme.surfaceContainerHighest,
      darkScheme.secondary,
    ],
    lightScheme: lightScheme,
    darkScheme: darkScheme,
  );
}

/// Material 3 Expressive multi-preset theme system modeled after Crawler Mobile.
final class CrawlerTheme {
  CrawlerTheme._();

  static const ColorScheme lightColorScheme = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF1A73E8),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFD3E3FD),
    onPrimaryContainer: Color(0xFF041E49),
    secondary: Color(0xFF4A4458),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFDAE2F7),
    onSecondaryContainer: Color(0xFF1E192B),
    tertiary: Color(0xFF188038),
    onTertiary: Color(0xFFFFFFFF),
    error: Color(0xFFD93025),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFCE8E6),
    onErrorContainer: Color(0xFF410E0B),
    surface: Color(0xFFFFFFFF),
    onSurface: Color(0xFF202124),
    onSurfaceVariant: Color(0xFF5F6368),
    outline: Color(0xFF747775),
    outlineVariant: Color(0xFFDADCE0),
    surfaceContainerHighest: Color(0xFFF1F3F4),
    surfaceContainerHigh: Color(0xFFE9EEF6),
    surfaceContainer: Color(0xFFF0F4F9),
    surfaceContainerLow: Color(0xFFF8F9FA),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    inverseSurface: Color(0xFF303030),
    onInverseSurface: Color(0xFFF1F1F1),
    inversePrimary: Color(0xFF8AB4F8),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
  );

  static const ColorScheme darkColorScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFF8AB4F8),
    onPrimary: Color(0xFF041E49),
    primaryContainer: Color(0xFF394457),
    onPrimaryContainer: Color(0xFFD3E3FD),
    secondary: Color(0xFFADC8F2),
    onSecondary: Color(0xFF143153),
    secondaryContainer: Color(0xFF2D486B),
    onSecondaryContainer: Color(0xFF9CB7DF),
    tertiary: Color(0xFF81C995),
    onTertiary: Color(0xFF003915),
    error: Color(0xFFF28B82),
    onError: Color(0xFF601410),
    errorContainer: Color(0xFF8C1D18),
    onErrorContainer: Color(0xFFF9DEDC),
    surface: Color(0xFF1E1F20),
    onSurface: Color(0xFFE3E3E3),
    onSurfaceVariant: Color(0xFF9AA0A6),
    outline: Color(0xFF8E918F),
    outlineVariant: Color(0xFF3C4043),
    surfaceContainerHighest: Color(0xFF35363A),
    surfaceContainerHigh: Color(0xFF303134),
    surfaceContainer: Color(0xFF2D2E30),
    surfaceContainerLow: Color(0xFF242526),
    surfaceContainerLowest: Color(0xFF131313),
    inverseSurface: Color(0xFFE3E3E3),
    onInverseSurface: Color(0xFF1E1F20),
    inversePrimary: Color(0xFF1A73E8),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
  );

  static final List<ThemePresetDescriptor> presets =
      List<ThemePresetDescriptor>.unmodifiable(<ThemePresetDescriptor>[
    // 1. Google Drive Classic Blue (Default)
    ThemePresetDescriptor(
      id: 'drive',
      nameKey: 'theme_preset_drive',
      descKey: 'theme_preset_drive_desc',
      lightSwatches: <Color>[
        lightColorScheme.primary,
        lightColorScheme.surfaceContainerHighest,
        lightColorScheme.tertiary,
      ],
      darkSwatches: <Color>[
        darkColorScheme.primary,
        darkColorScheme.surfaceContainerHighest,
        darkColorScheme.tertiary,
      ],
      lightScheme: lightColorScheme,
      darkScheme: darkColorScheme,
    ),

    // 2. Violet Iris — Material 3 Expressive
    _buildPreset(
      id: 'violet',
      light: const _PaletteTokens(
        primary: Color(0xFF5B35D5),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFEAE2FF),
        onPrimaryContainer: Color(0xFF230B68),
        secondary: Color(0xFFB53370),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFFFE0EC),
        onSecondaryContainer: Color(0xFF4B0628),
        tertiary: Color(0xFF0E7B73),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFCEFAF4),
        onTertiaryContainer: Color(0xFF02302C),
        error: Color(0xFFBA1A1A),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFFFDAD6),
        onErrorContainer: Color(0xFF410002),
        surface: Color(0xFFFAF7FF),
        onSurface: Color(0xFF1A1526),
        onSurfaceVariant: Color(0xFF4A435C),
        outline: Color(0xFF7B7290),
        outlineVariant: Color(0xFFD2C8E6),
        surfaceContainerLowest: Color(0xFFFFFFFF),
        surfaceContainerLow: Color(0xFFF3EDFF),
        surfaceContainer: Color(0xFFECE4FA),
        surfaceContainerHigh: Color(0xFFE3DAF5),
        surfaceContainerHighest: Color(0xFFDAD0EE),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFCDBDFF),
        onPrimary: Color(0xFF290D78),
        primaryContainer: Color(0xFF4221A8),
        onPrimaryContainer: Color(0xFFEFE8FF),
        secondary: Color(0xFFFF8FC1),
        onSecondary: Color(0xFF4F072B),
        secondaryContainer: Color(0xFF7C1C4B),
        onSecondaryContainer: Color(0xFFFFE4F0),
        tertiary: Color(0xFF67E2D6),
        onTertiary: Color(0xFF003733),
        tertiaryContainer: Color(0xFF09564F),
        onTertiaryContainer: Color(0xFFC4FFF7),
        error: Color(0xFFFFB4AB),
        onError: Color(0xFF690005),
        errorContainer: Color(0xFF93000A),
        onErrorContainer: Color(0xFFFFDAD6),
        surface: Color(0xFF120E1D),
        onSurface: Color(0xFFF0EBF9),
        onSurfaceVariant: Color(0xFFC5BBD8),
        outline: Color(0xFF8E84A5),
        outlineVariant: Color(0xFF43385C),
        surfaceContainerLowest: Color(0xFF0D0916),
        surfaceContainerLow: Color(0xFF1A1527),
        surfaceContainer: Color(0xFF211B31),
        surfaceContainerHigh: Color(0xFF2B243E),
        surfaceContainerHighest: Color(0xFF362E4D),
      ),
    ),

    // 3. Matcha Eco — Eco-Futurism 2026
    _buildPreset(
      id: 'matcha',
      light: const _PaletteTokens(
        primary: Color(0xFF3D6B22),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFD8F2C2),
        onPrimaryContainer: Color(0xFF132904),
        secondary: Color(0xFF9A5610),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFFFE4C4),
        onSecondaryContainer: Color(0xFF371A00),
        tertiary: Color(0xFF276C63),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFCCF4EC),
        onTertiaryContainer: Color(0xFF052C27),
        error: Color(0xFFB8251E),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFFFDAD5),
        onErrorContainer: Color(0xFF410201),
        surface: Color(0xFFF5F7EE),
        onSurface: Color(0xFF191E14),
        onSurfaceVariant: Color(0xFF464F3D),
        outline: Color(0xFF747F69),
        outlineVariant: Color(0xFFC6D1B8),
        surfaceContainerLowest: Color(0xFFFCFDF8),
        surfaceContainerLow: Color(0xFFEEF2E4),
        surfaceContainer: Color(0xFFE6ECDA),
        surfaceContainerHigh: Color(0xFFDCE4CE),
        surfaceContainerHighest: Color(0xFFD2DCC1),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFA8DC84),
        onPrimary: Color(0xFF183308),
        primaryContainer: Color(0xFF2B4D15),
        onPrimaryContainer: Color(0xFFE2F9CF),
        secondary: Color(0xFFF4BA72),
        onSecondary: Color(0xFF432200),
        secondaryContainer: Color(0xFF653907),
        onSecondaryContainer: Color(0xFFFFE9CE),
        tertiary: Color(0xFF7ADAC9),
        onTertiary: Color(0xFF003730),
        tertiaryContainer: Color(0xFF11554D),
        onTertiaryContainer: Color(0xFFC8FAF0),
        error: Color(0xFFFFB4A9),
        onError: Color(0xFF680302),
        errorContainer: Color(0xFF8D1712),
        onErrorContainer: Color(0xFFFFDAD5),
        surface: Color(0xFF10150D),
        onSurface: Color(0xFFE7EDE0),
        onSurfaceVariant: Color(0xFFB9C4AE),
        outline: Color(0xFF828E76),
        outlineVariant: Color(0xFF38472F),
        surfaceContainerLowest: Color(0xFF0B0F09),
        surfaceContainerLow: Color(0xFF171E13),
        surfaceContainer: Color(0xFF1E2719),
        surfaceContainerHigh: Color(0xFF283322),
        surfaceContainerHighest: Color(0xFF33402B),
      ),
    ),

    // 4. Terracotta Glow — Earthen Glow 2026–2027
    _buildPreset(
      id: 'terracotta',
      light: const _PaletteTokens(
        primary: Color(0xFFB34224),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFFFDDD3),
        onPrimaryContainer: Color(0xFF3E0D02),
        secondary: Color(0xFF4E682B),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFDFEFBF),
        onSecondaryContainer: Color(0xFF162404),
        tertiary: Color(0xFF8A5B14),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFFFE6BC),
        onTertiaryContainer: Color(0xFF301D00),
        error: Color(0xFFB3261E),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFF9DEDC),
        onErrorContainer: Color(0xFF410E0B),
        surface: Color(0xFFFCF4EE),
        onSurface: Color(0xFF241914),
        onSurfaceVariant: Color(0xFF59463E),
        outline: Color(0xFF8B7368),
        outlineVariant: Color(0xFFDEC7BA),
        surfaceContainerLowest: Color(0xFFFFFBF8),
        surfaceContainerLow: Color(0xFFF7EAE1),
        surfaceContainer: Color(0xFFF0E0D5),
        surfaceContainerHigh: Color(0xFFE7D4C7),
        surfaceContainerHighest: Color(0xFFDEC8B9),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFFFA88F),
        onPrimary: Color(0xFF541404),
        primaryContainer: Color(0xFF7D2912),
        onPrimaryContainer: Color(0xFFFFE2D9),
        secondary: Color(0xFFBBD48C),
        onSecondary: Color(0xFF213208),
        secondaryContainer: Color(0xFF384D1B),
        onSecondaryContainer: Color(0xFFE6F4CA),
        tertiary: Color(0xFFF3C270),
        onTertiary: Color(0xFF3F2600),
        tertiaryContainer: Color(0xFF5E3C06),
        onTertiaryContainer: Color(0xFFFFE8C4),
        error: Color(0xFFF2B8B5),
        onError: Color(0xFF601410),
        errorContainer: Color(0xFF8C1D18),
        onErrorContainer: Color(0xFFF9DEDC),
        surface: Color(0xFF1A110E),
        onSurface: Color(0xFFF5E7E0),
        onSurfaceVariant: Color(0xFFCEB9AF),
        outline: Color(0xFF978177),
        outlineVariant: Color(0xFF523D34),
        surfaceContainerLowest: Color(0xFF120B08),
        surfaceContainerLow: Color(0xFF231814),
        surfaceContainer: Color(0xFF2C1F1A),
        surfaceContainerHigh: Color(0xFF382822),
        surfaceContainerHighest: Color(0xFF45332B),
      ),
    ),

    // 5. Abyssal Biolume — Digital Frontier 2026–2027
    _buildPreset(
      id: 'bioluminescent',
      light: const _PaletteTokens(
        primary: Color(0xFF006B7D),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFC2F4FD),
        onPrimaryContainer: Color(0xFF00262E),
        secondary: Color(0xFFC2415E),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFFFDCE4),
        onSecondaryContainer: Color(0xFF460516),
        tertiary: Color(0xFF3E56C4),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFDFE4FF),
        onTertiaryContainer: Color(0xFF0A1B59),
        error: Color(0xFFBA1A1A),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFFFDAD6),
        onErrorContainer: Color(0xFF410002),
        surface: Color(0xFFEFF9FB),
        onSurface: Color(0xFF0E1E24),
        onSurfaceVariant: Color(0xFF3E555E),
        outline: Color(0xFF6B848E),
        outlineVariant: Color(0xFFBCD5DC),
        surfaceContainerLowest: Color(0xFFF8FEFF),
        surfaceContainerLow: Color(0xFFE5F3F6),
        surfaceContainer: Color(0xFFDBEDF1),
        surfaceContainerHigh: Color(0xFFCFE5EA),
        surfaceContainerHighest: Color(0xFFC3DCE3),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFF4CEAD6),
        onPrimary: Color(0xFF00332E),
        primaryContainer: Color(0xFF005249),
        onPrimaryContainer: Color(0xFFBDFFF5),
        secondary: Color(0xFFFF8BA7),
        onSecondary: Color(0xFF4D081B),
        secondaryContainer: Color(0xFF781A33),
        onSecondaryContainer: Color(0xFFFFE0E7),
        tertiary: Color(0xFF9EB2FF),
        onTertiary: Color(0xFF0E2163),
        tertiaryContainer: Color(0xFF273B89),
        onTertiaryContainer: Color(0xFFE2E7FF),
        error: Color(0xFFFFB4AB),
        onError: Color(0xFF690005),
        errorContainer: Color(0xFF93000A),
        onErrorContainer: Color(0xFFFFDAD6),
        surface: Color(0xFF06131A),
        onSurface: Color(0xFFE0F4F7),
        onSurfaceVariant: Color(0xFFA9CAD1),
        outline: Color(0xFF6A8D96),
        outlineVariant: Color(0xFF264352),
        surfaceContainerLowest: Color(0xFF030B10),
        surfaceContainerLow: Color(0xFF0C1C25),
        surfaceContainer: Color(0xFF12242F),
        surfaceContainerHigh: Color(0xFF1A303D),
        surfaceContainerHighest: Color(0xFF233C4C),
      ),
    ),

    // 6. Saffron Amber — Solar Expressive 2026
    _buildPreset(
      id: 'amber',
      light: const _PaletteTokens(
        primary: Color(0xFF965100),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFFFE2BD),
        onPrimaryContainer: Color(0xFF311600),
        secondary: Color(0xFF2C5AA0),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFD8E6FF),
        onSecondaryContainer: Color(0xFF05204D),
        tertiary: Color(0xFF4F6A29),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFDFF0BE),
        onTertiaryContainer: Color(0xFF162503),
        error: Color(0xFFBA1A1A),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFFFDAD6),
        onErrorContainer: Color(0xFF410002),
        surface: Color(0xFFFCF7EC),
        onSurface: Color(0xFF221B0F),
        onSurfaceVariant: Color(0xFF574B37),
        outline: Color(0xFF87775F),
        outlineVariant: Color(0xFFD9CAAE),
        surfaceContainerLowest: Color(0xFFFFFDF7),
        surfaceContainerLow: Color(0xFFF6EEDF),
        surfaceContainer: Color(0xFFEFE5D2),
        surfaceContainerHigh: Color(0xFFE6DAC2),
        surfaceContainerHighest: Color(0xFFDDCFAE),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFFFB866),
        onPrimary: Color(0xFF442100),
        primaryContainer: Color(0xFF683600),
        onPrimaryContainer: Color(0xFFFFE5C7),
        secondary: Color(0xFF94BCFF),
        onSecondary: Color(0xFF07285C),
        secondaryContainer: Color(0xFF1D4280),
        onSecondaryContainer: Color(0xFFE0ECFF),
        tertiary: Color(0xFFB5D486),
        onTertiary: Color(0xFF1E3204),
        tertiaryContainer: Color(0xFF354E15),
        onTertiaryContainer: Color(0xFFE4F5C6),
        error: Color(0xFFFFB4AB),
        onError: Color(0xFF690005),
        errorContainer: Color(0xFF93000A),
        onErrorContainer: Color(0xFFFFDAD6),
        surface: Color(0xFF161209),
        onSurface: Color(0xFFF4EAD9),
        onSurfaceVariant: Color(0xFFCBC0AC),
        outline: Color(0xFF938774),
        outlineVariant: Color(0xFF4A3F29),
        surfaceContainerLowest: Color(0xFF0F0C05),
        surfaceContainerLow: Color(0xFF201A0E),
        surfaceContainer: Color(0xFF282113),
        surfaceContainerHigh: Color(0xFF332B1A),
        surfaceContainerHighest: Color(0xFF403622),
      ),
    ),

    // 7. Rosewood Cloud — Soft Editorial 2026–2027
    _buildPreset(
      id: 'rosewood',
      light: const _PaletteTokens(
        primary: Color(0xFFA62D50),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFFFD9E2),
        onPrimaryContainer: Color(0xFF400317),
        secondary: Color(0xFF6B4C8C),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFEEDFFF),
        onSecondaryContainer: Color(0xFF281142),
        tertiary: Color(0xFF2C6D6B),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFCBEFEC),
        onTertiaryContainer: Color(0xFF052A29),
        error: Color(0xFFB3261E),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFF9DEDC),
        onErrorContainer: Color(0xFF410E0B),
        surface: Color(0xFFFCF3F5),
        onSurface: Color(0xFF24161B),
        onSurfaceVariant: Color(0xFF5B444C),
        outline: Color(0xFF8C707A),
        outlineVariant: Color(0xFFDDC3CC),
        surfaceContainerLowest: Color(0xFFFFF9FA),
        surfaceContainerLow: Color(0xFFF7EAEE),
        surfaceContainer: Color(0xFFF0E0E5),
        surfaceContainerHigh: Color(0xFFE7D3DA),
        surfaceContainerHighest: Color(0xFFDEC6CF),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFFF99B4),
        onPrimary: Color(0xFF4D081D),
        primaryContainer: Color(0xFF7A1836),
        onPrimaryContainer: Color(0xFFFFE0E8),
        secondary: Color(0xFFD4B6F7),
        onSecondary: Color(0xFF2F164B),
        secondaryContainer: Color(0xFF4A2C6B),
        onSecondaryContainer: Color(0xFFF2E6FF),
        tertiary: Color(0xFF7BD8D4),
        onTertiary: Color(0xFF003533),
        tertiaryContainer: Color(0xFF165351),
        onTertiaryContainer: Color(0xFFCCF7F5),
        error: Color(0xFFF2B8B5),
        onError: Color(0xFF601410),
        errorContainer: Color(0xFF8C1D18),
        onErrorContainer: Color(0xFFF9DEDC),
        surface: Color(0xFF191014),
        onSurface: Color(0xFFF5E6EB),
        onSurfaceVariant: Color(0xFFCEB7BF),
        outline: Color(0xFF967F87),
        outlineVariant: Color(0xFF513942),
        surfaceContainerLowest: Color(0xFF11090C),
        surfaceContainerLow: Color(0xFF22171C),
        surfaceContainer: Color(0xFF2B1E24),
        surfaceContainerHigh: Color(0xFF37272E),
        surfaceContainerHighest: Color(0xFF44313A),
      ),
    ),

    // 8. Warm Paper — Soft Low-Glare Paper
    _buildPreset(
      id: 'sepia',
      light: const _PaletteTokens(
        primary: Color(0xFF7A4A21),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFF5DFCA),
        onPrimaryContainer: Color(0xFF2D1604),
        secondary: Color(0xFF536738),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFDFECC9),
        onSecondaryContainer: Color(0xFF172208),
        tertiary: Color(0xFF9B4E2D),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFFFE0D4),
        onTertiaryContainer: Color(0xFF371203),
        error: Color(0xFFB3261E),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFF9DEDC),
        onErrorContainer: Color(0xFF410E0B),
        surface: Color(0xFFF5EFE4),
        onSurface: Color(0xFF261E16),
        onSurfaceVariant: Color(0xFF5C4E41),
        outline: Color(0xFF8B7B6B),
        outlineVariant: Color(0xFFD3C2AC),
        surfaceContainerLowest: Color(0xFFFBF7F0),
        surfaceContainerLow: Color(0xFFEFE6D8),
        surfaceContainer: Color(0xFFE7DCCB),
        surfaceContainerHigh: Color(0xFFDDD0BC),
        surfaceContainerHighest: Color(0xFFD3C4AD),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFE4AE7F),
        onPrimary: Color(0xFF422208),
        primaryContainer: Color(0xFF5E3715),
        onPrimaryContainer: Color(0xFFFCE5D2),
        secondary: Color(0xFFB8CE97),
        onSecondary: Color(0xFF20300E),
        secondaryContainer: Color(0xFF384C21),
        onSecondaryContainer: Color(0xFFE2F0CC),
        tertiary: Color(0xFFF5AE91),
        onTertiary: Color(0xFF491806),
        tertiaryContainer: Color(0xFF6D2C14),
        onTertiaryContainer: Color(0xFFFFE3D8),
        error: Color(0xFFF2B8B5),
        onError: Color(0xFF601410),
        errorContainer: Color(0xFF8C1D18),
        onErrorContainer: Color(0xFFF9DEDC),
        surface: Color(0xFF19140F),
        onSurface: Color(0xFFEFE6DB),
        onSurfaceVariant: Color(0xFFC6B8A8),
        outline: Color(0xFF8E8070),
        outlineVariant: Color(0xFF4C4034),
        surfaceContainerLowest: Color(0xFF110D09),
        surfaceContainerLow: Color(0xFF221C16),
        surfaceContainer: Color(0xFF2B241D),
        surfaceContainerHigh: Color(0xFF362D25),
        surfaceContainerHighest: Color(0xFF42382E),
      ),
    ),

    // 9. Nordic Glacier — Arctic Mineral 2026
    _buildPreset(
      id: 'nord',
      light: const _PaletteTokens(
        primary: Color(0xFF1E5E8F),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFD4EAFF),
        onPrimaryContainer: Color(0xFF04233C),
        secondary: Color(0xFF3E726B),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFCEEFE9),
        onSecondaryContainer: Color(0xFF082A25),
        tertiary: Color(0xFF5A5C99),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFE2E2FF),
        onTertiaryContainer: Color(0xFF161847),
        error: Color(0xFFB52B36),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFFFD9DC),
        onErrorContainer: Color(0xFF410309),
        surface: Color(0xFFEEF4F8),
        onSurface: Color(0xFF18222B),
        onSurfaceVariant: Color(0xFF465766),
        outline: Color(0xFF728696),
        outlineVariant: Color(0xFFBED0DF),
        surfaceContainerLowest: Color(0xFFF8FBFD),
        surfaceContainerLow: Color(0xFFE4EDF4),
        surfaceContainer: Color(0xFFDCE7F0),
        surfaceContainerHigh: Color(0xFFD1DFE9),
        surfaceContainerHighest: Color(0xFFC5D6E3),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFF88C6F2),
        onPrimary: Color(0xFF052C47),
        primaryContainer: Color(0xFF16476D),
        onPrimaryContainer: Color(0xFFDCEFFF),
        secondary: Color(0xFF87D3C7),
        onSecondary: Color(0xFF07332D),
        secondaryContainer: Color(0xFF1D5149),
        onSecondaryContainer: Color(0xFFD3F6F0),
        tertiary: Color(0xFFB6B8F7),
        onTertiary: Color(0xFF1C1E52),
        tertiaryContainer: Color(0xFF383A73),
        onTertiaryContainer: Color(0xFFE7E8FF),
        error: Color(0xFFFFAEB5),
        onError: Color(0xFF63050F),
        errorContainer: Color(0xFF8B1622),
        onErrorContainer: Color(0xFFFFD9DC),
        surface: Color(0xFF0E161E),
        onSurface: Color(0xFFE3ECF2),
        onSurfaceVariant: Color(0xFFB3C3CF),
        outline: Color(0xFF768A9B),
        outlineVariant: Color(0xFF2F4356),
        surfaceContainerLowest: Color(0xFF090F14),
        surfaceContainerLow: Color(0xFF15202B),
        surfaceContainer: Color(0xFF1B2836),
        surfaceContainerHigh: Color(0xFF233343),
        surfaceContainerHighest: Color(0xFF2D4053),
      ),
    ),

    // 10. Emerald Jade — Botanical Mineral 2026
    _buildPreset(
      id: 'emerald',
      light: const _PaletteTokens(
        primary: Color(0xFF0B7351),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFC4F7DF),
        onPrimaryContainer: Color(0xFF002618),
        secondary: Color(0xFF8F6014),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFFFE4BA),
        onSecondaryContainer: Color(0xFF311E00),
        tertiary: Color(0xFF1F637A),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFCBEFFF),
        onTertiaryContainer: Color(0xFF022532),
        error: Color(0xFFBA1A1A),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFFFDAD6),
        onErrorContainer: Color(0xFF410002),
        surface: Color(0xFFEEF8F3),
        onSurface: Color(0xFF11211A),
        onSurfaceVariant: Color(0xFF3F594E),
        outline: Color(0xFF6B897C),
        outlineVariant: Color(0xFFB9D7C9),
        surfaceContainerLowest: Color(0xFFF7FCF9),
        surfaceContainerLow: Color(0xFFE2F2EA),
        surfaceContainer: Color(0xFFD8ECE2),
        surfaceContainerHigh: Color(0xFFCBE4D8),
        surfaceContainerHighest: Color(0xFFBEDCCA),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFF54E3AA),
        onPrimary: Color(0xFF003622),
        primaryContainer: Color(0xFF05573A),
        onPrimaryContainer: Color(0xFFCAFFE7),
        secondary: Color(0xFFF0C173),
        onSecondary: Color(0xFF3D2500),
        secondaryContainer: Color(0xFF5B3B05),
        onSecondaryContainer: Color(0xFFFFE7C1),
        tertiary: Color(0xFF7CD2F0),
        onTertiary: Color(0xFF022F3E),
        tertiaryContainer: Color(0xFF164C60),
        onTertiaryContainer: Color(0xFFD2F2FF),
        error: Color(0xFFFFB4AB),
        onError: Color(0xFF690005),
        errorContainer: Color(0xFF93000A),
        onErrorContainer: Color(0xFFFFDAD6),
        surface: Color(0xFF081711),
        onSurface: Color(0xFFDFEFE7),
        onSurfaceVariant: Color(0xFFACC7BA),
        outline: Color(0xFF6F8F80),
        outlineVariant: Color(0xFF294D3D),
        surfaceContainerLowest: Color(0xFF040E0A),
        surfaceContainerLow: Color(0xFF0F221A),
        surfaceContainer: Color(0xFF152B21),
        surfaceContainerHigh: Color(0xFF1D382B),
        surfaceContainerHighest: Color(0xFF264637),
      ),
    ),

    // 11. Tangerine Dusk — Horizon Expressive 2026–2027
    _buildPreset(
      id: 'sunset',
      light: const _PaletteTokens(
        primary: Color(0xFFC23B1A),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFFFDAD0),
        onPrimaryContainer: Color(0xFF420B00),
        secondary: Color(0xFF4556A8),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFDEE2FF),
        onSecondaryContainer: Color(0xFF0E1B54),
        tertiary: Color(0xFF8D5912),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFFFE5BD),
        onTertiaryContainer: Color(0xFF301D00),
        error: Color(0xFFB3261E),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFF9DEDC),
        onErrorContainer: Color(0xFF410E0B),
        surface: Color(0xFFFFF5F0),
        onSurface: Color(0xFF261712),
        onSurfaceVariant: Color(0xFF5D453E),
        outline: Color(0xFF907168),
        outlineVariant: Color(0xFFDFC3B7),
        surfaceContainerLowest: Color(0xFFFFFCFA),
        surfaceContainerLow: Color(0xFFFAEAE2),
        surfaceContainer: Color(0xFFF4DFD5),
        surfaceContainerHigh: Color(0xFFECD2C6),
        surfaceContainerHighest: Color(0xFFE3C5B7),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFFF8F6B),
        onPrimary: Color(0xFF521000),
        primaryContainer: Color(0xFF82230B),
        onPrimaryContainer: Color(0xFFFFE0D6),
        secondary: Color(0xFFA4B3FF),
        onSecondary: Color(0xFF122163),
        secondaryContainer: Color(0xFF2A3980),
        onSecondaryContainer: Color(0xFFE3E6FF),
        tertiary: Color(0xFFF3C06E),
        onTertiary: Color(0xFF3E2500),
        tertiaryContainer: Color(0xFF5C3905),
        onTertiaryContainer: Color(0xFFFFE8C4),
        error: Color(0xFFF2B8B5),
        onError: Color(0xFF601410),
        errorContainer: Color(0xFF8C1D18),
        onErrorContainer: Color(0xFFF9DEDC),
        surface: Color(0xFF1B110E),
        onSurface: Color(0xFFF7E7E1),
        onSurfaceVariant: Color(0xFFD0B8B0),
        outline: Color(0xFF9B7F76),
        outlineVariant: Color(0xFF543B32),
        surfaceContainerLowest: Color(0xFF120A08),
        surfaceContainerLow: Color(0xFF251814),
        surfaceContainer: Color(0xFF2F1F1A),
        surfaceContainerHigh: Color(0xFF3B2822),
        surfaceContainerHighest: Color(0xFF48322A),
      ),
    ),

    // 12. Synthwave Acid — Acid Future 2026
    _buildPreset(
      id: 'cyberpunk',
      light: const _PaletteTokens(
        primary: Color(0xFFAF1684),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFFFD6F0),
        onPrimaryContainer: Color(0xFF41002E),
        secondary: Color(0xFF006B80),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFC0F4FF),
        onSecondaryContainer: Color(0xFF00252E),
        tertiary: Color(0xFF643AD6),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFE8DDFF),
        onTertiaryContainer: Color(0xFF200663),
        error: Color(0xFFC2183C),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFFFD9DF),
        onErrorContainer: Color(0xFF450211),
        surface: Color(0xFFFCF4FF),
        onSurface: Color(0xFF201329),
        onSurfaceVariant: Color(0xFF544062),
        outline: Color(0xFF836A95),
        outlineVariant: Color(0xFFD5BBE4),
        surfaceContainerLowest: Color(0xFFFEF9FF),
        surfaceContainerLow: Color(0xFFF5E9FB),
        surfaceContainer: Color(0xFFEEDEF7),
        surfaceContainerHigh: Color(0xFFE4CEF1),
        surfaceContainerHighest: Color(0xFFDABEEB),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFFF6BE0),
        onPrimary: Color(0xFF4D003B),
        primaryContainer: Color(0xFF7C0962),
        onPrimaryContainer: Color(0xFFFFE0F6),
        secondary: Color(0xFF45E4FF),
        onSecondary: Color(0xFF00323D),
        secondaryContainer: Color(0xFF005263),
        onSecondaryContainer: Color(0xFFC9F6FF),
        tertiary: Color(0xFFB59CFF),
        onTertiary: Color(0xFF260870),
        tertiaryContainer: Color(0xFF41209C),
        onTertiaryContainer: Color(0xFFEBE2FF),
        error: Color(0xFFFF8DA1),
        onError: Color(0xFF590216),
        errorContainer: Color(0xFF880C28),
        onErrorContainer: Color(0xFFFFDCE2),
        surface: Color(0xFF0C0617),
        onSurface: Color(0xFFF2E8FF),
        onSurfaceVariant: Color(0xFFC3B3DA),
        outline: Color(0xFF8670A3),
        outlineVariant: Color(0xFF3E2C66),
        surfaceContainerLowest: Color(0xFF07030F),
        surfaceContainerLow: Color(0xFF150D26),
        surfaceContainer: Color(0xFF1D1333),
        surfaceContainerHigh: Color(0xFF271B42),
        surfaceContainerHighest: Color(0xFF322354),
      ),
    ),

    // 13. Monochrome OLED — Pure Editorial Ink & 0-nit Pitch Black
    _buildPreset(
      id: 'oled',
      light: const _PaletteTokens(
        primary: Color(0xFF1C1C22),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFE2E3E8),
        onPrimaryContainer: Color(0xFF111116),
        secondary: Color(0xFF1D5FD6),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFDCE7FF),
        onSecondaryContainer: Color(0xFF062159),
        tertiary: Color(0xFF4B5563),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFE5E7EB),
        onTertiaryContainer: Color(0xFF181C22),
        error: Color(0xFFBA1A1A),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFFFDAD6),
        onErrorContainer: Color(0xFF410002),
        surface: Color(0xFFF5F5F7),
        onSurface: Color(0xFF141418),
        onSurfaceVariant: Color(0xFF50525C),
        outline: Color(0xFF7C7F8C),
        outlineVariant: Color(0xFFCCCCD6),
        surfaceContainerLowest: Color(0xFFFFFFFF),
        surfaceContainerLow: Color(0xFFECECF0),
        surfaceContainer: Color(0xFFE4E4E9),
        surfaceContainerHigh: Color(0xFFDADAE0),
        surfaceContainerHighest: Color(0xFFCFCFD7),
      ),
      dark: const _PaletteTokens(
        primary: Color(0xFFF4F4F6),
        onPrimary: Color(0xFF111114),
        primaryContainer: Color(0xFF27272E),
        onPrimaryContainer: Color(0xFFF4F4F6),
        secondary: Color(0xFF73AAFF),
        onSecondary: Color(0xFF062559),
        secondaryContainer: Color(0xFF153C7A),
        onSecondaryContainer: Color(0xFFE2ECFF),
        tertiary: Color(0xFFB4BAC4),
        onTertiary: Color(0xFF1A1D24),
        tertiaryContainer: Color(0xFF2C313A),
        onTertiaryContainer: Color(0xFFECEEF2),
        error: Color(0xFFFFB4AB),
        onError: Color(0xFF690005),
        errorContainer: Color(0xFF93000A),
        onErrorContainer: Color(0xFFFFDAD6),
        surface: Color(0xFF000000),
        onSurface: Color(0xFFF3F3F6),
        onSurfaceVariant: Color(0xFFB2B4BE),
        outline: Color(0xFF767985),
        outlineVariant: Color(0xFF2D2D36),
        surfaceContainerLowest: Color(0xFF000000),
        surfaceContainerLow: Color(0xFF0D0D10),
        surfaceContainer: Color(0xFF15151A),
        surfaceContainerHigh: Color(0xFF1E1E24),
        surfaceContainerHighest: Color(0xFF282830),
      ),
    ),
  ]);

  static ThemePresetDescriptor findPreset(String presetId) {
    final String resolvedId = normalizeThemePresetId(presetId);
    return presets.firstWhere(
      (ThemePresetDescriptor p) => p.id == resolvedId,
      orElse: () => presets.first,
    );
  }

  /// Can be set to false in tests to avoid runtime GoogleFonts fetching.
  static bool useGoogleFonts = true;

  static bool _isTestEnvironment() {
    if (!useGoogleFonts) return true;
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains('Test');
    } catch (_) {
      return true;
    }
  }

  static TextTheme _buildTextTheme(TextTheme baseText, ColorScheme colorScheme) {
    if (_isTestEnvironment()) {
      return baseText.apply(
        bodyColor: colorScheme.onSurface,
        displayColor: colorScheme.onSurface,
      );
    }
    try {
      return GoogleFonts.interTextTheme(baseText).apply(
        bodyColor: colorScheme.onSurface,
        displayColor: colorScheme.onSurface,
      );
    } catch (_) {
      return baseText.apply(
        bodyColor: colorScheme.onSurface,
        displayColor: colorScheme.onSurface,
      );
    }
  }

  static ThemeData light({String preset = kDefaultThemePresetId}) {
    final ThemePresetDescriptor descriptor = findPreset(preset);
    return _buildTheme(descriptor.lightScheme);
  }

  static ThemeData dark({String preset = kDefaultThemePresetId}) {
    final ThemePresetDescriptor descriptor = findPreset(preset);
    return _buildTheme(descriptor.darkScheme);
  }

  static ThemeData _buildTheme(ColorScheme colorScheme) {
    final bool isDark = colorScheme.brightness == Brightness.dark;
    final TextTheme baseText = ThemeData(brightness: colorScheme.brightness).textTheme;
    final TextTheme textTheme = _buildTextTheme(baseText, colorScheme);
    final BorderSide cardSide = BorderSide(
      color: colorScheme.outlineVariant.withValues(alpha: isDark ? 0.55 : 0.45),
      width: 1,
    );
    final OutlineInputBorder baseInputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(
        color: colorScheme.outlineVariant.withValues(alpha: isDark ? 0.38 : 0.55),
      ),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: colorScheme.surface,
      textTheme: textTheme,
      dividerColor: colorScheme.outlineVariant.withValues(alpha: isDark ? 0.4 : 0.55),
      appBarTheme: AppBarTheme(
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: textTheme.titleMedium?.copyWith(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
          color: colorScheme.onSurface,
        ),
      ),
      cardTheme: CardThemeData(
        color: isDark
            ? colorScheme.surfaceContainer
            : colorScheme.surfaceContainerLow,
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: cardSide,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          minimumSize: const Size(0, 42),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          minimumSize: const Size(0, 42),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.7),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: colorScheme.primary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark
            ? colorScheme.surfaceContainerHigh
            : colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: baseInputBorder,
        enabledBorder: baseInputBorder,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.45),
        ),
        selectedColor: colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.12),
        secondarySelectedColor:
            colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.12),
        checkmarkColor: colorScheme.primary,
        backgroundColor: isDark
            ? colorScheme.surfaceContainerHigh
            : colorScheme.surfaceContainerLow,
        labelStyle: textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w500,
          color: colorScheme.onSurface,
        ),
        secondaryLabelStyle: textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w600,
          color: colorScheme.primary,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.55),
          ),
          selectedBackgroundColor:
              colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.12),
          selectedForegroundColor: colorScheme.primary,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: colorScheme.outlineVariant,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor:
            isDark ? colorScheme.surfaceContainerHigh : colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        elevation: 4,
        surfaceTintColor: Colors.transparent,
        color: isDark ? colorScheme.surfaceContainerHigh : colorScheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      dividerTheme: DividerThemeData(
        color: colorScheme.outlineVariant.withValues(alpha: 0.35),
        thickness: 0.5,
        space: 1,
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll<double>(5.0),
        radius: const Radius.circular(999),
        thumbColor: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged)) {
            return colorScheme.onSurfaceVariant.withValues(alpha: 0.55);
          }
          return colorScheme.outlineVariant.withValues(alpha: isDark ? 0.7 : 0.85);
        }),
        trackColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        trackBorderColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colorScheme.primary,
        foregroundColor: colorScheme.onPrimary,
        elevation: 3,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 64,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        labelPadding: const EdgeInsets.only(top: 4, left: 2, right: 2),
        iconTheme: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(
              size: 22,
              color: colorScheme.primary,
            );
          }
          return IconThemeData(size: 22, color: colorScheme.onSurfaceVariant);
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
          if (states.contains(WidgetState.selected)) {
            return textTheme.labelSmall?.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: colorScheme.primary,
            );
          }
          return textTheme.labelSmall?.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            color: colorScheme.onSurfaceVariant,
          );
        }),
        indicatorColor:
            colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.12),
        indicatorShape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colorScheme.surface,
        indicatorColor:
            colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.12),
        indicatorShape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        selectedIconTheme: IconThemeData(
          color: colorScheme.primary,
          size: 22,
        ),
        unselectedIconTheme: IconThemeData(
          color: colorScheme.onSurfaceVariant,
          size: 22,
        ),
        selectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w600,
          color: colorScheme.primary,
        ),
        unselectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w500,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
