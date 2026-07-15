import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'app_semver.dart';
import 'github_release_config.dart';
import 'version_check_result.dart';

final RegExp _kControlCharRe = RegExp(
  r'[\x00-\x1f\x7f-\x9f]|%(?:0[0-9a-fA-F]|1[0-9a-fA-F]|7[fF]|[89][0-9a-fA-F])|%25(?:0[0-9a-fA-F]|1[0-9a-fA-F]|7[fF]|[89][0-9a-fA-F])',
);

/// Allows only external HTTPS/HTTP URLs with a non-empty host and no control chars.
bool isSafeExternalUpdateUri(Uri uri) {
  if (_kControlCharRe.hasMatch(uri.toString())) return false;
  final String scheme = uri.scheme.toLowerCase();
  return (scheme == 'https' || scheme == 'http') && uri.host.trim().isNotEmpty;
}

/// Matched platform release binary hosted on GitHub Releases.
@immutable
final class GitHubReleaseAsset {
  const GitHubReleaseAsset({
    required this.name,
    required this.uri,
    this.sizeBytes,
  });

  final String name;
  final Uri uri;
  final int? sizeBytes;
}

/// Fetches the latest GitHub Release for TeleVault Mobile and resolves the
/// matching platform installer asset or release page fallback.
final class AppUpdateChecker {
  const AppUpdateChecker({
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
  })  : _httpClient = httpClient,
        _timeout = timeout;

  static const int maxReleaseJsonBytes = 2 * 1024 * 1024;
  static const int _maxRedirects = 5;
  static final RegExp _isoDatePrefixRe = RegExp(r'^(\d{4}-\d{2}-\d{2})');

  final http.Client? _httpClient;
  final Duration _timeout;

  Future<({int statusCode, Map<String, String> headers, Uint8List bytes})>
      _getWithValidatedRedirects(
    http.Client client,
    Uri initialUrl, {
    required String expectedRepo,
  }) async {
    var current = initialUrl;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      final request = http.Request('GET', current)
        ..followRedirects = false
        ..headers.addAll(const <String, String>{
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'TeleVault-Mobile-Updater/1.0',
        });

      final streamed = await client.send(request);
      final status = streamed.statusCode;
      if (status >= 300 && status < 400) {
        final location = streamed.headers['location']?.trim();
        await streamed.stream.drain<void>();
        if (location == null || location.isEmpty || hop == _maxRedirects) {
          throw AppUpdateException(
            'invalid_redirect',
            releasePageUri: teleVaultGitHubReleasesPageUri,
          );
        }
        final next = current.resolve(location);
        if (!isTrustedGitHubReleaseUri(
          next,
          allowCdn: false,
          expectedRepo: expectedRepo,
        )) {
          throw AppUpdateException(
            'invalid_release_url',
            releasePageUri: teleVaultGitHubReleasesPageUri,
          );
        }
        current = next;
        continue;
      }

      if (status != 200) {
        await streamed.stream.drain<void>();
        return (
          statusCode: status,
          headers: streamed.headers,
          bytes: Uint8List(0),
        );
      }

      final headerLength =
          int.tryParse(streamed.headers['content-length'] ?? '');
      if ((streamed.contentLength != null &&
              streamed.contentLength! > maxReleaseJsonBytes) ||
          (headerLength != null && headerLength > maxReleaseJsonBytes)) {
        final sub = streamed.stream.listen((_) {});
        await sub.cancel();
        throw AppUpdateException(
          'release_payload_too_large',
          releasePageUri: teleVaultGitHubReleasesPageUri,
        );
      }

      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in streamed.stream) {
        total += chunk.length;
        if (total > maxReleaseJsonBytes) {
          throw AppUpdateException(
            'release_payload_too_large',
            releasePageUri: teleVaultGitHubReleasesPageUri,
          );
        }
        builder.add(chunk);
      }

      return (
        statusCode: status,
        headers: streamed.headers,
        bytes: builder.takeBytes(),
      );
    }

    throw AppUpdateException(
      'invalid_redirect',
      releasePageUri: teleVaultGitHubReleasesPageUri,
    );
  }

  Future<VersionCheckResult> check({
    required String currentVersion,
    Uri? apiUri,
    TargetPlatform? targetPlatformOverride,
  }) async {
    final Uri url = apiUri ?? teleVaultGitHubLatestReleaseApiUri;
    final expectedRepo = kTeleVaultReleasesRepo.trim();
    if (!isTrustedGitHubReleaseUri(
      url,
      allowCdn: false,
      expectedRepo: apiUri == null ? expectedRepo : null,
    )) {
      throw AppUpdateException(
        'invalid_release_url',
        releasePageUri: teleVaultGitHubReleasesPageUri,
      );
    }

    final repoScope = apiUri == null ? expectedRepo : null;
    final bool ownsClient = _httpClient == null;
    final http.Client client = _httpClient ?? http.Client();
    final ({int statusCode, Map<String, String> headers, Uint8List bytes}) res;
    try {
      res = await _getWithValidatedRedirects(
        client,
        url,
        expectedRepo: repoScope ?? '',
      ).timeout(_timeout);
    } finally {
      if (ownsClient) {
        client.close();
      }
    }

    if (res.statusCode == 403 || res.statusCode == 429) {
      throw AppUpdateException(
        'rate_limited',
        releasePageUri: teleVaultGitHubReleasesPageUri,
      );
    }
    if (res.statusCode == 404) {
      throw AppUpdateException(
        'no_releases',
        releasePageUri: teleVaultGitHubReleasesPageUri,
      );
    }
    if (res.statusCode != 200) {
      throw AppUpdateException(
        'HTTP ${res.statusCode}',
        releasePageUri: teleVaultGitHubReleasesPageUri,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(res.bytes, allowMalformed: true));
    } catch (_) {
      throw AppUpdateException(
        'invalid_release_json',
        releasePageUri: teleVaultGitHubReleasesPageUri,
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw AppUpdateException(
        'invalid_release_json',
        releasePageUri: teleVaultGitHubReleasesPageUri,
      );
    }

    final String rawTag = (decoded['tag_name'] is String)
        ? (decoded['tag_name']! as String).trim()
        : '';
    final String remoteVersion =
        rawTag.replaceFirst(RegExp(r'^[vV]+'), '').trim();
    if (remoteVersion.isEmpty) {
      throw AppUpdateException(
        'missing_tag_name',
        releasePageUri: teleVaultGitHubReleasesPageUri,
      );
    }
    if (!isValidSemver(remoteVersion)) {
      throw AppUpdateException(
        'invalid_tag_name',
        releasePageUri: teleVaultGitHubReleasesPageUri,
      );
    }

    final String rawBody = (decoded['body'] is String)
        ? (decoded['body']! as String).trim()
        : '';
    final String publishedAtRaw = (decoded['published_at'] is String)
        ? (decoded['published_at']! as String).trim()
        : '';
    final Match? dateMatch = _isoDatePrefixRe.firstMatch(publishedAtRaw);
    final String releaseDate = dateMatch?.group(1) ?? publishedAtRaw;

    Uri? releasePage;
    if (decoded['html_url'] is String) {
      final Uri? parsedHtml =
          Uri.tryParse((decoded['html_url']! as String).trim());
      if (parsedHtml != null &&
          isTrustedGitHubReleaseUri(
            parsedHtml,
            allowCdn: false,
            expectedRepo: repoScope,
          )) {
        releasePage = parsedHtml;
      }
    }
    releasePage ??= teleVaultGitHubReleasesPageUri;

    final TargetPlatform platform =
        targetPlatformOverride ?? defaultTargetPlatform;
    final Object? rawAssetsObj = decoded['assets'];
    final GitHubReleaseAsset? asset = rawAssetsObj is List<Object?>
        ? resolvePlatformAsset(
            rawAssetsObj,
            platform,
            expectedRepo: repoScope,
          )
        : null;

    final String trimmedLocal = currentVersion.trim();
    final String local = trimmedLocal.isEmpty ? '0' : trimmedLocal;
    final bool hasUpdate = isNewerSemver(remoteVersion, local);
    final Uri launchUri = asset?.uri ?? releasePage;

    final Map<String, String> row = <String, String>{
      'version': remoteVersion,
      if (releaseDate.isNotEmpty) 'release_date': releaseDate,
      if (rawBody.isNotEmpty) 'changelog': rawBody,
      if (rawBody.isNotEmpty) 'release_notes': rawBody,
      'release_url': releasePage.toString(),
      if (asset != null) 'asset_name': asset.name,
    };

    return VersionCheckResult(
      currentVersion: local,
      remoteVersion: remoteVersion,
      hasUpdate: hasUpdate,
      row: row,
      launchUri: launchUri,
      source: 'github',
      releaseUrl: releasePage,
      assetName: asset?.name,
      assetSizeBytes: asset?.sizeBytes,
    );
  }

  /// Selects the best downloadable asset for [platform] from GitHub release
  /// `assets`, filtering out unsafe filenames, debug builds, and untrusted URLs.
  static GitHubReleaseAsset? resolvePlatformAsset(
    List<Object?> rawAssets,
    TargetPlatform platform, {
    String? expectedRepo,
  }) {
    final List<GitHubReleaseAsset> valid = <GitHubReleaseAsset>[];
    for (final Object? entry in rawAssets) {
      if (entry is! Map<String, Object?>) continue;
      final Object? rawName = entry['name'];
      final Object? rawUrl = entry['browser_download_url'];
      if (rawName is! String || rawUrl is! String) continue;
      final String name = rawName.trim();
      if (name.isEmpty ||
          _kControlCharRe.hasMatch(name) ||
          name.contains('/') ||
          name.contains('\\') ||
          name.contains('..')) {
        continue;
      }
      final Uri? uri = Uri.tryParse(rawUrl.trim());
      if (uri == null ||
          !isTrustedGitHubReleaseUri(
            uri,
            allowCdn: true,
            expectedRepo: expectedRepo,
          )) {
        continue;
      }
      final Object? rawSize = entry['size'];
      final int? sizeBytes = rawSize is int
          ? rawSize
          : (rawSize is num ? rawSize.toInt() : null);
      valid.add(
        GitHubReleaseAsset(name: name, uri: uri, sizeBytes: sizeBytes),
      );
    }
    if (valid.isEmpty) return null;

    GitHubReleaseAsset? firstMatching(bool Function(String lowerName) test) {
      for (final GitHubReleaseAsset a in valid) {
        if (test(a.name.toLowerCase())) return a;
      }
      return null;
    }

    switch (platform) {
      case TargetPlatform.android:
        final List<GitHubReleaseAsset> releaseApks = valid
            .where((GitHubReleaseAsset a) {
              final lower = a.name.toLowerCase();
              return lower.endsWith('.apk') && !lower.contains('debug');
            })
            .toList(growable: false);
        if (releaseApks.isEmpty) return null;
        for (final GitHubReleaseAsset a in releaseApks) {
          final String lower = a.name.toLowerCase();
          if (!lower.contains('arm64') &&
              !lower.contains('armeabi') &&
              !lower.contains('x86')) {
            return a;
          }
        }
        for (final GitHubReleaseAsset a in releaseApks) {
          if (a.name.toLowerCase().contains('arm64')) return a;
        }
        return releaseApks.first;
      case TargetPlatform.iOS:
        return firstMatching((n) => n.endsWith('.ipa'));
      case TargetPlatform.macOS:
        return firstMatching((n) => n.endsWith('.dmg')) ??
            firstMatching((n) => n.endsWith('.zip'));
      case TargetPlatform.windows:
        return firstMatching((n) => n.endsWith('.exe')) ??
            firstMatching((n) => n.endsWith('.msix')) ??
            firstMatching((n) => n.endsWith('.zip'));
      case TargetPlatform.linux:
        return firstMatching((n) => n.endsWith('.appimage')) ??
            firstMatching((n) => n.endsWith('.deb')) ??
            firstMatching((n) => n.endsWith('.tar.gz'));
      case TargetPlatform.fuchsia:
        return null;
    }
  }
}

final class AppUpdateException implements Exception {
  AppUpdateException(this.code, {this.releasePageUri});

  final String code;
  final Uri? releasePageUri;

  @override
  String toString() => 'AppUpdateException($code)';
}
