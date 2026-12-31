import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/app_update_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/screens/settings_screen.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/telegram/telegram_api_credentials_store.dart';
import 'package:televault/update/app_update_checker.dart';

Widget _buildSettingsHarness({
  required SessionProvider session,
  required AppUpdateProvider updater,
  double textScale = 1.0,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => AppSettingsProvider()),
      ChangeNotifierProvider<SessionProvider>.value(value: session),
      ChangeNotifierProvider<AppUpdateProvider>.value(value: updater),
    ],
    child: MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: const SettingsScreen(showAppBar: true),
    ),
  );
}

void main() {
  late Directory tempDir;
  late SessionProvider session;
  late AppUpdateProvider updater;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('settings_collapse_test_');
    final store = TelegramApiCredentialsStore(
      storage: AppSecureStorage(supportDirectory: () async => tempDir),
    );
    session = SessionProvider(credentialsStore: store);
    updater = AppUpdateProvider(
      checker: AppUpdateChecker(
        httpClient: MockClient(
          (_) async => http.Response('{"tag_name":"v1.0.0"}', 200),
        ),
      ),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    await updater.loadVersion();
  });

  tearDown(() {
    updater.dispose();
    session.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets('all sections are collapsed by default', (tester) async {
    tester.view.physicalSize = const Size(500, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _buildSettingsHarness(session: session, updater: updater),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('settings_section_header_appearance')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings_section_header_tabs')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings_section_header_storage')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings_section_header_account')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings_section_header_updates')),
      findsOneWidget,
    );

    // Inner controls must be hidden when collapsed
    expect(find.text('English'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('settings_tabs_expand_tile')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('settings_max_concurrent_row')),
      findsNothing,
    );
    expect(find.text('Kiểm tra cập nhật'), findsNothing);
  });

  testWidgets('tapping section headers expands and collapses independently',
      (tester) async {
    tester.view.physicalSize = const Size(500, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _buildSettingsHarness(session: session, updater: updater),
    );
    await tester.pumpAndSettle();

    final appearanceHeader =
        find.byKey(const ValueKey<String>('settings_section_header_appearance'));
    final storageHeader =
        find.byKey(const ValueKey<String>('settings_section_header_storage'));

    // Expand Appearance
    await tester.tap(appearanceHeader);
    await tester.pumpAndSettle();
    expect(find.text('English'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('settings_max_concurrent_row')),
      findsNothing,
    );

    // Expand Storage as well (multi-expand)
    await tester.scrollUntilVisible(
      storageHeader,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(storageHeader);
    await tester.pumpAndSettle();
    await tester.tap(storageHeader);
    await tester.pumpAndSettle();
    expect(find.text('English'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('settings_max_concurrent_row')),
      findsOneWidget,
    );

    // Collapse Appearance while Storage stays expanded
    await tester.scrollUntilVisible(
      appearanceHeader,
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(appearanceHeader);
    await tester.pumpAndSettle();
    await tester.tap(appearanceHeader);
    await tester.pumpAndSettle();
    expect(find.text('English'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('settings_max_concurrent_row')),
      findsOneWidget,
    );
  });

  testWidgets(
      'narrow 320x640 viewport at 1.2x text scale has no overflow collapsed or expanded',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _buildSettingsHarness(
        session: session,
        updater: updater,
        textScale: 1.2,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(
      find.byKey(const ValueKey<String>('settings_section_header_appearance')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
