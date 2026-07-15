import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/widgets/vault_browser_views.dart';

void main() {
  testWidgets('VaultFolderListRow displays name with maxLines: 2 and bottom border', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultFolderListRow(
            name: 'Danh sách truyện dài tập rất dài cần xuống 2 dòng rồi mới chấm ba chấm',
            mtime: DateTime.now(),
            size: 1024 * 1024 * 500,
            onOpen: () {},
          ),
        ),
      ),
    );

    final textFinder = find.text('Danh sách truyện dài tập rất dài cần xuống 2 dòng rồi mới chấm ba chấm');
    expect(textFinder, findsOneWidget);
    final textWidget = tester.widget<Text>(textFinder);
    expect(textWidget.maxLines, 2);
    expect(textWidget.overflow, TextOverflow.ellipsis);

    final containerFinder = find.byType(Container).first;
    final container = tester.widget<Container>(containerFinder);
    final decoration = container.decoration as BoxDecoration;
    expect(decoration.border?.bottom, isNotNull);
  });

  testWidgets('VaultFileListRow displays name with maxLines: 2 and bottom border', (tester) async {
    final entry = VaultEntry(
      messageId: 1,
      path: '/Tập 1 - Cuộc phiêu lưu kỳ thú của các nhân vật truyện tranh.cbz',
      size: 1024 * 1024 * 20,
      sha256: 'abc123',
      mtime: DateTime.now(),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppSettingsProvider()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: VaultFileListRow(
              entry: entry,
              selected: false,
              onTap: () {},
              onDoubleTap: () {},
              onSecondaryTapUp: (_) {},
              onAction: (_) {},
            ),
          ),
        ),
      ),
    );

    final textFinder = find.text('Tập 1 - Cuộc phiêu lưu kỳ thú của các nhân vật truyện tranh.cbz');
    expect(textFinder, findsOneWidget);
    final textWidget = tester.widget<Text>(textFinder);
    expect(textWidget.maxLines, 2);
    expect(textWidget.overflow, TextOverflow.ellipsis);

    final containerFinder = find.byType(Container).first;
    final container = tester.widget<Container>(containerFinder);
    final decoration = container.decoration as BoxDecoration;
    expect(decoration.border?.bottom, isNotNull);
  });
}
