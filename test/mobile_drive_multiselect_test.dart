import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/providers/vault_provider.dart';
import 'package:televault/screens/browser_screen.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/widgets/floating_selection_bar.dart';
import 'package:televault/widgets/mobile_selection_bar.dart';

class _FakeIndexDb implements IndexDb {
  _FakeIndexDb(this.entries);

  final List<VaultEntry> entries;

  @override
  Future<List<VaultEntry>> getAll() async => entries;

  @override
  Future<String?> getLastVaultFolder(int chatId) async => '/';

  @override
  Future<void> setLastVaultFolder(int chatId, String path) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<VaultEntry> _sampleFiles() => [
      VaultEntry(
        messageId: 1,
        path: '/at home.mp3',
        size: 1024,
        sha256: 'h1',
        mtime: DateTime.utc(2026, 6, 27),
      ),
      VaultEntry(
        messageId: 2,
        path: '/at school.mp3',
        size: 2048,
        sha256: 'h2',
        mtime: DateTime.utc(2026, 6, 27),
      ),
      VaultEntry(
        messageId: 3,
        path: '/at the park.mp3',
        size: 4096,
        sha256: 'h3',
        mtime: DateTime.utc(2026, 6, 27),
      ),
    ];

Future<(DriveUiProvider, VaultProvider, List<int>)> _pumpBrowser(
  WidgetTester tester, {
  required Size size,
  VaultViewMode viewMode = VaultViewMode.list,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final opened = <int>[];
  final vp = VaultProvider(_FakeIndexDb(_sampleFiles()));
  await vp.refresh();
  final ui = DriveUiProvider()..setViewMode(viewMode);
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
            onOpenFile: (e) => opened.add(e.messageId),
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
  return (ui, vp, opened);
}

void main() {
  testWidgets(
    'mobile tap opens file immediately; long press enters multi-select with MobileSelectionBar',
    (tester) async {
      final (ui, _, opened) = await _pumpBrowser(
        tester,
        size: const Size(390, 844),
      );

      // Normal mode: tap opens file immediately, does not enter selection mode.
      await tester.tap(find.text('at home.mp3'));
      await tester.pumpAndSettle();
      expect(opened, [1]);
      expect(ui.selectedMessageIds, isEmpty);
      expect(find.byType(MobileSelectionBar), findsNothing);
      expect(find.byType(FloatingSelectionBar), findsNothing);

      // Long press enters multi-select mode with top bar + circular indicators.
      await tester.longPress(find.text('at home.mp3'));
      await tester.pumpAndSettle();
      expect(ui.selectedMessageIds, {1});
      expect(find.byType(MobileSelectionBar), findsOneWidget);
      expect(find.byType(FloatingSelectionBar), findsNothing);
      expect(find.text('Đã chọn 1 mục'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsNWidgets(2));

      // In selection mode: tap toggles another file without opening it.
      await tester.tap(find.text('at school.mp3'));
      await tester.pumpAndSettle();
      expect(opened, [1]);
      expect(ui.selectedMessageIds, {1, 2});
      expect(find.text('Đã chọn 2 mục'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(2));
      expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsOneWidget);

      // Select all / deselect all toggle.
      await tester.tap(find.byKey(const ValueKey('mobile-selection-select-all')));
      await tester.pumpAndSettle();
      expect(ui.selectedMessageIds, {1, 2, 3});
      expect(find.text('Đã chọn 3 mục'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mobile-selection-select-all')));
      await tester.pumpAndSettle();
      expect(ui.selectedMessageIds, isEmpty);
      expect(find.byType(MobileSelectionBar), findsNothing);

      // Re-enter and close via X button.
      await tester.longPress(find.text('at the park.mp3'));
      await tester.pumpAndSettle();
      expect(ui.selectedMessageIds, {3});
      await tester.tap(find.byKey(const ValueKey('mobile-selection-close')));
      await tester.pumpAndSettle();
      expect(ui.selectedMessageIds, isEmpty);
      expect(find.byType(MobileSelectionBar), findsNothing);

      // Re-enter and deselect last item by tapping it.
      await tester.longPress(find.text('at the park.mp3'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('at the park.mp3'));
      await tester.pumpAndSettle();
      expect(ui.selectedMessageIds, isEmpty);
      expect(find.byType(MobileSelectionBar), findsNothing);
    },
  );

  testWidgets('mobile grid view supports tap-to-open and long-press multi-select',
      (tester) async {
    final (ui, _, opened) = await _pumpBrowser(
      tester,
      size: const Size(390, 844),
      viewMode: VaultViewMode.grid,
    );

    await tester.tap(find.text('at home.mp3'));
    await tester.pumpAndSettle();
    expect(opened, [1]);
    expect(ui.selectedMessageIds, isEmpty);

    await tester.longPress(find.text('at home.mp3'));
    await tester.pumpAndSettle();
    expect(ui.selectedMessageIds, {1});
    expect(find.byType(MobileSelectionBar), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsNWidgets(2));
  });

  testWidgets(
    'desktop tap selects file with FloatingSelectionBar and does not open on single tap',
    (tester) async {
      final (ui, _, opened) = await _pumpBrowser(
        tester,
        size: const Size(1024, 768),
      );

      await tester.tap(find.text('at home.mp3'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(ui.selectedMessageIds, {1});
      expect(find.byType(FloatingSelectionBar), findsOneWidget);
      expect(find.byType(MobileSelectionBar), findsNothing);
    },
  );
}
