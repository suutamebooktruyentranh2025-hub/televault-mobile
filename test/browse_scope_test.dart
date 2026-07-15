import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/vault_provider.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/widgets/browse_scope_dropdown.dart';

import 'helpers/test_db.dart';

class FakeIndexDb extends Fake implements IndexDb {
  @override
  Future<List<VaultEntry>> getAll() async => [];
}

void main() {
  group('BrowseScope DB Logic Tests', () {
    late IndexDb db;
    late String dbPath;

    setUp(() async {
      sqfliteFfiInit();
      dbPath = nextTestDbPath();
      db = await IndexDb.open(databaseFactoryFfi, dbPath);
      await db.upsert(VaultEntry(
        messageId: 1,
        path: '/Manga/Naruto/Vol 01.cbz',
        size: 100,
        sha256: 'h1',
        mtime: DateTime.utc(2026, 1, 1),
      ));
      await db.upsert(VaultEntry(
        messageId: 2,
        path: '/Manga/One Piece/Ch 01.zip',
        size: 200,
        sha256: 'h2',
        mtime: DateTime.utc(2026, 1, 2),
      ));
      await db.upsert(VaultEntry(
        messageId: 3,
        path: '/random.pdf',
        size: 300,
        sha256: 'h3',
        mtime: DateTime.utc(2026, 1, 3),
      ));
    });

    tearDown(() async {
      await db.close();
      await deleteTestDb(dbPath);
    });

    test('VaultProvider defaults to folders scope', () async {
      final vp = VaultProvider(db);
      await vp.refresh();
      expect(vp.scope, BrowseScope.folders);
      expect(vp.listing.folders, ['Manga']);
      expect(vp.listing.files.map((f) => f.name), ['random.pdf']);
    });

    test('VaultProvider files scope returns all visible files flat', () async {
      final vp = VaultProvider(db);
      await vp.refresh();
      vp.setScope(BrowseScope.files);
      final sorted = vp.sortedListing(VaultSortField.name, SortDirection.ascending);
      expect(sorted.folders, isEmpty);
      expect(sorted.files.length, 3);
      expect(sorted.files.map((f) => f.name), ['Ch 01.zip', 'Vol 01.cbz', 'random.pdf']);
    });

    test('VaultProvider stories scope groups manga story folders', () async {
      final vp = VaultProvider(db);
      await vp.refresh();
      vp.setScope(BrowseScope.stories);
      final sorted = vp.sortedListing(VaultSortField.name, SortDirection.ascending);
      expect(sorted.folders, contains('Naruto'));
      expect(sorted.folders, contains('One Piece'));
      expect(sorted.files, isEmpty);

      final stories = vp.sortedStories(VaultSortField.size, SortDirection.descending);
      expect(stories.map((s) => s.name).toList(), ['One Piece', 'Naruto']);
      expect(stories.first.size, 200);
      expect(stories.first.path, '/Manga/One Piece/');
      expect(stories.first.subtext, 'Manga');
    });
  });

  group('BrowseScopeDropdown Widget Tests', () {
    testWidgets('shows current scope and switches via pulldown menu', (tester) async {
      final settings = AppSettingsProvider();
      final vp = VaultProvider(FakeIndexDb());

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: vp),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: BrowseScopeDropdown(compactOverride: false),
            ),
          ),
        ),
      );

      final trigger = find.byKey(const ValueKey<String>('browse-scope-dropdown'));
      expect(trigger, findsOneWidget);
      expect(find.text(settings.labels['scope_folders']!), findsOneWidget);

      // Open dropdown and select All files
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(find.text(settings.labels['scope_folders_hint']!), findsOneWidget);
      expect(find.text(settings.labels['scope_stories']!), findsOneWidget);
      expect(find.text(settings.labels['scope_stories_hint']!), findsOneWidget);
      expect(find.text(settings.labels['scope_files']!), findsOneWidget);
      expect(find.text(settings.labels['scope_files_hint']!), findsOneWidget);

      await tester.tap(find.text(settings.labels['scope_files']!));
      await tester.pumpAndSettle();
      expect(vp.scope, BrowseScope.files);

      // Re-open dropdown and select All story folders
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      await tester.tap(find.text(settings.labels['scope_stories']!));
      await tester.pumpAndSettle();
      expect(vp.scope, BrowseScope.stories);
    });
  });
}
