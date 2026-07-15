import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:televault/update/app_update_checker.dart';
import 'package:televault/update/github_release_config.dart';

void main() {
  test('isTrustedGitHubReleaseUri enforces HTTPS, host allowlist, no port/userInfo/control chars', () {
    expect(
      isTrustedGitHubReleaseUri(Uri.parse('https://api.github.com/repos/a/b/releases/latest')),
      isTrue,
    );
    expect(
      isTrustedGitHubReleaseUri(Uri.parse('https://github.com/a/b/releases/latest')),
      isTrue,
    );
    expect(
      isTrustedGitHubReleaseUri(
        Uri.parse('https://objects.githubusercontent.com/file.apk'),
        allowCdn: true,
      ),
      isTrue,
    );
    expect(
      isTrustedGitHubReleaseUri(
        Uri.parse('https://objects.githubusercontent.com/file.apk'),
        allowCdn: false,
      ),
      isFalse,
    );
    expect(
      isTrustedGitHubReleaseUri(Uri.parse('http://api.github.com/repos/a/b')),
      isFalse,
    );
    expect(
      isTrustedGitHubReleaseUri(Uri.parse('https://evil.example.com/repos/a/b')),
      isFalse,
    );
    expect(
      isTrustedGitHubReleaseUri(Uri.parse('https://user:pass@api.github.com/a')),
      isFalse,
    );
    expect(
      isTrustedGitHubReleaseUri(Uri.parse('https://api.github.com:444/repos/a/b')),
      isFalse,
    );
    expect(
      isTrustedGitHubReleaseUri(Uri.parse('https://api.github.com/a\nb')),
      isFalse,
    );
  });

  test('check rejects untrusted apiUri before making network request', () async {
    var called = false;
    final checker = AppUpdateChecker(
      httpClient: MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      }),
    );

    await expectLater(
      checker.check(
        currentVersion: '1.0.0',
        apiUri: Uri.parse('https://example.com/latest.json'),
      ),
      throwsA(isA<AppUpdateException>().having((e) => e.code, 'code', 'invalid_release_url')),
    );
    expect(called, isFalse);
  });

  test('check parses release metadata and resolves universal APK for Android', () async {
    final payload = jsonEncode({
      'tag_name': 'v1.2.0',
      'published_at': '2026-12-19T02:00:00Z',
      'body': '- [Mới] Tự động cập nhật\n- [Fix] Lỗi nhỏ',
      'html_url': 'https://github.com/suutamebooktruyentranh2025-hub/televault-mobile/releases/tag/v1.2.0',
      'assets': [
        {
          'name': 'TeleVault-Mobile-1.2.0-arm64.apk',
          'size': 2000,
          'browser_download_url':
              'https://github.com/suutamebooktruyentranh2025-hub/televault-mobile/releases/download/v1.2.0/TeleVault-Mobile-1.2.0-arm64.apk',
        },
        {
          'name': 'TeleVault-Mobile-1.2.0-android.apk',
          'size': 52428800,
          'browser_download_url':
              'https://objects.githubusercontent.com/TeleVault-Mobile-1.2.0-android.apk',
        },
        {
          'name': 'TeleVault-Mobile-1.2.0-ios-unsigned.ipa',
          'size': 41000000,
          'browser_download_url':
              'https://github.com/suutamebooktruyentranh2025-hub/televault-mobile/releases/download/v1.2.0/TeleVault-Mobile-1.2.0-ios-unsigned.ipa',
        },
      ],
    });

    final checker = AppUpdateChecker(
      httpClient: MockClient((req) async {
        expect(req.headers['Accept'], 'application/vnd.github+json');
        expect(req.headers['User-Agent'], contains('TeleVault-Mobile-Updater'));
        return http.Response.bytes(utf8.encode(payload), 200);
      }),
    );

    final result = await checker.check(
      currentVersion: '1.0.0',
      targetPlatformOverride: TargetPlatform.android,
    );

    expect(result.hasUpdate, isTrue);
    expect(result.currentVersion, '1.0.0');
    expect(result.remoteVersion, '1.2.0');
    expect(result.releaseDate, '2026-12-19');
    expect(result.assetName, 'TeleVault-Mobile-1.2.0-android.apk');
    expect(result.assetSizeBytes, 52428800);
    expect(result.noteForLocale(true), contains('Tự động cập nhật'));
    expect(
      result.launchUri.toString(),
      'https://objects.githubusercontent.com/TeleVault-Mobile-1.2.0-android.apk',
    );
  });

  test('resolvePlatformAsset matches iOS, macOS, Windows, and Linux artifacts and filters untrusted URLs', () {
    final assets = <Object?>[
      {
        'name': 'evil.apk',
        'browser_download_url': 'https://evil.example.com/evil.apk',
      },
      {
        'name': 'app-debug.apk',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-debug.apk',
      },
      {
        'name': 'app-arm64.apk',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-arm64.apk',
      },
      {
        'name': 'app-ios-unsigned.ipa',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-ios-unsigned.ipa',
      },
      {
        'name': 'app-mac.zip',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-mac.zip',
      },
      {
        'name': 'app-mac.dmg',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-mac.dmg',
      },
      {
        'name': 'app-win.zip',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-win.zip',
      },
      {
        'name': 'app-win-setup.exe',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-win-setup.exe',
      },
      {
        'name': 'app-linux.deb',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-linux.deb',
      },
      {
        'name': 'app-linux.AppImage',
        'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-linux.AppImage',
      },
    ];

    expect(
      AppUpdateChecker.resolvePlatformAsset(assets, TargetPlatform.android)?.name,
      'app-arm64.apk',
    );
    expect(
      AppUpdateChecker.resolvePlatformAsset(assets, TargetPlatform.iOS)?.name,
      'app-ios-unsigned.ipa',
    );
    expect(
      AppUpdateChecker.resolvePlatformAsset(assets, TargetPlatform.macOS)?.name,
      'app-mac.dmg',
    );
    expect(
      AppUpdateChecker.resolvePlatformAsset(assets, TargetPlatform.windows)?.name,
      'app-win-setup.exe',
    );
    expect(
      AppUpdateChecker.resolvePlatformAsset(assets, TargetPlatform.linux)?.name,
      'app-linux.AppImage',
    );
  });

  test('check maps HTTP error statuses, oversized payload, invalid JSON, and missing tag', () async {
    Future<void> expectCode(http.Response res, String code) async {
      final checker = AppUpdateChecker(httpClient: MockClient((_) async => res));
      await expectLater(
        checker.check(currentVersion: '1.0.0'),
        throwsA(isA<AppUpdateException>().having((e) => e.code, 'code', code)),
      );
    }

    await expectCode(http.Response('', 403), 'rate_limited');
    await expectCode(http.Response('', 429), 'rate_limited');
    await expectCode(http.Response('', 404), 'no_releases');
    await expectCode(http.Response('', 502), 'HTTP 502');
    await expectCode(
      http.Response(
        '{}',
        200,
        headers: {'content-length': '${AppUpdateChecker.maxReleaseJsonBytes + 1}'},
      ),
      'release_payload_too_large',
    );
    await expectCode(http.Response('not-json', 200), 'invalid_release_json');
    await expectCode(http.Response('[]', 200), 'invalid_release_json');
    await expectCode(http.Response('{"tag_name":"   "}', 200), 'missing_tag_name');
  });

  test('isSafeExternalUpdateUri permits only http/https without control characters', () {
    expect(isSafeExternalUpdateUri(Uri.parse('https://github.com/a/b')), isTrue);
    expect(isSafeExternalUpdateUri(Uri.parse('http://example.com/a')), isTrue);
    expect(isSafeExternalUpdateUri(Uri.parse('javascript:alert(1)')), isFalse);
    expect(isSafeExternalUpdateUri(Uri.parse('file:///tmp/app.apk')), isFalse);
    expect(isSafeExternalUpdateUri(Uri.parse('https://github.com/a\r\nb')), isFalse);
  });

  test('rejects double-encoded control chars, untrusted redirects, non-SemVer tags, and oversized streams', () async {
    expect(
      isTrustedGitHubReleaseUri(Uri.parse('https://api.github.com/a%250Ab')),
      isFalse,
    );

    final streamingChecker = AppUpdateChecker(
      httpClient: MockClient.streaming((_, __) async {
        final chunk = List<int>.filled(AppUpdateChecker.maxReleaseJsonBytes ~/ 2 + 10, 0x20);
        return http.StreamedResponse(
          Stream<List<int>>.fromIterable([chunk, chunk]),
          200,
        );
      }),
    );
    await expectLater(
      streamingChecker.check(currentVersion: '1.0.0'),
      throwsA(
        isA<AppUpdateException>().having((e) => e.code, 'code', 'release_payload_too_large'),
      ),
    );

    final redirectChecker = AppUpdateChecker(
      httpClient: MockClient((_) async => http.Response(
            '',
            302,
            headers: const {'location': 'https://evil.example.com/latest.json'},
          )),
    );
    await expectLater(
      redirectChecker.check(currentVersion: '1.0.0'),
      throwsA(
        isA<AppUpdateException>().having((e) => e.code, 'code', 'invalid_release_url'),
      ),
    );

    final emptyRedirectChecker = AppUpdateChecker(
      httpClient: MockClient((_) async => http.Response('', 302)),
    );
    await expectLater(
      emptyRedirectChecker.check(currentVersion: '1.0.0'),
      throwsA(
        isA<AppUpdateException>().having((e) => e.code, 'code', 'invalid_redirect'),
      ),
    );

    final badTagChecker = AppUpdateChecker(
      httpClient: MockClient((_) async => http.Response('{"tag_name":"release-notes"}', 200)),
    );
    await expectLater(
      badTagChecker.check(currentVersion: '1.0.0'),
      throwsA(
        isA<AppUpdateException>().having((e) => e.code, 'code', 'invalid_tag_name'),
      ),
    );
  });

  test('falls back to default releases page for untrusted html_url, trims currentVersion, and filters unsafe/debug APKs', () async {
    final payload = jsonEncode({
      'tag_name': 'v1.2.0',
      'html_url': 'https://evil.example.com/phishing',
      'assets': [
        {
          'name': '../evil.apk',
          'browser_download_url':
              'https://github.com/suutamebooktruyentranh2025-hub/televault-mobile/releases/download/v1.2.0/evil.apk',
        },
        {
          'name': 'TeleVault-debug.apk',
          'browser_download_url':
              'https://github.com/suutamebooktruyentranh2025-hub/televault-mobile/releases/download/v1.2.0/TeleVault-debug.apk',
        },
      ],
    });
    final checker = AppUpdateChecker(
      httpClient: MockClient((_) async => http.Response.bytes(utf8.encode(payload), 200)),
    );
    final res = await checker.check(
      currentVersion: '  1.2.0  ',
      targetPlatformOverride: TargetPlatform.android,
    );
    expect(res.currentVersion, '1.2.0');
    expect(res.hasUpdate, isFalse);
    expect(res.assetName, isNull);
    expect(res.releaseUrl, teleVaultGitHubReleasesPageUri);
    expect(res.launchUri, teleVaultGitHubReleasesPageUri);

    expect(
      AppUpdateChecker.resolvePlatformAsset(
        [
          {
            'name': 'app-debug.apk',
            'browser_download_url': 'https://github.com/a/b/releases/download/v1/app-debug.apk',
          },
          {
            'name': '../traversal.apk',
            'browser_download_url': 'https://github.com/a/b/releases/download/v1/traversal.apk',
          },
        ],
        TargetPlatform.android,
      ),
      isNull,
    );
  });
}
