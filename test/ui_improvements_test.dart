import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:televault/app_bootstrap.dart';
import 'package:televault/models/caption_codec.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/providers/shared_vault_provider.dart';
import 'package:televault/providers/vault_provider.dart';
import 'package:televault/screens/browser_screen.dart';
import 'package:televault/screens/home_shell.dart';
import 'package:televault/screens/settings_screen.dart';
import 'package:televault/screens/shared_vault_screen.dart';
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
import 'package:televault/widgets/drive_sidebar.dart';
import 'package:televault/widgets/upload_activity_panel.dart';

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
  final tempDir = Directory.systemTemp.createTempSync('ui_test_');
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
  final session = _TestSessionProvider(credentialsStore: store);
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
  testWidgets('SettingsScreen respects showAppBar, System theme, and Save-As Clear',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1000);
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

    await h.db.setSaveAsDirectory('/tmp/export');
    await h.settings.setThemePreference(AppThemePreference.system);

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

    expect(find.byType(AppBar), findsOneWidget);

    // Expand Appearance and Storage sections (collapsed by default)
    await tester.tap(
      find.byKey(const ValueKey<String>('settings_section_header_appearance')),
    );
    await tester.pumpAndSettle();
    expect(find.text(h.settings.t('settings_theme_system')), findsOneWidget);

    final storageHeader =
        find.byKey(const ValueKey<String>('settings_section_header_storage'));
    await tester.scrollUntilVisible(
      storageHeader,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(storageHeader);
    await tester.pumpAndSettle();
    await tester.tap(storageHeader);
    await tester.pumpAndSettle();
    expect(find.text('/tmp/export'), findsOneWidget);

    final clearFinder = find.text(h.settings.t('settings_save_as_clear'));
    await tester.scrollUntilVisible(
      clearFinder,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(clearFinder);
    await tester.pumpAndSettle();
    await tester.tap(clearFinder);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(await h.db.getSaveAsDirectory(), isNull);
    expect(find.text(h.settings.t('settings_save_as_empty')), findsOneWidget);
  });

  testWidgets('BrowserScreen Stories scope shows subtext and navigates to nested story.path',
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

    await h.db.upsert(VaultEntry(
      messageId: 10,
      path: '/Manga/Naruto/Vol 01.cbz',
      size: 2048,
      sha256: 'abc',
      mtime: DateTime.utc(2026, 2, 1),
    ));

    final vp = VaultProvider(h.db);
    await tester.runAsync(vp.refresh);
    vp.setScope(BrowseScope.stories);
    final ui = DriveUiProvider();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
          ChangeNotifierProvider.value(value: vp),
          ChangeNotifierProvider.value(value: ui),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: BrowserScreen(
              onOpenFile: (_) {},
              onPreviewFile: (_) {},
              onSaveFile: (_) async {},
              onSaveFolder: (_) {},
              onCreateFolderInCurrent: () {},
              onUploadFiles: () {},
              onUploadFolder: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Naruto'), findsOneWidget);
    expect(find.text('Manga'), findsOneWidget);

    await tester.tap(find.text('Naruto'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();

    expect(vp.currentFolder, '/Manga/Naruto/');
    expect(vp.scope, BrowseScope.folders);
    expect(find.text('Vol 01.cbz'), findsOneWidget);
  });

  testWidgets('SharedVaultScreen uses read-only menu and passes chatId on download/preview',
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

    final fileEntry = VaultEntry(
      messageId: 50,
      path: '/SharedBook.pdf',
      size: 1024,
      sha256: 'h',
      mtime: DateTime.utc(2026, 5, 1),
    );
    h.td.responses['getChats'] = [
      {'chat_ids': [200]},
    ];
    h.td.responses['getChat'] = [
      {
        'id': 200,
        'title': 'Partner Vault',
        'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20},
      },
    ];
    h.td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1'},
    ];
    h.td.responses['getChatHistory'] = [
      {
        '@type': 'messages',
        'messages': [
          {
            '@type': 'message',
            'id': 50,
            'chat_id': 200,
            'content': {
              '@type': 'messageDocument',
              'document': {'document': {'id': 900}},
              'caption': {'text': encodeCaption(fileEntry)},
            },
          },
        ],
      },
      {'@type': 'messages', 'messages': []},
    ];

    final manager = SharedVaultManager(
      td: h.td,
      ownChatId: -100,
      userDataPath: h.tempDir.path,
      dbFactory: databaseFactoryFfiNoIsolate,
    );
    await tester.runAsync(() async {
      await manager.discover();
      await manager.scanVault(200);
    });
    final sv = SharedVaultProvider(manager);
    final ui = DriveUiProvider();
    addTearDown(() async {
      sv.dispose();
      await tester.runAsync(manager.dispose);
    });

    int? downloadedChatId;
    VaultEntry? downloadedEntry;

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
              onDownload: (chatId, entry) async {
                downloadedChatId = chatId;
                downloadedEntry = entry;
              },
              onPreview: (_, __) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Partner Vault'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();

    expect(sv.error, isNull);
    expect(find.text('SharedBook.pdf'), findsOneWidget);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(find.text(h.settings.t('action_preview')), findsOneWidget);
    expect(find.text(h.settings.t('action_download')), findsOneWidget);
    expect(find.text(h.settings.t('action_rename')), findsNothing);
    expect(find.text(h.settings.t('action_trash')), findsNothing);

    await tester.tap(find.text(h.settings.t('action_download')));
    await tester.pumpAndSettle();
    expect(downloadedChatId, 200);
    expect(downloadedEntry?.messageId, 50);
  });

  testWidgets('UploadActivityPanel toggles collapsed/expanded state', (tester) async {
    final h = await tester.runAsync(_createTestHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });

    h.session.queue.restorePaused(
      TransferTask(
        id: 't1',
        kind: TransferKind.upload,
        label: 'sample.pdf',
        run: (_) async {},
      ),
    );
    final ui = DriveUiProvider();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
          ChangeNotifierProvider.value(value: ui),
        ],
        child: const MaterialApp(
          home: Scaffold(body: UploadActivityPanel()),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('sample.pdf'), findsOneWidget);
    expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);

    await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
    await tester.pump();

    expect(ui.uploadPanelExpanded, isFalse);
    expect(find.text('sample.pdf'), findsNothing);
    expect(find.byIcon(Icons.keyboard_arrow_up), findsOneWidget);
  });

  testWidgets('HomeShell adapts between compact NavigationBar + FAB and wide DriveSidebar',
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

    // Compact width (400x800)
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

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byKey(const ValueKey<String>('header-new-action-btn')), findsOneWidget);
    expect(find.byType(DriveSidebar), findsNothing);

    // Navigate to Settings tab on compact NavigationBar -> embedded SettingsScreen (no AppBar)
    await tester.tap(find.text(h.settings.t('nav_settings')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byKey(const ValueKey<String>('header-new-action-btn')), findsNothing);

    // Medium width (700x800) -> menu button + header new action, no NavigationBar, no persistent DriveSidebar
    tester.view.physicalSize = const Size(700, 800);
    await tester.pump();
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(DriveSidebar), findsNothing);
    expect(find.byIcon(Icons.menu_rounded), findsOneWidget);

    // Wide width (1000x800) -> persistent DriveSidebar
    tester.view.physicalSize = const Size(1000, 800);
    await tester.pump();

    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(DriveSidebar), findsOneWidget);
  });

  testWidgets('HomeShell keeps Trash selected and hides FAB when inside nested Trash subfolder',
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
    // Trash is optional. Exercise a configuration with it at index 3.
    await h.settings.setVisibleTabIds(const [
      AppTabSettings.tabVault, AppTabSettings.tabDownloads,
      AppTabSettings.tabShared, AppTabSettings.tabTrash,
    ]);
    await h.db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/Rác/'));
    await h.db.upsert(VaultEntry(
      messageId: 2,
      path: '/Rác/docs/old.txt',
      size: 10,
      sha256: 'abc',
      mtime: DateTime.utc(2026),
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

    // Open Trash tab -> open 'docs' subfolder inside Trash
    await tester.tap(find.text(h.settings.t('nav_trash')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('docs'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(navBar.selectedIndex, 3);
    expect(find.byKey(const ValueKey<String>('header-new-action-btn')), findsNothing);
    expect(find.text('old.txt'), findsOneWidget);
  });
}
