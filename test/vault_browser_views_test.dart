import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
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

  testWidgets('VaultCompactSortBar sheet exposes ascending and descending buttons', (tester) async {
    SortDirection? lastDir;
    VaultSortField? lastField;
    final labels = {
      'col_name': 'Tên',
      'col_mtime': 'Sửa đổi',
      'col_size': 'Kích thước',
      'items_count': '{count} mục',
      'sort_sheet_title': 'Sắp xếp theo',
      'sort_direction_asc': 'Tăng dần',
      'sort_direction_desc': 'Giảm dần',
    };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultCompactSortBar(
            totalCount: 5,
            sortField: VaultSortField.name,
            sortDirection: SortDirection.ascending,
            onSort: (f) => lastField = f,
            onSortDirection: (d) => lastDir = d,
            labels: labels,
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('vault-sort-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('sort-dir-asc')), findsOneWidget);
    expect(find.byKey(const ValueKey('sort-dir-desc')), findsOneWidget);
    expect(find.text('Tăng dần'), findsOneWidget);
    expect(find.text('Giảm dần'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('sort-dir-desc')));
    await tester.pumpAndSettle();
    expect(lastDir, SortDirection.descending);
    expect(lastField, isNull);

    // Fallback when onSortDirection is omitted toggles via onSort(sortField)
    VaultSortField? fallbackField;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultCompactSortBar(
            totalCount: 5,
            sortField: VaultSortField.size,
            sortDirection: SortDirection.ascending,
            onSort: (f) => fallbackField = f,
            labels: labels,
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('vault-sort-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sort-dir-desc')));
    await tester.pumpAndSettle();
    expect(fallbackField, VaultSortField.size);
  });
}
