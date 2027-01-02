import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/screens/transfers_screen.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/widgets/drive_top_bar.dart';

void main() {
  testWidgets(
    'DriveTopBar hosts Upload/Download dropdown and BottomSheet filter with zero TabBar at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final session = SessionProvider();
      addTearDown(session.dispose);
      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.vi);
      final driveUi = DriveUiProvider()..setSection(DriveSection.transfers);

      final uploadDone = TransferTask(
        id: 'u-done',
        kind: TransferKind.upload,
        label: 'uploaded_video.mp4',
        run: (_) async {},
      )..status = TransferStatus.done;

      final uploadFail = TransferTask(
        id: 'u-fail',
        kind: TransferKind.upload,
        label: 'failed_backup.zip',
        run: (_) async {},
      )..status = TransferStatus.failed;

      final downloadDone = TransferTask(
        id: 'd-done',
        kind: TransferKind.download,
        label: 'downloaded_doc.pdf',
        run: (_) async {},
      )..status = TransferStatus.done;

      session.queue.tasks.addAll([uploadDone, uploadFail, downloadDone]);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: driveUi),
            ChangeNotifierProvider<SessionProvider>.value(value: session),
          ],
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: const Scaffold(
              body: Column(
                children: [
                  DriveTopBar(showCompactMenuButton: true),
                  Expanded(
                    child: TransfersScreen(
                      showAppBar: false,
                      showHeader: false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // No stacked TabBar (Rule #13)
      expect(find.byType(TabBar), findsNothing);
      expect(
        find.byKey(const ValueKey('header-transfers-section-picker')),
        findsOneWidget,
      );
      expect(find.text('uploaded_video.mp4'), findsOneWidget);
      expect(find.text('failed_backup.zip'), findsOneWidget);
      expect(find.text('downloaded_doc.pdf'), findsNothing);

      // Filter by Failed via BottomSheet (Rule #12)
      await tester.tap(find.byKey(const ValueKey('transfers-filter-btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('transfers-filter-sheet')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('transfers-filter-opt-failed')));
      await tester.pumpAndSettle();
      expect(find.text('uploaded_video.mp4'), findsNothing);
      expect(find.text('failed_backup.zip'), findsOneWidget);

      // Switch to Download via DriveTopBar dropdown
      await tester.tap(
        find.byKey(const ValueKey('header-transfers-section-picker')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfers-section-opt-download')),
      );
      await tester.pumpAndSettle();
      expect(find.text('downloaded_doc.pdf'), findsNothing);

      // Reset filter to All to see download item
      await tester.tap(find.byKey(const ValueKey('transfers-filter-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transfers-filter-opt-all')));
      await tester.pumpAndSettle();
      expect(find.text('downloaded_doc.pdf'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
