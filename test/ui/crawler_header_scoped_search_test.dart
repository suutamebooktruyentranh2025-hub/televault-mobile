import 'dart:async';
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
import 'package:televault/providers/vault_provider.dart';
import 'package:televault/screens/home_shell.dart';
import 'package:televault/services/account_manager.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/telegram/auth_service.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/services/telegram/telegram_api_credentials_store.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/services/vault_service.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/utils/trash.dart';
import 'package:televault/widgets/app_ui_components.dart';
import 'package:televault/widgets/drive_breadcrumb.dart';
import 'package:televault/widgets/drive_sidebar.dart';
import 'package:televault/widgets/drive_top_bar.dart';
import 'package:televault/widgets/vault_browser_views.dart';
import 'package:televault/widgets/vault_rescan_dialog.dart';

import '../helpers/scripted_td.dart';
import '../helpers/test_db.dart';

class _FakeTdClient extends ScriptedTd implements TdClient {
  @override
  bool legacySetTdlibParameters = true;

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

class _FastChannelService extends ChannelService {
  _FastChannelService(super.td, super.db, {this.shouldThrow = false});

  final bool shouldThrow;

  @override
  Future<int> scanHistory(
    int chatId, {
    bool forceFull = false,
    void Function(int scanned)? onProgress,
    bool Function()? isCancelled,
  }) {
    if (shouldThrow) {
      return Future<int>.error(StateError('fast scan error'));
    }
    return Future<int>.value(42);
  }
}

Future<({
  Directory tempDir,
  String dbPath,
  IndexDb db,
  _FakeTdClient td,
  _TestSessionProvider session,
  AppSettingsProvider settings,
})> _createHarness({bool fastScanThrow = false, bool useFastScan = false}) async {
  sqfliteFfiInit();
  final tempDir = Directory.systemTemp.createTempSync('crawler_header_test_');
  final dbPath = nextTestDbPath();
  final db = await IndexDb.open(databaseFactoryFfiNoIsolate, dbPath);
  await db.upsert(VaultEntry(
    messageId: 1,
    path: '/guide.pdf',
    size: 100,
    sha256: 'h1',
    mtime: DateTime.utc(2026, 1, 1),
  ));
  await db.upsert(VaultEntry(
    messageId: 2,
    path: '/Manga/Naruto/guide_ch1_very_long_filename_for_two_line_grid_wrap.cbz',
    size: 200,
    sha256: 'h2',
    mtime: DateTime.utc(2026, 1, 2),
  ));
  await db.upsert(VaultEntry(
    messageId: 3,
    path: '/Docs/guide_notes.txt',
    size: 300,
    sha256: 'h3',
    mtime: DateTime.utc(2026, 1, 3),
  ));
  await db.upsert(VaultEntry(
    messageId: 4,
    path: '${kTrashFolder}guide_deleted.txt',
    size: 400,
    sha256: 'h4',
    mtime: DateTime.utc(2026, 1, 4),
  ));
  await db.upsert(VaultEntry(
    messageId: 5,
    path: '/Manga2/guide_other_series.cbz',
    size: 500,
    sha256: 'h5',
    mtime: DateTime.utc(2026, 1, 5),
  ));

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
  final ch = useFastScan
      ? _FastChannelService(td, db, shouldThrow: fastScanThrow)
      : ChannelService(td, db);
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
  group('IndexDb scoped search & prefix normalization', () {
    late IndexDb db;
    late String dbPath;

    setUp(() async {
      sqfliteFfiInit();
      dbPath = nextTestDbPath();
      db = await IndexDb.open(databaseFactoryFfi, dbPath);
      await db.upsert(VaultEntry(
        messageId: 1,
        path: '/guide.pdf',
        size: 100,
        sha256: 'h1',
        mtime: DateTime.utc(2026, 1, 1),
      ));
      await db.upsert(VaultEntry(
        messageId: 2,
        path: '/Manga/guide_root_in_manga.cbz',
        size: 150,
        sha256: 'h2a',
        mtime: DateTime.utc(2026, 1, 1),
      ));
      await db.upsert(VaultEntry(
        messageId: 3,
        path: '/Manga/Naruto/guide_ch1.cbz',
        size: 200,
        sha256: 'h2',
        mtime: DateTime.utc(2026, 1, 2),
      ));
      await db.upsert(VaultEntry(
        messageId: 4,
        path: '/Manga2/guide_collision.cbz',
        size: 250,
        sha256: 'h2b',
        mtime: DateTime.utc(2026, 1, 2),
      ));
      await db.upsert(VaultEntry(
        messageId: 5,
        path: '/Docs/guide_notes.txt',
        size: 300,
        sha256: 'h3',
        mtime: DateTime.utc(2026, 1, 3),
      ));
      await db.upsert(VaultEntry(
        messageId: 6,
        path: '${kTrashFolder}guide_deleted.txt',
        size: 400,
        sha256: 'h4',
        mtime: DateTime.utc(2026, 1, 4),
      ));
    });

    tearDown(() async {
      await db.close();
      await deleteTestDb(dbPath);
    });

    test('filters by allVault, direct root children, recursive subfolder, and trash without prefix collision', () async {
      final all = await db.search(query: 'guide');
      expect(all.map((e) => e.name).toSet(), {
        'guide.pdf',
        'guide_root_in_manga.cbz',
        'guide_ch1.cbz',
        'guide_collision.cbz',
        'guide_notes.txt',
      });

      final rootOnly = await db.search(
        query: 'guide',
        folderPrefix: '/',
        directChildrenOnly: true,
      );
      expect(rootOnly.map((e) => e.name).toList(), ['guide.pdf']);

      // /Manga/ must NOT match /Manga2/guide_collision.cbz
      final mangaRecursive = await db.search(
        query: 'guide',
        folderPrefix: '/Manga/',
      );
      expect(
        mangaRecursive.map((e) => e.name).toSet(),
        {'guide_root_in_manga.cbz', 'guide_ch1.cbz'},
      );

      // directChildrenOnly inside /Manga/ excludes nested /Manga/Naruto/
      final mangaDirect = await db.search(
        query: 'guide',
        folderPrefix: '/Manga/',
        directChildrenOnly: true,
      );
      expect(mangaDirect.map((e) => e.name).toList(), ['guide_root_in_manga.cbz']);

      // Unnormalized prefixes (missing leading/trailing slash, duplicate slash, whitespace)
      final noSlashes = await db.search(query: 'guide', folderPrefix: 'Manga');
      expect(
        noSlashes.map((e) => e.name).toSet(),
        {'guide_root_in_manga.cbz', 'guide_ch1.cbz'},
      );
      final doubleSlashes =
          await db.search(query: 'guide', folderPrefix: '//Manga//');
      expect(
        doubleSlashes.map((e) => e.name).toSet(),
        {'guide_root_in_manga.cbz', 'guide_ch1.cbz'},
      );
      final blankPrefix = await db.search(query: 'guide', folderPrefix: '   ');
      expect(blankPrefix.length, all.length);

      // Trash search
      final trashOnly = await db.search(
        query: 'guide',
        folderPrefix: kTrashFolder,
        includeTrash: true,
      );
      expect(trashOnly.map((e) => e.name).toList(), ['guide_deleted.txt']);

      // Empty query + empty tags returns empty list
      expect(await db.search(query: '   '), isEmpty);
    });
  });

  group('DriveUiProvider searchScope', () {
    test('defaults to allVault, toggles cleanly, and resets on leaving vault section', () {
      final ui = DriveUiProvider();
      expect(ui.searchScope, VaultSearchScope.allVault);
      ui.toggleSearchScope();
      expect(ui.searchScope, VaultSearchScope.currentFolder);
      ui.setSection(DriveSection.tags);
      expect(ui.searchScope, VaultSearchScope.allVault);
      ui.setSection(DriveSection.vault);
      ui.toggleSearchScope();
      expect(ui.searchScope, VaultSearchScope.currentFolder);
      ui.toggleSearchScope();
      expect(ui.searchScope, VaultSearchScope.allVault);
    });
  });

  testWidgets(
      'HomeShell 2-tier borderless header, scoped search (root/subfolder/trash), cross-tab isolation, and Settings layout',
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
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    // Row 1 sits above Row 2 SearchCapsule
    final menuBtn = find.byKey(const ValueKey<String>('compact-menu-btn'));
    final scopeDropdown = find.byKey(const ValueKey<String>('browse-scope-dropdown'));
    final searchCapsule = find.byType(AppSearchCapsule);
    final scopePill = find.byKey(const ValueKey<String>('vault_search_scope_pill'));

    expect(menuBtn, findsOneWidget);
    expect(scopeDropdown, findsOneWidget);
    expect(find.byKey(const ValueKey<String>('header-transfers-btn')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('header-view-toggle-btn')), findsOneWidget);
    expect(searchCapsule, findsOneWidget);
    expect(scopePill, findsOneWidget);
    expect(
      tester.getCenter(scopeDropdown).dy,
      lessThan(tester.getTopLeft(searchCapsule).dy),
    );
    expect(find.byType(DriveBreadcrumb), findsNothing);

    // Search at root '/' -> allVault shows all 4 non-trash files
    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('guide.pdf'), findsOneWidget);
    expect(find.text('guide_notes.txt'), findsOneWidget);
    expect(find.text('guide_other_series.cbz'), findsOneWidget);

    // Toggle inline search scope pill -> root direct children only ('guide.pdf')
    await tester.tap(scopePill);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('guide.pdf'), findsOneWidget);
    expect(find.text('guide_notes.txt'), findsNothing);

    // Clear search and navigate into /Manga/ subfolder
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manga'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(find.byType(DriveBreadcrumb), findsOneWidget);

    // Scoped search inside /Manga/ matches only /Manga/** (excludes /Manga2/ and /Docs/)
    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(
      find.text('guide_ch1_very_long_filename_for_two_line_grid_wrap.cbz'),
      findsOneWidget,
    );
    expect(find.text('guide_other_series.cbz'), findsNothing);
    expect(find.text('guide.pdf'), findsNothing);

    // Clear search & switch BrowseScopeDropdown to All files -> breadcrumb & search scope pill hide (I4)
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    await tester.tap(scopeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(h.settings.labels['scope_files']!));
    await tester.pumpAndSettle();
    expect(find.byType(DriveBreadcrumb), findsNothing);
    expect(scopePill, findsNothing);

    // Switch back to Folders scope
    await tester.tap(scopeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(h.settings.labels['scope_folders']!));
    await tester.pumpAndSettle();

    // Switch to Trash -> DriveBreadcrumb shown, scoped search returns trash entry
    await tester.tap(find.byKey(const ValueKey<String>('nav-dest-trash')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(find.byType(DriveBreadcrumb), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('guide_deleted.txt'), findsOneWidget);

    // Switch to Tags while Trash was active & scope was currentFolder (C1 regression):
    // search scope must reset to allVault, scope pill stays hidden, Trash label never leaks.
    await tester.tap(find.byKey(const ValueKey<String>('nav-dest-tags')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(scopePill, findsNothing);
    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(scopePill, findsNothing);
    expect(find.text('guide.pdf'), findsOneWidget);
    expect(find.text('guide_deleted.txt'), findsNothing);

    // Switch to Settings -> search capsule hidden, no duplicate AppSectionHeader
    await tester.tap(find.byKey(const ValueKey<String>('nav-dest-settings')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(find.byType(AppSearchCapsule), findsNothing);
    expect(find.byType(AppSectionHeader), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('SearchResultsBody Grid mode renders without overflow at 320x640 with 1.5x text scale',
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
              textScaler: const TextScaler.linear(1.5),
            ),
            child: child!,
          ),
          home: const HomeShell(),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('header-view-toggle-btn')));
    await tester.pumpAndSettle();

    expect(find.byType(VaultFileGridTile), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DriveTopBar Transfers badge uses primary for active, error for failed, and clamps 99+ without overflow',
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

    final theme = CrawlerTheme.light();
    final ui = DriveUiProvider();
    final vp = VaultProvider(h.db);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
          ChangeNotifierProvider.value(value: ui),
          ChangeNotifierProvider.value(value: vp),
        ],
        child: MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.2),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: DriveTopBar(
              showCompactMenuButton: true,
              onCompactMenuPressed: () {},
              onTransfersPressed: () {},
              onRescanPressed: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('header-transfers-badge')), findsNothing);

    // Enqueue 105 queued tasks -> active badge uses primary and caps text at 99+
    final completers = <Completer<void>>[];
    for (var i = 0; i < 105; i++) {
      final c = Completer<void>();
      completers.add(c);
      unawaited(
        h.session.queue.add(
          TransferTask(
            id: 'active_$i',
            kind: TransferKind.upload,
            label: 'file_$i.bin',
            totalBytes: 100,
            run: (_) => c.future,
          ),
        ),
      );
    }
    await tester.pump();
    await tester.pump();

    final activeBadge = tester.widget<Container>(
      find.byKey(const ValueKey<String>('header-transfers-badge')),
    );
    final activeDeco = activeBadge.decoration as BoxDecoration;
    expect(activeDeco.color, theme.colorScheme.primary);
    expect(find.text('99+'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Reset active tasks and add 1 failed task -> badge uses error color
    h.session.queue.reset();
    for (final c in completers) {
      if (!c.isCompleted) c.complete();
    }
    h.session.queue.restorePaused(
      TransferTask(
        id: 'failed_1',
        kind: TransferKind.download,
        label: 'broken.bin',
        totalBytes: 100,
        run: (_) async {},
      )..status = TransferStatus.failed,
    );
    await tester.pump();
    await tester.pump();

    final failedBadge = tester.widget<Container>(
      find.byKey(const ValueKey<String>('header-transfers-badge')),
    );
    final failedDeco = failedBadge.decoration as BoxDecoration;
    expect(failedDeco.color, theme.colorScheme.error);
    expect(find.text('1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('showVaultRescanDialog dismisses cleanly on immediate completion and immediate error',
      (tester) async {
    for (final shouldThrow in [false, true]) {
      final h = await tester.runAsync(
        () => _createHarness(useFastScan: true, fastScanThrow: shouldThrow),
      );
      if (h == null) fail('harness failed');
      final vp = VaultProvider(h.db);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: h.settings),
            ChangeNotifierProvider<SessionProvider>.value(value: h.session),
            ChangeNotifierProvider.value(value: vp),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => showVaultRescanDialog(ctx, vp),
                  child: const Text('Run'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Run'));
      await tester.pumpAndSettle();
      // Confirm rescan dialog
      await tester.tap(find.text(h.settings.labels['action_ok']!));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Progress dialog must never remain stuck on screen
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);

      vp.dispose();
      h.session.dispose();
      await tester.runAsync(() async {
        await h.td.close();
        await h.db.close();
        await deleteTestDb(h.dbPath);
        if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
      });
    }
  });

  testWidgets('Tablet and Desktop layouts render appropriate DriveTopBar & Transfers single clear action',
      (tester) async {
    final h = await tester.runAsync(_createHarness);
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });

    // Tablet (700x800): drawer menu button present, no DriveSidebar
    tester.view.physicalSize = const Size(700, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: MaterialApp(
          theme: CrawlerTheme.light(),
          home: const HomeShell(),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.menu_rounded), findsOneWidget);
    expect(find.byType(DriveSidebar), findsNothing);

    // Desktop (1000x800): DriveSidebar shown, no drawer menu button
    tester.view.physicalSize = const Size(1000, 800);
    await tester.pumpAndSettle();
    expect(find.byType(DriveSidebar), findsOneWidget);
    expect(find.byIcon(Icons.menu_rounded), findsNothing);

    // Open Transfers on compact phone -> hides AppSearchCapsule & shows single clear button in Row 1
    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('header-transfers-btn')));
    await tester.pumpAndSettle();
    expect(find.byType(AppSearchCapsule), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('transfers_clear_finished_btn')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Standalone DriveTopBar mounts safely across all DriveSections without optional providers',
      (tester) async {
    final settings = AppSettingsProvider();
    final ui = DriveUiProvider();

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

    for (final section in DriveSection.values) {
      ui.setSection(section);
      await tester.pump();
      expect(tester.takeException(), isNull);
    }
  });
}
