import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/widgets/vault_transfer_progress_bar.dart';

void main() {
  late TransferQueue queue;

  setUp(() => queue = TransferQueue());
  tearDown(() => queue.dispose());

  Future<void> mount(WidgetTester tester) async {
    final settings = AppSettingsProvider();
    await settings.setLocale(AppLocale.en);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: CrawlerTheme.dark(),
          home: Scaffold(
            body: VaultTransferProgressBar(queue: queue, onOpen: () {}),
          ),
        ),
      ),
    );
  }

  final bars = find.byType(LinearProgressIndicator);
  double? progress(WidgetTester tester) =>
      tester.widget<LinearProgressIndicator>(bars).value;

  testWidgets(
    'weights running files and uses overall progress during encryption',
    (tester) async {
      final first = Completer<void>();
      final second = Completer<void>();
      late ProgressReporter update;
      final upload = queue.add(
        TransferTask(
          id: 'video',
          kind: TransferKind.upload,
          label: 'private.mp4',
          totalBytes: 300,
          run: (report) {
            update = report;
            report(0.25, bytesDone: 300, bytesTotal: 300);
            return first.future;
          },
        ),
      );
      final other = queue.add(
        TransferTask(
          id: 'photo',
          kind: TransferKind.upload,
          label: 'private.jpg',
          totalBytes: 100,
          run: (report) {
            report(0.75);
            return second.future;
          },
        ),
      );
      await mount(tester);
      expect(progress(tester), 0.375);
      expect(find.textContaining('Upload'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      update(0.55);
      await tester.pump();
      await tester.pump();
      expect(progress(tester), closeTo(0.6, 0.0001));

      first.complete();
      await upload;
      await tester.pumpAndSettle();
      expect(progress(tester), 0.75);
      second.complete();
      await other;
      await tester.pumpAndSettle();
      expect(bars, findsNothing);
    },
  );

  testWidgets(
    'unknown size starts indeterminate and resets without stale updates',
    (tester) async {
      await mount(tester);
      final done = Completer<void>();
      late ProgressReporter update;
      final task = TransferTask(
        id: 'download',
        kind: TransferKind.download,
        label: 'file',
        run: (report) {
          update = report;
          return done.future;
        },
      );
      final job = queue.add(task);
      await tester.pump();
      await tester.pump();
      expect(progress(tester), isNull);
      expect(find.textContaining('Download'), findsOneWidget);
      update(0.4);
      await tester.pumpAndSettle();
      expect(progress(tester), 0.4);
      expect(find.text('40%'), findsOneWidget);
      queue.reset();
      await job;
      await tester.pumpAndSettle();
      update(0.9);
      done.complete();
      await tester.pumpAndSettle();
      expect(bars, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ignores paused, waiting, terminal and batch tasks', (
    tester,
  ) async {
    for (final status in TransferStatus.values) {
      queue.tasks.add(
        TransferTask(
          id: status.name,
          kind: status == TransferStatus.running
              ? TransferKind.batch
              : TransferKind.download,
          label: 'file',
          run: (_) async {},
        )..status = status,
      );
    }
    await mount(tester);
    expect(bars, findsNothing);
    expect(find.byType(VaultTransferProgressBar), findsOneWidget);
    expect(tester.getSize(find.byType(VaultTransferProgressBar)).height, 0);
  });

  testWidgets('shows active bot badge for single and multiple bot uploads', (
    tester,
  ) async {
    final g1 = Completer<void>();
    final g2 = Completer<void>();
    final u1 = TransferTask(
      id: 'up1',
      kind: TransferKind.upload,
      label: 'a.mp4',
      totalBytes: 100,
      run: (_) => g1.future,
    )
      ..uploaderType = 'bot'
      ..uploaderLabel = '@bot_alpha';

    final f1 = queue.add(u1);
    await mount(tester);
    expect(find.text('@bot_alpha'), findsOneWidget);
    expect(find.byIcon(Icons.smart_toy_outlined), findsOneWidget);

    final u2 = TransferTask(
      id: 'up2',
      kind: TransferKind.upload,
      label: 'b.mp4',
      totalBytes: 100,
      run: (_) => g2.future,
    )
      ..uploaderType = 'bot'
      ..uploaderLabel = '@bot_beta';
    final f2 = queue.add(u2);
    await tester.pumpAndSettle();
    expect(find.text('@bot_alpha +1'), findsOneWidget);
    expect(tester.takeException(), isNull);

    g1.complete();
    g2.complete();
    await Future.wait([f1, f2]);
    await tester.pumpAndSettle();
  });

  testWidgets('does not show bot icon pill for main account upload', (
    tester,
  ) async {
    final gate = Completer<void>();
    final u = TransferTask(
      id: 'up-main',
      kind: TransferKind.upload,
      label: 'c.mp4',
      totalBytes: 100,
      run: (_) => gate.future,
    )..uploaderType = 'account';
    final fut = queue.add(u);
    await mount(tester);
    expect(find.byIcon(Icons.smart_toy_outlined), findsNothing);
    gate.complete();
    await fut;
    await tester.pumpAndSettle();
  });

  testWidgets('does not overflow at 320px when upload and download run together', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final gate = Completer<void>();
    final up = TransferTask(
      id: 'up-narrow',
      kind: TransferKind.upload,
      label: 'a.mp4',
      totalBytes: 100,
      run: (_) => gate.future,
    )
      ..uploaderType = 'bot'
      ..uploaderLabel = '@very_long_bot_username';
    final dl = TransferTask(
      id: 'dl-narrow',
      kind: TransferKind.download,
      label: 'b.mp4',
      totalBytes: 100,
      run: (_) => gate.future,
    );
    final f1 = queue.add(up);
    final f2 = queue.add(dl);
    await mount(tester);
    await tester.pump();
    expect(tester.takeException(), isNull);
    gate.complete();
    await Future.wait([f1, f2]);
    await tester.pumpAndSettle();
  });
}
