import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:televault/locale/app_strings.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/app_update_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/screens/settings_screen.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/telegram/telegram_api_credentials_store.dart';
import 'package:televault/update/app_update_checker.dart';
import 'package:televault/update/version_check_result.dart';
import 'package:televault/widgets/app_update_banner.dart';
import 'package:televault/widgets/app_update_modal.dart';

VersionCheckResult _sampleResult({
  String current = '1.0.0',
  String remote = '1.2.0',
  bool hasUpdate = true,
  Uri? launchUri,
  int? assetSizeBytes = 52428800,
}) {
  return VersionCheckResult(
    currentVersion: current,
    remoteVersion: remote,
    hasUpdate: hasUpdate,
    row: const {
      'release_date': '2026-12-19',
      'changelog':
          '- [Mới] Tự động cập nhật\n- [Sửa lỗi] Lỗi khóa mã hóa\n- [Cải tiến] Breadcrumb mượt hơn',
    },
    launchUri: launchUri ??
        Uri.parse('https://github.com/suutamebooktruyentranh2025-hub/televault-mobile/releases/tag/v1.2.0'),
    releaseUrl:
        Uri.parse('https://github.com/suutamebooktruyentranh2025-hub/televault-mobile/releases/tag/v1.2.0'),
    assetName: 'TeleVault-Mobile-1.2.0-android.apk',
    assetSizeBytes: assetSizeBytes,
  );
}

http.Response _utf8Json(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  testWidgets('AppUpdateModalContent renders metadata, categorized badges, skip confirmation, and launches safe URI', (tester) async {
    final labels = viStrings();
    String? skippedVersion;
    Uri? launchedUri;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppUpdateModal(
                context: context,
                result: _sampleResult(),
                labels: labels,
                onSkipVersion: (v) async => skippedVersion = v,
                onLaunchUrl: (u) async => launchedUri = u,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('v1.0.0'), findsOneWidget);
    expect(find.text('v1.2.0'), findsOneWidget);
    expect(find.text('2026-12-19'), findsOneWidget);
    expect(find.text('50.0 MB'), findsOneWidget);
    expect(find.text('Mới'), findsOneWidget);
    expect(find.text('Sửa lỗi'), findsOneWidget);
    expect(find.text('Cải tiến'), findsOneWidget);

    // Two-step skip confirmation
    await tester.tap(find.text(labels['update_skip_version']!));
    await tester.pumpAndSettle();
    expect(find.text(labels['update_skip_confirm_btn']!), findsOneWidget);
    await tester.tap(find.text(labels['update_skip_confirm_btn']!));
    await tester.pumpAndSettle();
    expect(skippedVersion, '1.2.0');

    // Reopen and tap Update Now
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels['update_now']!));
    await tester.pumpAndSettle();
    expect(launchedUri, isNotNull);
    expect(launchedUri!.host, 'github.com');
  });

  testWidgets('AppUpdateModalContent rejects unsafe launchUri with SnackBar and fits 320px phone', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final labels = viStrings();
    var called = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppUpdateModal(
                context: context,
                result: _sampleResult(launchUri: Uri.parse('javascript:alert(1)')),
                labels: labels,
                onSkipVersion: (_) async {},
                onLaunchUrl: (_) async => called = true,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text(labels['update_now']!));
    await tester.pumpAndSettle();
    expect(called, isFalse);
    expect(find.text(labels['update_no_link']!), findsOneWidget);
    // Modal stays open on failed launch so user can retry or copy context.
    expect(find.text(labels['update_now']!), findsOneWidget);
  });

  testWidgets('AppUpdateModalContent guards double-tap on Update now and localizes English emoji tags', (tester) async {
    final labels = enStrings();
    final launchGate = Completer<void>();
    var launchCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppUpdateModal(
                context: context,
                result: const VersionCheckResult(
                  currentVersion: '1.0.0',
                  remoteVersion: '1.2.0',
                  hasUpdate: true,
                  row: {
                    'release_date': '2026-12-19',
                    'changelog': '✨ Auto update\n🐛 Fixed crash\n⚡ Faster sync',
                  },
                ),
                labels: labels,
                isVietnamese: false,
                onLaunchUrl: (_) async {
                  launchCalls++;
                  await launchGate.future;
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('New'), findsOneWidget);
    expect(find.text('Fix'), findsOneWidget);
    expect(find.text('Improve'), findsOneWidget);

    // Replace with a safe URI modal to verify _busy double-tap protection.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppUpdateModal(
                context: context,
                result: _sampleResult(),
                labels: labels,
                isVietnamese: false,
                onLaunchUrl: (_) async {
                  launchCalls++;
                  await launchGate.future;
                },
              ),
              child: const Text('OpenSafe'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OpenSafe'));
    await tester.pumpAndSettle();

    final updateBtn = find.text(labels['update_now']!);
    await tester.tap(updateBtn);
    await tester.pump();
    await tester.tap(updateBtn, warnIfMissed: false);
    await tester.pump();
    expect(launchCalls, 1);

    launchGate.complete();
    await tester.pumpAndSettle();
    expect(find.text(labels['update_now']!), findsNothing);
  });

  testWidgets('AppUpdateBannerStrip opens modal on tap and dismisses on close', (tester) async {
    final updater = AppUpdateProvider(
      checker: AppUpdateChecker(
        httpClient: MockClient((_) async => _utf8Json(
              '{"tag_name":"v1.2.0","body":"- [Mới] Banner test"}',
            )),
      ),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    await updater.checkSilently();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppSettingsProvider()),
          ChangeNotifierProvider.value(value: updater),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer<AppUpdateProvider>(
              builder: (_, u, __) => u.shouldShowBanner
                  ? AppUpdateBannerStrip(updater: u)
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('v1.2.0'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(AppUpdateBannerStrip), findsNothing);
    updater.dispose();
  });

  testWidgets('SettingsScreen supports auto-check toggle, up-to-date SnackBar, and rate-limit error', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('settings_update_test_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    final store = TelegramApiCredentialsStore(
      storage: AppSecureStorage(supportDirectory: () async => tempDir),
    );
    final session = SessionProvider(credentialsStore: store);
    addTearDown(session.dispose);

    var status = 200;
    final updater = AppUpdateProvider(
      checker: AppUpdateChecker(
        httpClient: MockClient((_) async {
          if (status != 200) return http.Response('', status);
          return _utf8Json('{"tag_name":"v1.0.0"}');
        }),
      ),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    addTearDown(updater.dispose);
    await updater.loadVersion();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppSettingsProvider()),
          ChangeNotifierProvider<SessionProvider>.value(value: session),
          ChangeNotifierProvider<AppUpdateProvider>.value(value: updater),
        ],
        child: const MaterialApp(home: SettingsScreen(showAppBar: true)),
      ),
    );
    await tester.pumpAndSettle();

    final updatesHeader =
        find.byKey(const ValueKey<String>('settings_section_header_updates'));
    await tester.scrollUntilVisible(updatesHeader, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(updatesHeader);
    await tester.pumpAndSettle();
    await tester.tap(updatesHeader);
    await tester.pumpAndSettle();

    final autoSwitch = find.text('Tự động kiểm tra cập nhật');
    await tester.scrollUntilVisible(autoSwitch, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(autoSwitch);
    await tester.pumpAndSettle();
    await tester.tap(autoSwitch);
    await tester.pumpAndSettle();
    expect(updater.autoCheckUpdates, isFalse);

    final checkTile = find.text('Kiểm tra cập nhật');
    await tester.scrollUntilVisible(checkTile, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(checkTile);
    await tester.pumpAndSettle();
    await tester.tap(checkTile);
    await tester.pumpAndSettle();
    expect(find.textContaining('Bạn đang dùng phiên bản mới nhất'), findsOneWidget);

    ScaffoldMessenger.of(tester.element(checkTile)).removeCurrentSnackBar();
    await tester.pumpAndSettle();
    status = 429;
    await tester.tap(checkTile);
    await tester.pumpAndSettle();
    expect(find.textContaining('GitHub tạm giới hạn'), findsOneWidget);
  });

  testWidgets('SettingsScreen opens update modal when update exists and resets modalOpen on close', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('settings_modal_test_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    final store = TelegramApiCredentialsStore(
      storage: AppSecureStorage(supportDirectory: () async => tempDir),
    );
    final session = SessionProvider(credentialsStore: store);
    addTearDown(session.dispose);

    final updater = AppUpdateProvider(
      checker: AppUpdateChecker(
        httpClient: MockClient((_) async => _utf8Json(
              '{"tag_name":"v1.5.0","body":"- [Mới] Modal from settings"}',
            )),
      ),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    addTearDown(updater.dispose);
    await updater.loadVersion();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppSettingsProvider()),
          ChangeNotifierProvider<SessionProvider>.value(value: session),
          ChangeNotifierProvider<AppUpdateProvider>.value(value: updater),
        ],
        child: const MaterialApp(home: SettingsScreen(showAppBar: true)),
      ),
    );
    await tester.pumpAndSettle();

    final updatesHeader =
        find.byKey(const ValueKey<String>('settings_section_header_updates'));
    await tester.scrollUntilVisible(updatesHeader, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(updatesHeader);
    await tester.pumpAndSettle();
    await tester.tap(updatesHeader);
    await tester.pumpAndSettle();

    final checkTile = find.text('Kiểm tra cập nhật');
    await tester.scrollUntilVisible(checkTile, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(checkTile);
    await tester.pumpAndSettle();
    await tester.tap(checkTile);
    await tester.pumpAndSettle();

    expect(find.text('v1.5.0'), findsOneWidget);
    expect(updater.modalOpen, isTrue);

    await tester.tap(find.text('Để sau'));
    await tester.pumpAndSettle();
    expect(updater.modalOpen, isFalse);
  });
}
