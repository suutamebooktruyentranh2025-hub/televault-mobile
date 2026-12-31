import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:televault/app_bootstrap.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/providers/shared_vault_provider.dart';
import 'package:televault/screens/home_shell.dart';
import 'package:televault/screens/settings_screen.dart';
import 'package:televault/screens/shared_vault_screen.dart';
import 'package:televault/screens/tags_screen.dart';
import 'package:televault/services/account_manager.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/shared_vault_manager.dart';
import 'package:televault/services/telegram/auth_service.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/services/telegram/telegram_api_credentials_store.dart';
import 'package:televault/services/vault_service.dart';
import 'package:televault/locale/app_strings.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/widgets/app_ui_components.dart';
import 'package:televault/widgets/drive_breadcrumb.dart';

import '../helpers/scripted_td.dart';
import '../helpers/test_db.dart';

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
})> _createHarness() async {
  sqfliteFfiInit();
  final tempDir = Directory.systemTemp.createTempSync('tab_ui_sync_test_');
  final dbPath = nextTestDbPath();
  final db = await IndexDb.open(databaseFactoryFfiNoIsolate, dbPath);
  final td = _FakeTdClient()
    ..responses['getChats'] = [
      {'chat_ids': <int>[]},
    ];
  final auth = AuthService(
    td,
    apiId: 1,
    apiHash: 'h',
    databaseDirectory: tempDir.path,
    filesDirectory: '${tempDir.path}/files',
    databaseEncryptionKey: '',
  );
  final am = AccountManager(tempDir.path)
    ..addOrUpdateAccount('default', name: 'Test');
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
  testWidgets(
      'CrawlerTheme configures thin scrollbar, hairline divider, and Soft Primary AppCapsulePill',
      (tester) async {
    for (final theme in [CrawlerTheme.light(), CrawlerTheme.dark()]) {
      expect(theme.scrollbarTheme.thickness?.resolve(const {}), 5.0);
      expect(theme.dividerTheme.thickness, 0.5);
      final expectedIndicator = theme.colorScheme.primary.withValues(
        alpha: theme.brightness == Brightness.dark ? 0.18 : 0.12,
      );
      expect(theme.navigationBarTheme.indicatorColor, expectedIndicator);
      expect(theme.navigationRailTheme.indicatorColor, expectedIndicator);
    }

    final light = CrawlerTheme.light();
    await tester.pumpWidget(
      MaterialApp(
        theme: light,
        home: const Scaffold(
          body: AppCapsulePill(
            icon: Icons.folder_rounded,
            label: 'Active',
            active: true,
          ),
        ),
      ),
    );
    final material = tester.widget<Material>(
      find.descendant(
        of: find.byType(AppCapsulePill),
        matching: find.byType(Material),
      ),
    );
    expect(
      material.color,
      AppUiTokens.softPrimaryFill(light.colorScheme, Brightness.light),
    );
    final icon = tester.widget<Icon>(find.byIcon(Icons.folder_rounded));
    expect(icon.color, light.colorScheme.primary);
  });

  testWidgets(
      'All 5 HomeShell tabs render pinned sub-headers with zero overflow at 320x640 (1.2x)',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final h = await tester.runAsync(_createHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });

    await tester.runAsync(
      () => h.db.setVisibleTabIds(['vault', 'shared', 'tags', 'trash', 'settings']),
    );
    h.settings.visibleTabIds = ['vault', 'shared', 'tags', 'trash', 'settings'];

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: MaterialApp(
          theme: CrawlerTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.2),
            ),
            child: child!,
          ),
          home: const HomeShell(),
        ),
      ),
    );
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();

    // Tab 0: Vault picker, collapsible search icon, and browse controls stay visible in an empty Vault
    expect(
      find.byKey(const ValueKey<String>('browse-scope-dropdown')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey<String>('header-search-toggle-btn')), findsOneWidget);
    expect(find.byType(AppSearchCapsule), findsNothing);
    expect(find.byType(DriveBreadcrumb), findsNothing);
    expect(tester.takeException(), isNull);

    // Tab 1: Shared Vaults — unified DriveTopBar section pill, no duplicate AppSectionHeader
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.people_outline),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(AppSectionHeader), findsNothing);
    expect(find.byKey(const ValueKey<String>('header-search-toggle-btn')), findsOneWidget);
    expect(find.byType(AppSearchCapsule), findsNothing);
    expect(tester.takeException(), isNull);

    // Tab 2: Tags — unified DriveTopBar section pill, no duplicate AppSectionHeader
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.label_outline),
      ),
    );
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
    expect(find.byType(AppSectionHeader), findsNothing);
    expect(find.byKey(const ValueKey<String>('header-search-toggle-btn')), findsOneWidget);
    expect(find.byType(AppSearchCapsule), findsNothing);
    expect(tester.takeException(), isNull);

    // Tab 3: Trash — DriveBreadcrumb shown inside Trash
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.delete_outline),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(DriveBreadcrumb), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tab 4: Settings — search capsule hidden, no duplicate AppSectionHeader
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.settings_outlined),
      ),
    );
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(find.byType(AppSectionHeader), findsNothing);
    expect(find.byType(AppSearchCapsule), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'TagsScreen and SettingsScreen expand full-width on 1000x800 and preserve empty states',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final h = await tester.runAsync(_createHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });

    // Tags empty state still displays pinned AppSectionHeader full-width
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: MaterialApp(
          theme: CrawlerTheme.light(),
          home: const Scaffold(body: TagsScreen()),
        ),
      ),
    );
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
    expect(find.byType(AppSectionHeader), findsOneWidget);
    expect(tester.getSize(find.byType(AppSectionHeader)).width, 1000.0);
    expect(find.text(h.settings.t('tags_empty')), findsOneWidget);

    // Embedded SettingsScreen renders full-width (> 720px) with pinned AppSectionHeader
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: MaterialApp(
          theme: CrawlerTheme.light(),
          home: const Scaffold(body: SettingsScreen(showAppBar: false)),
        ),
      ),
    );
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
    expect(find.byType(AppSectionHeader), findsOneWidget);
    expect(tester.getSize(find.byType(AppSectionHeader)).width, 1000.0);
    expect(tester.getSize(find.byType(ListView)).width, 1000.0);

    // SharedVaultScreen empty state keeps pinned AppSectionHeader and single Scan CTA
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
          theme: CrawlerTheme.light(),
          home: Scaffold(
            body: SharedVaultScreen(
              onDownload: (_, __) async {},
              onPreview: (_, __) {},
            ),
          ),
        ),
      ),
    );
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
    expect(find.byType(AppSectionHeader), findsOneWidget);
    expect(tester.getSize(find.byType(AppSectionHeader)).width, 1000.0);
    expect(find.text(h.settings.t('shared_vault_scan')), findsOneWidget);
  });

  test('tab and scope labels match TeleVault Desktop in vi and en', () {
    final vi = viStrings();
    final en = enStrings();

    expect(vi['nav_vault'], 'My Vault');
    expect(vi['nav_shared_vaults'], 'Chia sẻ với tôi');
    expect(vi['shared_vault_title'], 'Chia sẻ với tôi');
    expect(vi['nav_tags'], 'Thẻ');
    expect(vi['nav_trash'], 'Thùng Rác');
    expect(vi['nav_settings'], 'Cài đặt');
    expect(vi['scope_folders'], 'Theo thư mục');
    expect(vi['scope_stories'], 'Toàn bộ truyện');
    expect(vi['scope_files'], 'Toàn bộ tệp');

    expect(en['nav_vault'], 'My Vault');
    expect(en['nav_shared_vaults'], 'Shared with me');
    expect(en['shared_vault_title'], 'Shared with me');
    expect(en['nav_tags'], 'Tags');
    expect(en['nav_trash'], 'Trash');
    expect(en['nav_settings'], 'Settings');
    expect(en['scope_folders'], 'By folders');
    expect(en['scope_stories'], 'All story folders');
    expect(en['scope_files'], 'All files');
  });

  testWidgets(
      'BrowseScopeDropdown fits 320x640 (1.2x) and SettingsScreen customizes dynamic bottom tabs',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final h = await tester.runAsync(_createHarness);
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
          theme: CrawlerTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.2),
            ),
            child: child!,
          ),
          home: const HomeShell(),
        ),
      ),
    );
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();

    // The scope selector stays available even when the vault is empty
    expect(
      find.byKey(const ValueKey<String>('browse-scope-dropdown')),
      findsOneWidget,
    );
    expect(find.byType(DriveBreadcrumb), findsNothing);
    expect(tester.takeException(), isNull);

    // Default bottom nav has 4 destinations (Vault, Library, Shared, Settings)
    expect(find.byKey(const ValueKey<String>('nav-dest-vault')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-dest-downloads')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-dest-shared')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-dest-settings')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('nav-dest-tags')), findsNothing);
    expect(find.byKey(const ValueKey<String>('nav-dest-transfers')), findsNothing);
    expect(find.byKey(const ValueKey<String>('nav-dest-trash')), findsNothing);
    expect(
      AppTabSettings.defaultVisibleTabIds,
      [
        AppTabSettings.tabVault,
        AppTabSettings.tabDownloads,
        AppTabSettings.tabShared,
        AppTabSettings.tabSettings,
      ],
    );
    expect(
      AppTabSettings.allTabIds
          .where((id) => !AppTabSettings.defaultVisibleTabIds.contains(id))
          .toList(),
      [
        AppTabSettings.tabTags,
        AppTabSettings.tabTransfers,
        AppTabSettings.tabYoutube,
        AppTabSettings.tabTrash,
      ],
    );

    // Open Settings tab and expand Bottom tabs customization
    await tester.tap(find.byKey(const ValueKey<String>('nav-dest-settings')));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();

    final tabsHeader =
        find.byKey(const ValueKey<String>('settings_section_header_tabs'));
    await tester.scrollUntilVisible(
      tabsHeader,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(tabsHeader);
    await tester.pumpAndSettle();
    await tester.tap(tabsHeader);
    await tester.pumpAndSettle();

    final expandTile =
        find.byKey(const ValueKey<String>('settings_tabs_expand_tile'));
    await tester.scrollUntilVisible(
      expandTile,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(expandTile);
    await tester.pumpAndSettle();
    await tester.tap(expandTile);
    await tester.pumpAndSettle();

    // Enable Transfers tab
    final hiddenTransfers =
        find.byKey(const ValueKey<String>('hidden-tab-transfers'));
    await tester.scrollUntilVisible(
      hiddenTransfers,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(hiddenTransfers);
    await tester.pumpAndSettle();
    await tester.tap(hiddenTransfers);
    await tester.pumpAndSettle();
    expect(
      h.settings.visibleTabIds,
      contains(AppTabSettings.tabTransfers),
    );
    expect(
      find.byKey(const ValueKey<String>('nav-dest-transfers')),
      findsOneWidget,
    );

    // Hide Shared tab
    final visibleShared = find.byKey(const ValueKey<String>('visible-tab-shared'));
    await tester.ensureVisible(visibleShared);
    await tester.pumpAndSettle();
    await tester.tap(visibleShared);
    await tester.pumpAndSettle();
    expect(
      h.settings.visibleTabIds,
      isNot(contains(AppTabSettings.tabShared)),
    );
    expect(find.byKey(const ValueKey<String>('nav-dest-shared')), findsNothing);

    // Verify persisted in IndexDb
    expect(
      await h.db.getVisibleTabIds(),
      h.settings.visibleTabIds,
    );

    // Minimum 2 tabs enforcement: when only 2 remain, switches are disabled
    await h.settings.setVisibleTabIds(
      [AppTabSettings.tabVault, AppTabSettings.tabSettings],
    );
    await tester.pumpAndSettle();
    final vaultSwitch = tester.widget<SwitchListTile>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('visible-tab-vault')),
        matching: find.byType(SwitchListTile),
      ),
    );
    expect(vaultSwitch.onChanged, isNull);
    expect(tester.takeException(), isNull);
  });

  test('AppTabSettings includes tabDownloads with localized vi/en labels', () {
    expect(AppTabSettings.allTabIds, contains(AppTabSettings.tabDownloads));
    expect(
      AppTabSettings.resolveTabLabel(AppTabSettings.tabDownloads, viStrings()),
      'Thư viện',
    );
    expect(
      AppTabSettings.resolveTabLabel(AppTabSettings.tabDownloads, enStrings()),
      'Library',
    );
  });
}
