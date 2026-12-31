import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/providers/vault_provider.dart';
import 'package:televault/screens/browser_screen.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/utils/trash.dart';
import 'package:televault/widgets/app_ui_components.dart';
import 'package:televault/widgets/drive_top_bar.dart';

class _FakeIndexDb extends Fake implements IndexDb {
  _FakeIndexDb(this.entries);
  final List<VaultEntry> entries;

  @override
  Future<List<VaultEntry>> getAll() async => entries;
}

void main() {
  testWidgets(
    'compact DriveTopBar collapses search behind icon and renders header + action without overflow at 320x640',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var newActionTapped = false;
      final settings = AppSettingsProvider();
      final ui = DriveUiProvider();
      final vp = VaultProvider(_FakeIndexDb(const []));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: ui),
            ChangeNotifierProvider.value(value: vp),
          ],
          child: MaterialApp(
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
                onPrefetchCoversPressed: () {},
                onRescanPressed: () {},
                onNewActionPressed: () => newActionTapped = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Search capsule hidden initially on compact width.
      expect(find.byType(AppSearchCapsule), findsNothing);
      final searchToggle =
          find.byKey(const ValueKey<String>('header-search-toggle-btn'));
      final newBtn =
          find.byKey(const ValueKey<String>('header-new-action-btn'));
      final lockBtn =
          find.byKey(const ValueKey<String>('header-vault-lock-btn'));
      expect(searchToggle, findsOneWidget);
      expect(newBtn, findsOneWidget);
      expect(lockBtn, findsNothing);
      expect(tester.takeException(), isNull);

      // Tapping + calls onNewActionPressed.
      await tester.tap(newBtn);
      await tester.pump();
      expect(newActionTapped, isTrue);

      // Tapping search icon expands AppSearchCapsule inline.
      await tester.tap(searchToggle);
      await tester.pumpAndSettle();
      expect(find.byType(AppSearchCapsule), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'BrowserScreen renders vault lock icon immediately after Sort at 320x640 (1.2x text) and toggles cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var lockToggled = false;
      final entries = [
        VaultEntry(
          messageId: 1,
          path: '/video.mp4',
          size: 1000,
          sha256: 'h1',
          mtime: DateTime.utc(2026, 1, 1),
        ),
      ];
      final vp = VaultProvider(_FakeIndexDb(entries));
      await vp.refresh();
      final ui = DriveUiProvider();
      final settings = AppSettingsProvider();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: ui),
            ChangeNotifierProvider.value(value: vp),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.2),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: BrowserScreen(
                onOpenFile: (_) {},
                onPreviewFile: (_) {},
                onSaveFile: (_) async {},
                onSaveFolder: (_) {},
                onCreateFolderInCurrent: () {},
                onUploadFiles: () {},
                onUploadFolder: () {},
                vaultUnlocked: false,
                onToggleVaultLock: () => lockToggled = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final sortBtn = find.byKey(const ValueKey<String>('vault-sort-button'));
      final lockBtn =
          find.byKey(const ValueKey<String>('header-vault-lock-btn'));
      expect(sortBtn, findsOneWidget);
      expect(lockBtn, findsOneWidget);
      expect(
        tester.getTopLeft(lockBtn).dx,
        greaterThanOrEqualTo(tester.getTopRight(sortBtn).dx),
      );
      expect(tester.takeException(), isNull);

      await tester.tap(lockBtn);
      await tester.pump();
      expect(lockToggled, isTrue);
    },
  );

  testWidgets(
    'BrowserScreen renders vault lock icon in desktop VaultListHeader and hides it in Trash',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final entries = [
        VaultEntry(
          messageId: 1,
          path: '/doc.pdf',
          size: 1000,
          sha256: 'h1',
          mtime: DateTime.utc(2026, 1, 1),
        ),
      ];
      final vp = VaultProvider(_FakeIndexDb(entries));
      await vp.refresh();
      final ui = DriveUiProvider();
      final settings = AppSettingsProvider();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: ui),
            ChangeNotifierProvider.value(value: vp),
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
                vaultUnlocked: true,
                onToggleVaultLock: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('header-vault-lock-btn')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.lock_open_rounded), findsOneWidget);

      await vp.goTo(kTrashFolder);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('header-vault-lock-btn')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'BrowserScreen collapses secondary chrome when scrolling down and restores on scroll up',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final entries = List.generate(
        40,
        (i) => VaultEntry(
          messageId: i + 1,
          path: '/Story ${i + 1}/01.cbz',
          size: 1000,
          sha256: 'h$i',
          mtime: DateTime.utc(2026, 1, 1),
        ),
      );
      final vp = VaultProvider(_FakeIndexDb(entries));
      await vp.refresh();
      final ui = DriveUiProvider()..setViewMode(VaultViewMode.grid);
      final settings = AppSettingsProvider();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: ui),
            ChangeNotifierProvider.value(value: vp),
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
      await tester.pumpAndSettle();

      final initialGridTop = tester.getTopLeft(find.byType(GridView)).dy;
      expect(initialGridTop, greaterThan(0));

      // Scroll down past threshold -> secondary chrome collapses and Grid moves up.
      await tester.drag(find.byType(GridView), const Offset(0, -320));
      await tester.pumpAndSettle();
      final collapsedGridTop = tester.getTopLeft(find.byType(GridView)).dy;
      expect(collapsedGridTop, lessThan(initialGridTop));

      // Scroll back up -> secondary chrome reappears.
      await tester.drag(find.byType(GridView), const Offset(0, 320));
      await tester.pumpAndSettle();
      final restoredGridTop = tester.getTopLeft(find.byType(GridView)).dy;
      expect(restoredGridTop, closeTo(initialGridTop, 1.0));
      expect(tester.takeException(), isNull);
    },
  );
}
