import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/vault_provider.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/utils/trash.dart';
import 'package:televault/widgets/drive_breadcrumb.dart';

import 'helpers/test_db.dart';

Future<void> _pumpBreadcrumb(
  WidgetTester tester, {
  required VaultProvider vp,
  required double width,
}) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AppSettingsProvider()),
        ChangeNotifierProvider<VaultProvider>.value(value: vp),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: const DriveBreadcrumb(),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  late IndexDb db;
  late String dbPath;
  late VaultProvider vp;

  setUp(() async {
    sqfliteFfiInit();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    vp = VaultProvider(db);
  });

  tearDown(() async {
    await db.close();
    await deleteTestDb(dbPath);
  });

  testWidgets('root shows My Drive with Soft Primary active pill and hides back button', (tester) async {
    await vp.goTo('/');
    await _pumpBreadcrumb(tester, vp: vp, width: 360);

    expect(find.text('My Drive'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
    expect(find.byIcon(Icons.cloud_rounded), findsOneWidget);

    final material = tester.widget<Material>(
      find.ancestor(
        of: find.text('My Drive'),
        matching: find.byType(Material),
      ).first,
    );
    expect(material.color, isNot(Colors.transparent));
    final shape = material.shape as RoundedRectangleBorder?;
    expect(shape?.side.color, isNot(Colors.transparent));
  });

  testWidgets('depth 2 shows ghost ancestor, Soft Primary active folder, and working back button', (tester) async {
    await vp.goTo('/Docs/');
    await _pumpBreadcrumb(tester, vp: vp, width: 360);

    expect(find.text('My Drive'), findsOneWidget);
    expect(find.text('Docs'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);

    final ancestorMaterial = tester.widget<Material>(
      find.ancestor(
        of: find.text('My Drive'),
        matching: find.byType(Material),
      ).first,
    );
    expect(ancestorMaterial.color, Colors.transparent);

    final activeMaterial = tester.widget<Material>(
      find.ancestor(
        of: find.text('Docs'),
        matching: find.byType(Material),
      ).first,
    );
    expect(activeMaterial.color, isNot(Colors.transparent));

    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(vp.currentFolder, '/');

    await vp.goTo('/Docs/');
    await tester.pumpAndSettle();
    await tester.tap(find.text('My Drive'));
    await tester.pumpAndSettle();
    expect(vp.currentFolder, '/');
  });

  testWidgets('trash root hides back button and nested trash back stays inside trash', (tester) async {
    await vp.goTo(kTrashFolder);
    await _pumpBreadcrumb(tester, vp: vp, width: 360);

    expect(find.text('Thùng Rác'), findsOneWidget);
    expect(find.byIcon(Icons.delete_rounded), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);

    await vp.goTo('${kTrashFolder}Old/');
    await tester.pumpAndSettle();
    expect(find.text('Old'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(vp.currentFolder, kTrashFolder);
  });

  testWidgets('narrow 360dp depth 3 compacts root to icon-only button with tooltip', (tester) async {
    await vp.goTo('/Manga/One Piece/');
    await _pumpBreadcrumb(tester, vp: vp, width: 360);

    expect(find.text('My Drive'), findsNothing);
    expect(find.byTooltip('My Drive'), findsOneWidget);
    expect(find.text('Manga'), findsOneWidget);
    expect(find.text('One Piece'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow 360dp depth 4 collapses middle segments into popup menu', (tester) async {
    await vp.goTo('/Manga/One Piece/Wano/Chap 1000/');
    await _pumpBreadcrumb(tester, vp: vp, width: 360);

    expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
    expect(find.text('Manga'), findsNothing);
    expect(find.text('One Piece'), findsNothing);
    expect(find.text('Wano'), findsOneWidget);
    expect(find.text('Chap 1000'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Manga'), findsOneWidget);
    expect(find.text('One Piece'), findsOneWidget);

    await tester.tap(find.text('Manga'));
    await tester.pumpAndSettle();
    expect(vp.currentFolder, '/Manga/');
  });

  testWidgets('wide 800dp keeps full My Drive label at depth 3-4 and collapses at depth 5+', (tester) async {
    await vp.goTo('/Manga/One Piece/Wano/');
    await _pumpBreadcrumb(tester, vp: vp, width: 800);

    expect(find.text('My Drive'), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
    expect(find.text('Manga'), findsOneWidget);
    expect(find.text('One Piece'), findsOneWidget);
    expect(find.text('Wano'), findsOneWidget);

    await vp.goTo('/Manga/One Piece/Wano/Act 3/Chap 1000/');
    await tester.pumpAndSettle();
    expect(find.text('My Drive'), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
    expect(find.text('Act 3'), findsOneWidget);
    expect(find.text('Chap 1000'), findsOneWidget);
  });

  testWidgets('very long folder name truncates cleanly with conditional tooltip only when overflowing', (tester) async {
    const shortName = 'Docs';
    await vp.goTo('/$shortName/');
    await _pumpBreadcrumb(tester, vp: vp, width: 360);
    expect(find.byTooltip(shortName), findsNothing);

    const longName =
        'Super Extremely Long Folder Name That Should Definitely Truncate On Small Phones';
    await vp.goTo('/$longName/');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byTooltip(longName), findsOneWidget);
  });

  testWidgets('reusable VaultBreadcrumbBar fires onSelectPath and onGoUp with custom root icon', (tester) async {
    String? selectedPath;
    var wentUp = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: VaultBreadcrumbBar(
              items: const [
                VaultBreadcrumbItem(
                  label: 'Shared Team',
                  path: '/',
                  icon: Icons.folder_shared_outlined,
                  activeIcon: Icons.folder_shared_rounded,
                ),
                VaultBreadcrumbItem(label: 'Assets', path: '/Assets/'),
              ],
              backTooltip: 'Back',
              onGoUp: () => wentUp++,
              onSelectPath: (path) => selectedPath = path,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.folder_shared_outlined), findsOneWidget);
    await tester.tap(find.text('Shared Team'));
    await tester.pumpAndSettle();
    expect(selectedPath, '/');

    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(wentUp, 1);
  });
}
