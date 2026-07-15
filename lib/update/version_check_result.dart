import 'package:flutter/foundation.dart';

/// Result of comparing local app version against the latest GitHub Release.
@immutable
final class VersionCheckResult {
  const VersionCheckResult({
    required this.currentVersion,
    required this.remoteVersion,
    required this.hasUpdate,
    required this.row,
    this.launchUri,
    this.source = 'github',
    this.releaseUrl,
    this.assetName,
    this.assetSizeBytes,
  });

  final String currentVersion;
  final String remoteVersion;
  final bool hasUpdate;
  final Map<String, String> row;
  final Uri? launchUri;
  final String source;
  final Uri? releaseUrl;
  final String? assetName;
  final int? assetSizeBytes;

  /// Release date string if provided (e.g. `2026-12-19`).
  String? get releaseDate {
    final String? d = row['release_date']?.trim() ?? row['date']?.trim();
    return d != null && d.isNotEmpty ? d : null;
  }

  /// Localized release notes / changelog string.
  String? noteForLocale(bool isVietnamese) {
    final String key = isVietnamese ? 'notes_vi' : 'notes_en';
    final String? n = row[key]?.trim();
    if (n != null && n.isNotEmpty) return n;

    final String? changelog = row['changelog']?.trim();
    if (changelog != null && changelog.isNotEmpty) return changelog;

    final String? releaseNotes = row['release_notes']?.trim();
    if (releaseNotes != null && releaseNotes.isNotEmpty) return releaseNotes;

    final String? fallback = row['notes']?.trim();
    return fallback?.isNotEmpty == true ? fallback : null;
  }
}
