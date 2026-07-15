/// Canonical 2026-2027 theme preset identifiers and Google Drive default.
const String kDefaultThemePresetId = 'drive';

const List<String> kAvailableThemePresetIds = <String>[
  'drive',
  'violet',
  'matcha',
  'terracotta',
  'bioluminescent',
  'amber',
  'rosewood',
  'sepia',
  'nord',
  'emerald',
  'sunset',
  'cyberpunk',
  'oled',
];

/// Resolves [rawPreset] to a supported preset ID or [kDefaultThemePresetId].
String normalizeThemePresetId(String? rawPreset) {
  final String candidate = rawPreset ?? kDefaultThemePresetId;
  if (kAvailableThemePresetIds.contains(candidate)) {
    return candidate;
  }
  return kDefaultThemePresetId;
}
