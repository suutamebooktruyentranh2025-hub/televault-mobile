import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:televault/app_bootstrap.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/providers/shared_vault_provider.dart';
import 'package:televault/screens/home_shell.dart';
import 'package:televault/screens/settings_screen.dart';
import 'package:televault/screens/shared_vault_screen.dart';
import 'package:televault/screens/tags_screen.dart';
import 'package:televault/screens/transfers_screen.dart';
import 'package:televault/services/account_manager.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/shared_vault_manager.dart';
import 'package:televault/services/telegram/auth_service.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/services/telegram/telegram_api_credentials_store.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/services/vault_service.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/theme/theme_preset_ids.dart';
import 'package:televault/widgets/drive_top_bar.dart';
import 'package:televault/widgets/floating_selection_bar.dart';
import 'package:televault/widgets/search_results_body.dart';
import 'package:televault/widgets/theme_card_picker.dart';
import 'package:televault/widgets/vault_browser_views.dart';

import 'helpers/scripted_td.dart';
import 'helpers/test_db.dart';

class _FakeTdClient extends ScriptedTd implements TdClient {
  @override
  bool legacySetTdlibParameters = true;

  @override
  Future<TdSubClient> createSubClient() =>
      Future.error(UnsupportedError('Not supported in fake'));

  @override
  Future<void> close() async {
    await updateCtrl.close();
  }
}

class _TestSessionProvider extends SessionProvider {
  _TestSessionProvider({required super.credentialsStore});

  @override
  bool get hasBoot => true;
}

Future<({
  Directory tempDir,
  String dbPath,
  IndexDb db,
  _FakeTdClient td,
  _TestSessionProvider session,
  AppSettingsProvider settings,
})> _createTestHarness() async {
  sqfliteFfiInit();
  final tempDir = Directory.systemTemp.createTempSync('overhaul_test_');
  final dbPath = nextTestDbPath();
  final db = await IndexDb.open(databaseFactoryFfiNoIsolate, dbPath);
  final td = _FakeTdClient();
  final auth = AuthService(
    td,
    apiId: 1,
    apiHash: 'h',
    databaseDirectory: tempDir.path,
    filesDirectory: '${tempDir.path}/files',
    databaseEncryptionKey: '',
  );
  final am = AccountManager(tempDir.path)..addOrUpdateAccount('default', name: 'Test');
  final store = TelegramApiCredentialsStore(
    storage: AppSecureStorage(supportDirectory: () async => tempDir),
  );
  final session = _TestSessionProvider(credentialsStore: store)
    ..phase = SessionPhase.ready;
  session.boot = Bootstrap(td, auth, db, am, databaseFactoryFfiNoIsolate);
  final ch = ChannelService(td, db);
  session.channel = ch;
  session.vault = VaultService(
    td: td,
    db: db,
    channel: ch,
    queue: session.queue,
    chatId: -100,
  );
  final settings = AppSettingsProvider()..attachDb(db);
  await settings.load();
  return (
    tempDir: tempDir,
    dbPath: dbPath,
    db: db,
    td: td,
    session: session,
    settings: settings,
  );
}

void main() {
  testWidgets('ThemeCardPicker renders all 13 presets and selects tapped preset',
      (tester) async {
    final settings = AppSettingsProvider();
    String? picked;

    await tester.pumpWidget(
      MaterialApp(
        theme: CrawlerTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ThemeCardPicker(
              selectedThemeId: 'drive',
              localizedStrings: settings.labels,
              onThemeSelected: (id) => picked = id,
            ),
          ),
        ),
      ),
    );

    for (final id in kAvailableThemePresetIds) {
      expect(find.byKey(ValueKey<String>('theme-card-$id')), findsOneWidget);
    }

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('theme-card-violet')),
    );
    await tester.tap(find.byKey(const ValueKey<String>('theme-card-violet')));
    expect(picked, 'violet');

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('theme-card-oled')),
    );
    await tester.tap(find.byKey(const ValueKey<String>('theme-card-oled')));
    expect(picked, 'oled');
  });

  testWidgets(
      'SettingsScreen switches language, picks theme preset, and changes maxConcurrent via sheet',
      (tester) async {
    tester.view.physicalSize = const Size(500, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final h = await tester.runAsync(_createTestHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: const MaterialApp(home: SettingsScreen(showAppBar: true)),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();

    // Expand Appearance section (collapsed by default)
    await tester.tap(
      find.byKey(const ValueKey<String>('settings_section_header_appearance')),
    );
    await tester.pumpAndSettle();

    // Switch language to English
    await tester.tap(find.text('English'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(h.settings.locale, AppLocale.en);
    expect(find.text('Color palette'), findsOneWidget);

    // Expand inline ThemeCardPicker and pick 'violet'
    await tester.tap(find.byKey(const ValueKey<String>('settings_palette_toggle')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('theme-card-violet')),
    );
    await tester.tap(find.byKey(const ValueKey<String>('theme-card-violet')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(h.settings.themePreset, 'violet');
    expect(await h.db.getThemePreset(), 'violet');

    // Expand Storage section (collapsed by default)
    final storageHeader =
        find.byKey(const ValueKey<String>('settings_section_header_storage'));
    await tester.scrollUntilVisible(
      storageHeader,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(storageHeader);
    await tester.pumpAndSettle();
    await tester.tap(storageHeader);
    await tester.pumpAndSettle();

    // Change max concurrent transfers via showAppOptionsSheet
    final rowFinder = find.byKey(const ValueKey<String>('settings_max_concurrent_row'));
    await tester.scrollUntilVisible(
      rowFinder,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(rowFinder);
    await tester.pumpAndSettle();
    await tester.tap(rowFinder);
    await tester.pumpAndSettle();

    await tester.tap(find.text('4'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pumpAndSettle();
    expect(h.session.queue.maxConcurrent, 4);
    expect(await h.db.getMaxConcurrentTransfers(), 4);
  });

  testWidgets(
      'HomeShell compact opens VaultMenuSheet and unwinds nested navigation via PopScope',
      (tester) async {
    final h = await tester.runAsync(_createTestHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });
    h.td.responses['getChats'] = [
      {'chat_ids': <int>[]},
    ];
    await h.db.upsert(VaultEntry(
      messageId: 1,
      path: '/Docs/readme.txt',
      size: 64,
      sha256: 'abc',
      mtime: DateTime.utc(2026, 3, 1),
    ));

    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: const MaterialApp(home: HomeShell()),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();

    // Open slide-from-left VaultMenuSheet
    await tester.tap(find.byKey(const ValueKey<String>('compact-menu-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('menu-action-transfers')), findsOneWidget);

    // Close menu sheet and enter Docs folder
    await tester.tapAt(const Offset(390, 400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Docs'));
    await tester.pump();
    expect(find.text('readme.txt'), findsOneWidget);

    // PopScope unwinds back from /Docs/ to root
    final NavigatorState nav = tester.state<NavigatorState>(find.byType(Navigator));
    await nav.maybePop();
    await tester.pump();
    expect(find.text('readme.txt'), findsNothing);
    expect(find.text('Docs'), findsOneWidget);
  });

  testWidgets('Vault rows fit 360px compact viewport without overflow and keep contracts',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final entry = VaultEntry(
      messageId: 7,
      path: '/LongFolderName/Very_Long_Comic_Book_Archive_Chapter_001_Special_Edition.cbz',
      size: 1024 * 1024 * 42,
      sha256: 'hash',
      mtime: DateTime.utc(2026, 4, 15),
    );

    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppSettingsProvider(),
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                VaultFolderListRow(
                  name: 'Extremely Long Folder Title For Narrow Mobile Screen Test Verification',
                  subtitle: 'Collection',
                  mtime: DateTime.utc(2026, 4, 15),
                  size: 1024 * 500,
                  onOpen: () {},
                ),
                VaultFileListRow(
                  entry: entry,
                  selected: true,
                  onTap: () {},
                  onDoubleTap: () {},
                  onSecondaryTapUp: (_) {},
                  onAction: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final outerContainer = tester.widget<Container>(find.byType(Container).first);
    final dec = outerContainer.decoration as BoxDecoration;
    expect(dec.border?.bottom, isNotNull);
  });

  testWidgets('TransfersScreen filters tasks and clears finished tasks with SnackBar',
      (tester) async {
    final h = await tester.runAsync(_createTestHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });

    final doneTask = TransferTask(
      id: 'done-1',
      kind: TransferKind.upload,
      label: 'finished_file.pdf',
      run: (_) async {},
    )..status = TransferStatus.done;

    final failedTask = TransferTask(
      id: 'fail-1',
      kind: TransferKind.upload,
      label: 'broken_file.pdf',
      run: (_) async {},
    )..status = TransferStatus.failed;

    h.session.queue.tasks.addAll([doneTask, failedTask]);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: const MaterialApp(home: TransfersScreen()),
      ),
    );
    await tester.pump();

    expect(find.text('finished_file.pdf'), findsOneWidget);
    expect(find.text('broken_file.pdf'), findsOneWidget);

    // Filter by Failed via bottom sheet
    await tester.tap(find.byKey(const ValueKey('transfers-filter-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('transfers-filter-opt-failed')));
    await tester.pumpAndSettle();
    expect(find.text('finished_file.pdf'), findsNothing);
    expect(find.text('broken_file.pdf'), findsOneWidget);

    // Reset filter to All and clear finished
    await tester.tap(find.byKey(const ValueKey('transfers-filter-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('transfers-filter-opt-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('transfers_clear_finished_btn')));
    await tester.pump();

    expect(find.text(h.settings.t('transfers_cleared_snack', {'count': '2'})), findsOneWidget);
    expect(h.session.queue.tasks, isEmpty);
  });

  testWidgets('SearchResultsBody shows FloatingSelectionBar cleanly on 360px phone',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final h = await tester.runAsync(_createTestHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });

    await h.db.upsert(VaultEntry(
      messageId: 42,
      path: '/Notes/TargetFile.txt',
      size: 256,
      sha256: 'hash42',
      mtime: DateTime.utc(2026, 6, 1),
    ));
    final ui = DriveUiProvider()..selectOnly(42);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
          ChangeNotifierProvider.value(value: ui),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SearchResultsBody(
              query: 'TargetFile',
              onOpenFile: (_) {},
              onPreviewFile: (_) {},
              onSaveFile: (_) async {},
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('TargetFile.txt'), findsOneWidget);
    expect(find.byType(FloatingSelectionBar), findsOneWidget);
  });

  testWidgets('DriveTopBar handles external clearSearch post-frame without build exception',
      (tester) async {
    final settings = AppSettingsProvider();
    final ui = DriveUiProvider()..setSearchQuery('naruto');

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: ui),
        ],
        child: const MaterialApp(
          home: Scaffold(body: DriveTopBar()),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('naruto'), findsOneWidget);

    ui.clearSearch();
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('naruto'), findsNothing);
  });

  testWidgets('SettingsScreen fits 320px narrow phone with 1.2x text scale without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final h = await tester.runAsync(_createTestHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.2),
            ),
            child: child!,
          ),
          home: const SettingsScreen(showAppBar: true),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('VaultMenuSheet auto-closes when session leaves ready phase', (tester) async {
    final h = await tester.runAsync(_createTestHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });
    h.td.responses['getChats'] = [
      {'chat_ids': <int>[]},
    ];

    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: const MaterialApp(home: HomeShell()),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey<String>('compact-menu-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('menu-action-transfers')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Simulate account switch / sign-out leaving ready phase
    h.session.phase = SessionPhase.booting;
    h.session.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('menu-action-transfers')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('SharedVaultScreen empty state shows single Scan CTA and TagsScreen loads cleanly',
      (tester) async {
    final h = await tester.runAsync(_createTestHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });
    h.td.responses['getChats'] = [
      {'chat_ids': <int>[]},
    ];
    final manager = SharedVaultManager(
      td: h.td,
      ownChatId: -100,
      userDataPath: h.tempDir.path,
      dbFactory: databaseFactoryFfiNoIsolate,
    );
    final sv = SharedVaultProvider(manager);
    final ui = DriveUiProvider();
    addTearDown(() async {
      sv.dispose();
      await tester.runAsync(manager.dispose);
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
          ChangeNotifierProvider.value(value: sv),
          ChangeNotifierProvider.value(value: ui),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SharedVaultScreen(
              onDownload: (_, __) async {},
              onPreview: (_, __) {},
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();

    expect(find.text(h.settings.t('shared_vault_scan')), findsOneWidget);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: const MaterialApp(home: Scaffold(body: TagsScreen())),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
    expect(find.text(h.settings.t('tags_empty')), findsOneWidget);
  });
}
