import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/widgets/floating_selection_bar.dart';

void main() {
  group('FloatingSelectionBar Tests', () {
    testWidgets('renders count and action buttons in normal mode', (tester) async {
      final settings = AppSettingsProvider();
      var cleared = false;
      var downloaded = false;

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: FloatingSelectionBar(
                count: 3,
                inTrash: false,
                onClear: () => cleared = true,
                onDownload: () => downloaded = true,
                onMove: () {},
                onTrash: () {},
              ),
            ),
          ),
        ),
      );

      expect(find.text(settings.labels['selection_count']!.replaceAll('{count}', '3')), findsOneWidget);
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
      expect(find.byIcon(Icons.drive_file_move_rounded), findsOneWidget);
      expect(find.byIcon(Icons.delete_rounded), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close_rounded));
      expect(cleared, isTrue);

      await tester.tap(find.byIcon(Icons.download_rounded));
      expect(downloaded, isTrue);
    });

    testWidgets('renders restore and delete_forever buttons in trash mode', (tester) async {
      final settings = AppSettingsProvider();
      var restored = false;
      var deleteForever = false;

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: FloatingSelectionBar(
                count: 2,
                inTrash: true,
                onClear: () {},
                onRestore: () => restored = true,
                onDeleteForever: () => deleteForever = true,
              ),
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.restore_from_trash_rounded), findsOneWidget);
      expect(find.byIcon(Icons.delete_forever_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.restore_from_trash_rounded));
      expect(restored, isTrue);

      await tester.tap(find.byIcon(Icons.delete_forever_rounded));
      expect(deleteForever, isTrue);
    });
  });
}
