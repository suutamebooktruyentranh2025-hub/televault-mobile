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
import 'package:televault/widgets/mobile_selection_bar.dart';
import 'package:televault/widgets/vault_browser_views.dart';
import 'package:televault/widgets/vault_rescan_dialog.dart';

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
  testWidgets('My Vault transfer strip stays under search and opens Transfers',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final h = await tester.runAsync(() => _createHarness());
    if (h == null) fail('harness failed');
    addTearDown(() async {
      h.session.dispose();
      await h.td.close();
      await h.db.close();
      await deleteTestDb(h.dbPath);
      if (h.tempDir.existsSync()) h.tempDir.deleteSync(recursive: true);
    });
    h.settings.visibleTabIds = ['vault', 'downloads', 'transfers'];
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.settings),
          ChangeNotifierProvider<SessionProvider>.value(value: h.session),
        ],
        child: MaterialApp(
          theme: CrawlerTheme.light(),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: 1.2,
            maxScaleFactor: 1.2,
            child: child!,
          ),
          home: const HomeShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final strip = find.byKey(const ValueKey('vault-transfer-progress'));
    expect(strip, findsNothing);
    final done = Completer<void>();
    final jobs = [
      for (final kind in [TransferKind.upload, TransferKind.download])
        h.session.queue.add(TransferTask(
          id: kind.name,
          label: 'private.mp4',
          kind: kind,
          totalBytes: 100,
          run: (report) {
            report(kind == TransferKind.upload ? 0.25 : 0.75);
            return done.future;
          },
        )),
    ];
    await tester.pumpAndSettle();
    expect(strip, findsOneWidget);
    final downloads = find.byKey(const ValueKey('nav-dest-downloads'));
    expect(downloads, findsOneWidget);
    expect(find.descendant(of: downloads, matching: find.byType(Badge)), findsNothing);
    expect(find.descendant(
      of: find.byKey(const ValueKey('nav-dest-transfers')),
      matching: find.byType(Badge),
    ), findsWidgets);
    expect(tester.getTopLeft(strip).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(find.byType(DriveTopBar)).dy - 48));
    expect(tester.getSize(strip).height, lessThanOrEqualTo(48));
    expect(find.text('25%'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final ctx = tester.element(find.byType(DriveTopBar));
    final ui = ctx.read<DriveUiProvider>();
    final vault = ctx.read<VaultProvider>();
    await vault.goTo(kTrashFolder);
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
    await vault.goTo('/');
    await tester.pumpAndSettle();
    h.session.queue.tasks.first.lastStats = const TransferProgressInfo(
      fraction: .25, bytesDone: 25, bytesTotal: 100, bytesPerSecond: 1024,
    );
    await tester.tap(strip);
    await tester.pumpAndSettle();
    expect(ui.section, DriveSection.transfers);
    expect(strip, findsNothing);
    expect(find.textContaining('↑ '), findsNothing);
    expect(find.textContaining('↓ '), findsNothing);
    expect(find.text(h.settings.t('transfers_cancel_all')), findsOneWidget);
    await tester.tap(find.byTooltip(h.settings.t('action_cancel')));
    await tester.pumpAndSettle();
    expect(h.session.queue.tasks.first.status, TransferStatus.cancelled);
    expect(h.session.queue.tasks.last.status, TransferStatus.running);
    await tester.tap(find.byKey(const ValueKey('header-transfers-section-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('transfers-section-opt-download')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(h.settings.t('transfers_cancel_all')));
    await tester.pumpAndSettle();
    expect(h.session.queue.tasks.last.status, TransferStatus.cancelled);
    done.complete();
    await Future.wait(jobs);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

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

      expect(await db.search(query: 'Naruto', namesOnly: true), isEmpty);
      expect(await db.search(query: 'Naruto'), hasLength(1));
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

    await tester.runAsync(
      () => h.db.setVisibleTabIds(['vault', 'tags', 'trash', 'settings']),
    );
    h.settings.visibleTabIds = ['vault', 'tags', 'trash', 'settings'];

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

    // Vault picker above search (search is collapsed behind header icon on compact width).
    final menuBtn = find.byKey(const ValueKey<String>('compact-menu-btn'));
    final searchToggle = find.byKey(const ValueKey<String>('header-search-toggle-btn'));
    final newActionBtn = find.byKey(const ValueKey<String>('header-new-action-btn'));
    final scopeDropdown = find.byKey(const ValueKey<String>('browse-scope-dropdown'));
    final vaultPicker = find.byKey(const ValueKey('header-vault-picker'));
    expect(vaultPicker, findsOneWidget);
    expect(tester.getCenter(vaultPicker).dy, tester.getCenter(menuBtn).dy);
    expect(tester.getCenter(vaultPicker).dx, greaterThan(tester.getCenter(menuBtn).dx));
    expect(menuBtn, findsOneWidget);
    expect(searchToggle, findsOneWidget);
    expect(newActionBtn, findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byType(AppSearchCapsule), findsNothing);
    expect(scopeDropdown, findsOneWidget);
    expect(find.byKey(const ValueKey<String>('header-transfers-btn')), findsNothing);
    expect(find.byKey(const ValueKey<String>('header-view-toggle-btn')), findsOneWidget);

    await tester.tap(searchToggle);
    await tester.pumpAndSettle();
    final searchCapsule = find.byType(AppSearchCapsule);
    final foldersOnlyPill =
        find.byKey(const ValueKey<String>('vault_search_folders_only_pill'));
    expect(find.text('Thư mục'), findsOneWidget);
    expect(searchCapsule, findsOneWidget);
    expect(foldersOnlyPill, findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('vault_search_scope_pill')),
      findsNothing,
    );
    // Close search overlay so browse-scope-dropdown and sort toolbar are visible.
    await tester.tap(find.byKey(const ValueKey('vault-search-back')));
    await tester.pumpAndSettle();
    expect(scopeDropdown, findsOneWidget);
    final sort = find.byKey(const ValueKey('vault-sort-button'));
    expect(tester.getCenter(scopeDropdown).dy, closeTo(tester.getCenter(sort).dy, 1));
    expect(tester.getCenter(scopeDropdown).dx, lessThan(tester.getCenter(sort).dx));
    await tester.tap(vaultPicker);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('header-vault--100')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('header-vault--100')));
    await tester.pumpAndSettle();
    expect(find.byType(DriveBreadcrumb), findsNothing);
    // Re-open search for subsequent search assertions.
    await tester.tap(searchToggle);
    await tester.pumpAndSettle();

    // Vault search uses a stable hint and defaults to folders.
    final initialField = tester.widget<TextField>(find.byType(TextField));
    expect(
      initialField.decoration?.hintText,
      h.settings.labels['search_hint'],
    );
    await tester.enterText(find.byType(TextField), 'Manga');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('Manga', findRichText: true), findsWidgets);

    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('guide.pdf'), findsNothing);

    // Choose file names from the filter sheet to search across the vault.
    expect(find.text('Tìm trong tệp'), findsOneWidget);
    await tester.tap(foldersOnlyPill);
    await tester.pumpAndSettle();
    expect(find.text('Tìm theo'), findsOneWidget);
    expect(find.text('Tên thư mục'), findsOneWidget);
    await tester.tap(find.text('Tên tệp'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    final filesField = tester.widget<TextField>(find.byType(TextField));
    expect(
      filesField.decoration?.hintText,
      h.settings.labels['search_hint'],
    );
    expect(find.text('guide.pdf', findRichText: true), findsOneWidget);
    expect(find.text('guide_notes.txt', findRichText: true), findsOneWidget);
    expect(find.text('guide_other_series.cbz', findRichText: true), findsOneWidget);

    // A file at the vault root also has a route back to its search results.
    await tester.tap(find.text('guide.pdf', findRichText: true));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mở thư mục chứa tệp'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'guide');
    await tester.tap(find.descendant(
      of: find.byType(DriveBreadcrumb),
      matching: find.byIcon(Icons.arrow_back_rounded),
    ));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('guide.pdf', findRichText: true), findsOneWidget);

    // Clear search and navigate into /Manga/ subfolder
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Tìm kiếm gần đây'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('vault-search-back')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manga'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(find.byType(DriveBreadcrumb), findsOneWidget);

    // Switch BrowseScopeDropdown to All files -> breadcrumb hides while folder toggle remains available inside expanded search
    await tester.tap(scopeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(h.settings.labels['scope_files']!));
    await tester.pumpAndSettle();
    expect(find.byType(DriveBreadcrumb), findsNothing);
    expect(foldersOnlyPill, findsNothing);
    await tester.tap(searchToggle);
    await tester.pumpAndSettle();
    expect(foldersOnlyPill, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('vault-search-back')));
    await tester.pumpAndSettle();

    // Switch back to Folders scope
    await tester.tap(scopeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(h.settings.labels['scope_folders']!));
    await tester.pumpAndSettle();

    // Switch to Trash -> toggle pill hidden, search returns trash entry
    await tester.tap(find.byKey(const ValueKey<String>('nav-dest-trash')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(find.byType(DriveBreadcrumb), findsOneWidget);
    expect(foldersOnlyPill, findsNothing);
    expect(scopeDropdown, findsNothing);
    expect(vaultPicker, findsNothing);
    expect(find.byKey(const ValueKey('header-vault-actions')), findsNothing);
    await tester.tap(searchToggle);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('guide_deleted.txt'), findsOneWidget);

    // Switch to Tags -> toggle pill stays hidden, Trash entry never leaks
    await tester.tap(find.byKey(const ValueKey<String>('nav-dest-tags')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(foldersOnlyPill, findsNothing);
    await tester.tap(searchToggle);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(foldersOnlyPill, findsNothing);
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

  testWidgets('My Vault keeps the draft, results position and folder context',
      (tester) async {
    tester.view.physicalSize = const Size(390, 730);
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

    await tester.runAsync(() async {
      await h.db.setSearchHistory(['naruto', 'conan']);
      for (var i = 10; i < 40; i++) {
        await h.db.upsert(VaultEntry(
          messageId: i,
          path: '/Manga/Naruto/Naruto $i/Issue.cbz',
          size: 100,
          sha256: 'h$i',
          mtime: DateTime.utc(2026),
        ));
      }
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
              textScaler: const TextScaler.linear(1.0),
            ),
            child: child!,
          ),
          home: const HomeShell(),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    Future<void> settleDb() async {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }

    final searchToggle = find.byKey(const ValueKey<String>('header-search-toggle-btn'));
    final field = find.byType(TextField);
    final back = find.byKey(const ValueKey('vault-search-back'));
    final clear = find.byTooltip(h.settings.t('search_clear_tooltip'));
    final breadcrumb = find.byType(DriveBreadcrumb);
    String draft() => tester.widget<TextField>(field).controller!.text;
    expect(find.text('Tìm kiếm gần đây'), findsNothing);
    await tester.tap(searchToggle);
    await settleDb();
    expect(find.text('Tìm kiếm gần đây'), findsOneWidget);
    expect(find.byType(InputChip), findsNothing);
    await tester.tap(find.byTooltip('Xóa conan'));
    await settleDb();
    expect(find.text('conan'), findsNothing);
    await tester.tap(find.text('naruto'));
    await settleDb();
    expect(find.text('31 kết quả'), findsOneWidget);
    expect(find.byKey(const ValueKey('header-vault-actions')), findsOneWidget);
    expect(find.text('Manga › Naruto'), findsWidgets);
    expect(find.text('Liên quan'), findsOneWidget);
    await tester.tap(find.text('Liên quan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tên A–Z'));
    await tester.pumpAndSettle();
    final result = find.text('Naruto 21', findRichText: true);
    await tester.drag(find.byType(ListView).first, const Offset(0, -640));
    await tester.pumpAndSettle();
    final y = tester.getTopLeft(result).dy;
    await tester.tap(result);
    await settleDb();
    expect(draft(), 'naruto');
    expect(find.textContaining('Quay lại tìm kiếm'), findsNothing);
    expect(find.text('Tìm kiếm gần đây'), findsNothing);
    expect(breadcrumb, findsOneWidget);
    expect(find.text('Issue.cbz'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.descendant(of: breadcrumb, matching: find.byIcon(Icons.arrow_back_rounded)));
    await settleDb();
    expect(tester.getTopLeft(result).dy, closeTo(y, 1));
    expect(find.text('Tên A–Z'), findsOneWidget);
    await tester.tap(result);
    await settleDb();
    await tester.binding.handlePopRoute();
    await settleDb();
    expect(tester.getTopLeft(result).dy, closeTo(y, 1));
    await tester.tap(result);
    await settleDb();
    await tester.tap(field);
    await settleDb();
    expect(tester.getTopLeft(result).dy, closeTo(y, 1));
    await tester.tap(back);
    await settleDb();
    expect(breadcrumb, findsNothing);
    expect(draft(), 'naruto');
    await tester.tap(find.byKey(const ValueKey('vault-search-open')));
    await settleDb();
    await tester.tap(result);
    await settleDb();
    await tester.tap(clear);
    await settleDb();
    expect(draft(), isEmpty);
    expect(find.text('Issue.cbz'), findsOneWidget);
    expect(find.text('Tìm kiếm gần đây'), findsNothing);
    await tester.tap(field);
    await settleDb();
    await tester.tap(find.text('Xóa tất cả'));
    await settleDb();
    expect(await tester.runAsync(h.db.getSearchHistory), isEmpty);
    await tester.binding.handlePopRoute();
    await settleDb();
    expect(find.text('Issue.cbz'), findsOneWidget);

    // Explicit ancestor navigation leaves the result folder but retains the draft.
    await tester.enterText(field, 'naruto 21');
    await settleDb();
    await tester.tap(result);
    await settleDb();
    await tester.tap(find.descendant(of: breadcrumb, matching: find.text('Naruto')));
    await settleDb();
    expect(draft(), 'naruto 21');
    expect(find.byKey(const ValueKey('browse-scope-dropdown')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('header-new-action-btn')), findsOneWidget);

    // A rescan refreshes matches even if the query and folder type stay the same.
    await tester.tap(field);
    await settleDb();
    expect(find.text('1 kết quả'), findsOneWidget);
    final vp = tester.element(field).read<VaultProvider>();
    await tester.runAsync(() async {
      await h.db.upsert(VaultEntry(
        messageId: 42,
        path: '/More/Naruto 21/Vol.cbz',
        size: 100,
        sha256: 'h42',
        mtime: DateTime.utc(2026),
      ));
      await vp.refresh();
    });
    await settleDb();
    expect(find.text('2 kết quả'), findsOneWidget);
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

    await tester.runAsync(
      () => h.db.setVisibleTabIds(['vault', 'tags', 'trash', 'settings']),
    );
    h.settings.visibleTabIds = ['vault', 'tags', 'trash', 'settings'];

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

    await tester.tap(find.byKey(const ValueKey<String>('header-search-toggle-btn')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('vault_search_folders_only_pill')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tên tệp'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'guide');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('header-view-toggle-btn')));
    await tester.pumpAndSettle();

    expect(find.byType(VaultFileGridTile), findsWidgets);
    await tester.longPress(find.byType(VaultFileGridTile).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('vault_search_folders_only_pill')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tên thư mục'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('Tìm trong tệp'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vault-search-back')), findsNothing);
    expect(find.byType(VaultFolderGridTile), findsWidgets);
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
    expect(find.descendant(
      of: find.byType(VaultListHeader),
      matching: find.byKey(const ValueKey('browse-scope-dropdown')),
    ), findsOneWidget);
    expect(find.byIcon(Icons.menu_rounded), findsNothing);

    // Open Transfers on compact phone via Menu -> hides AppSearchCapsule & shows single clear button in Row 1
    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('compact-menu-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(h.settings.labels['transfers_title']!).last);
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

  testWidgets(
    'uncached TVENC tries streaming before offering a full download',
    (tester) async {
      tester.view.physicalSize = const Size(390, 800);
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

      await tester.runAsync(() => h.db.upsert(VaultEntry(
            messageId: 777,
            path: '/sample.mp4.tvenc',
            size: 1024,
            sha256: 'sha777',
            mtime: DateTime.utc(2026, 6, 1),
          )));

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
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('sample.mp4'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump();

      await tester.pumpAndSettle();
      expect(h.session.queue.tasks, isEmpty);
      expect(find.text(h.settings.t('reader_video_error_title')), findsOneWidget);
      expect(find.text(h.settings.t('transfer_retry')), findsOneWidget);
      expect(h.td.sent.any((r) => r['@type'] == 'getMessage' &&
          r['chat_id'] == -100 && r['message_id'] == 777), isTrue);
      await tester.tap(find.text(h.settings.t('action_download')));
      await tester.pumpAndSettle();
      expect(h.session.queue.tasks, hasLength(1));
      for (final task in List.of(h.session.queue.tasks)) {
        h.session.queue.cancel(task.id);
      }
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets(
    'tapping uncached non-direct-previewable file automatically starts Preview flow instead of file_not_cached SnackBar',
    (tester) async {
      tester.view.physicalSize = const Size(390, 800);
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

      await tester.runAsync(() => h.db.upsert(VaultEntry(
            messageId: 777,
            path: '/sample.mp3',
            size: 1024,
            sha256: 'sha777',
            mtime: DateTime.utc(2026, 6, 1),
          )));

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
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('sample.mp3'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump();

      expect(find.text(h.settings.t('file_not_cached')), findsNothing);
      expect(h.session.queue.tasks, isNotEmpty);
      expect(h.session.queue.tasks.first.label, 'sample.mp3');
      for (final t in List.of(h.session.queue.tasks)) {
        h.session.queue.cancel(t.id);
      }
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'VaultTransferProgressBar stays below status bar with no double gap during mobile multi-select',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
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

      await tester.runAsync(() => h.db.upsert(VaultEntry(
            messageId: 888,
            path: '/movie.mp4',
            size: 2048,
            sha256: 'sha888',
            mtime: DateTime.utc(2026, 6, 1),
          )));

      final gate = Completer<void>();
      h.session.queue.add(TransferTask(
        id: 'dl-888',
        kind: TransferKind.download,
        label: 'movie.mp4',
        totalBytes: 2048,
        run: (_) => gate.future,
      ));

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
                padding: const EdgeInsets.only(top: 44),
              ),
              child: child!,
            ),
            home: const HomeShell(),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();

      await tester.longPress(find.text('movie.mp4'));
      await tester.pumpAndSettle();

      final transferBar = find.byKey(const ValueKey('vault-transfer-progress'));
      final selectionBar = find.byType(MobileSelectionBar);
      expect(transferBar, findsOneWidget);
      expect(selectionBar, findsOneWidget);

      expect(
        tester.getTopLeft(transferBar).dy,
        greaterThanOrEqualTo(44),
      );
      expect(
        tester.getTopLeft(selectionBar).dy,
        closeTo(tester.getBottomLeft(transferBar).dy, 0.5),
      );

      gate.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
