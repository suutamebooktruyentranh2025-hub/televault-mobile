import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/widgets/vault_folder_picker.dart';

import 'helpers/test_db.dart';

void main() {
  group('folder move picker helpers', () {
    test('excludes source folder and descendants from list', () {
      expect(isExcludedMoveDestination('/manga/', '/manga/'), isTrue);
      expect(isExcludedMoveDestination('/manga/a/', '/manga/'), isTrue);
      expect(isExcludedMoveDestination('/archive/', '/manga/'), isFalse);
    });

    test('canMoveFolderTo blocks same path and moving into self', () {
      expect(canMoveFolderTo('/', '/archive/manga/'), isTrue);
      expect(canMoveFolderTo('/dest/', '/archive/manga/'), isTrue);
      expect(canMoveFolderTo('/archive/', '/archive/manga/'), isFalse);
      expect(canMoveFolderTo('/manga/', '/manga/'), isFalse);
      expect(canMoveFolderTo('/manga/sub/', '/manga/'), isFalse);
      expect(canMoveFolderTo('/archive/', '/archive/'), isFalse);
    });
  });

  group('VaultFolderPickerDialog mobile UI', () {
    late IndexDb db;
    late String dbPath;

    setUp(() async {
      sqfliteFfiInit();
      dbPath = nextTestDbPath();
      db = await IndexDb.open(databaseFactoryFfiNoIsolate, dbPath);
    });

    tearDown(() async {
      await db.close();
      await deleteTestDb(dbPath);
    });

    Future<String?> openPicker(
      WidgetTester tester, {
      String initial = '/',
      String? excludeFolder,
      Size viewport = const Size(360, 640),
    }) async {
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? picked;
      final settings = AppSettingsProvider();
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () async {
                    picked = await pickVaultFolder(
                      ctx,
                      db: db,
                      initial: initial,
                      excludeFolder: excludeFolder,
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      return picked;
    }

    testWidgets('renders My Drive on a single line and pins move CTA on 360px screen',
        (tester) async {
      const longFolder = 'Sinh Viên Khoa Lịch Sử Xuyên Thành Phế Vật Ở Rể';
      await db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/$longFolder/'));

      await openPicker(tester);
      expect(tester.takeException(), isNull);

      final myDriveFinder = find.text('My Drive');
      expect(myDriveFinder, findsOneWidget);
      expect(tester.getSize(myDriveFinder).height, lessThan(36));

      final moveBtnFinder = find.widgetWithText(FilledButton, 'Di chuyển vào đây');
      expect(moveBtnFinder, findsOneWidget);
      final moveBtn = tester.widget<FilledButton>(moveBtnFinder);
      expect(moveBtn.onPressed, isNotNull);

      // Action button should be pinned in AlertDialog.actions, not inside ListView.
      expect(
        find.descendant(of: find.byType(ListView), matching: moveBtnFinder),
        findsNothing,
      );
    });

    testWidgets('navigates into subfolder and returns selected path', (tester) async {
      const longFolder = 'Sinh Viên Khoa Lịch Sử Xuyên Thành Phế Vật Ở Rể';
      await db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/$longFolder/'));

      String? picked;
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () async {
                    picked = await pickVaultFolder(ctx, db: db, initial: '/');
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text(longFolder));
      await tester.pumpAndSettle();

      expect(find.text('Thư mục trống'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Di chuyển vào đây'));
      await tester.pumpAndSettle();

      expect(picked, '/$longFolder/');
    });

    testWidgets('shows empty root message when no subfolders exist', (tester) async {
      await openPicker(tester);
      expect(
        find.text('Chưa có thư mục con — vẫn chọn được Kho (/)'),
        findsOneWidget,
      );
    });

    testWidgets('disables move CTA when current folder is invalid destination',
        (tester) async {
      await db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/archive/'));
      await openPicker(tester, initial: '/', excludeFolder: '/archive/');

      final moveBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Di chuyển vào đây'),
      );
      expect(moveBtn.onPressed, isNull);
    });
  });
}
