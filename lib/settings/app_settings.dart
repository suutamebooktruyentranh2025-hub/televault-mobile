import 'package:flutter/material.dart';

enum AppThemePreference { system, light, dark }

enum AppLocale { vi, en }

extension AppThemePreferenceX on AppThemePreference {
  ThemeMode get themeMode => switch (this) {
        AppThemePreference.system => ThemeMode.system,
        AppThemePreference.light => ThemeMode.light,
        AppThemePreference.dark => ThemeMode.dark,
      };
}

/// Bottom navigation bar tab catalog & normalization modeled on Crawler Mobile.
final class AppTabSettings {
  const AppTabSettings._();

  static const String tabVault = 'vault';
  static const String tabShared = 'shared';
  static const String tabTags = 'tags';
  static const String tabTrash = 'trash';
  static const String tabSettings = 'settings';
  static const String tabTransfers = 'transfers';
  static const String tabDownloads = 'downloads';
  static const String tabYoutube = 'youtube';

  static const List<String> allTabIds = <String>[
    tabVault,
    tabDownloads,
    tabShared,
    tabSettings,
    tabTags,
    tabTransfers,
    tabYoutube,
    tabTrash,
  ];

  static const List<String> defaultVisibleTabIds = <String>[
    tabVault,
    tabDownloads,
    tabShared,
    tabSettings,
  ];

  static List<String> normalizeVisibleTabIds(Object? raw) {
    if (raw is! List) return defaultVisibleTabIds;
    final Set<String> seen = <String>{};
    final List<String> normalized = <String>[];
    for (final Object? item in raw) {
      if (item is! String) continue;
      if (!allTabIds.contains(item) || seen.contains(item)) continue;
      seen.add(item);
      normalized.add(item);
    }
    if (normalized.length < 2) {
      return defaultVisibleTabIds;
    }
    return normalized;
  }

  static List<String> sortTabIdsByDefaultOrder(Iterable<String> tabIds) {
    final Map<String, int> order = <String, int>{
      for (int i = 0; i < allTabIds.length; i++) allTabIds[i]: i,
    };
    final List<String> sorted = tabIds
        .where((String id) => order.containsKey(id))
        .toList(growable: true);
    sorted.sort((String a, String b) => order[a]!.compareTo(order[b]!));
    return sorted;
  }

  static String resolveTabLabel(String id, Map<String, String> labels) {
    if (id == tabShared) {
      return labels['nav_shared_short'] ?? labels['nav_shared_vaults'] ?? id;
    }
    final String? key = switch (id) {
      tabVault => 'nav_vault',
      tabTags => 'nav_tags',
      tabTrash => 'nav_trash',
      tabSettings => 'nav_settings',
      tabTransfers => 'transfers_title',
      tabDownloads => 'nav_downloads',
      tabYoutube => 'nav_youtube',
      _ => null,
    };
    if (key == null) return id;
    return labels[key] ?? id;
  }
}
