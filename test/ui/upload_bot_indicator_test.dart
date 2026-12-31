import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/screens/transfers_screen.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/widgets/transfer_task_tile.dart';

void main() {
  testWidgets(
    'TransferTaskTile shows bot pill, main account pill, and truncates long bot name at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final queue = TransferQueue();
      addTearDown(queue.dispose);
      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);

      final botTask = TransferTask(
        id: 'u1',
        kind: TransferKind.upload,
        label: 'very_long_video_filename_2026.mp4',
        run: (_) async {},
      )
        ..status = TransferStatus.running
        ..uploaderType = 'bot'
        ..uploaderLabel = '@very_long_upload_bot_username_here';

      final accountTask = TransferTask(
        id: 'u2',
        kind: TransferKind.upload,
        label: 'fallback.mp4',
        run: (_) async {},
      )
        ..status = TransferStatus.running
        ..uploaderType = 'account';

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: Column(
                children: [
                  TransferTaskTile(task: botTask, queue: queue, settings: settings),
                  TransferTaskTile(task: accountTask, queue: queue, settings: settings),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('@very_long_upload_bot_username_here'), findsOneWidget);
      expect(find.byIcon(Icons.smart_toy_outlined), findsOneWidget);
      expect(find.text('Main account'), findsOneWidget);
      expect(find.byIcon(Icons.person_outline_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TransfersScreen displays active uploading bots summary strip with counts',
    (tester) async {
      final session = SessionProvider();
      addTearDown(session.dispose);
      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);

      final gate = Completer<void>();
      final u1 = TransferTask(
        id: 'up1',
        kind: TransferKind.upload,
        label: 'a.mp4',
        run: (_) => gate.future,
      )
        ..uploaderType = 'bot'
        ..uploaderLabel = '@bot_a';
      final u2 = TransferTask(
        id: 'up2',
        kind: TransferKind.upload,
        label: 'b.mp4',
        run: (_) => gate.future,
      )
        ..uploaderType = 'bot'
        ..uploaderLabel = '@bot_a';
      final u3 = TransferTask(
        id: 'up3',
        kind: TransferKind.upload,
        label: 'c.mp4',
        run: (_) => gate.future,
      )
        ..uploaderType = 'bot'
        ..uploaderLabel = '@bot_b';

      session.queue.maxConcurrent = 3;
      final f1 = session.queue.add(u1);
      final f2 = session.queue.add(u2);
      final f3 = session.queue.add(u3);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: session),
            ChangeNotifierProvider.value(value: settings),
          ],
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: const TransfersScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Uploading via'), findsOneWidget);
      expect(find.text('@bot_a ×2'), findsOneWidget);
      // Shown once in the active bot summary strip and once on c.mp4's task tile.
      expect(find.text('@bot_b'), findsNWidgets(2));
      expect(tester.takeException(), isNull);

      gate.complete();
      await Future.wait([f1, f2, f3]);
      await tester.pumpAndSettle();
    },
  );
}
