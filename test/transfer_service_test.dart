import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/transfer_service.dart';

void main() {
  group('TransferQueue (logic thuần)', () {
    test('cancel releases a slot, ignores late progress and never retries', () async {
      final q = TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero);
      addTearDown(q.dispose);
      final gate = Completer<void>();
      var attempts = 0;
      final task = TransferTask(
        id: 'a', kind: TransferKind.upload, label: 'a',
        run: (report) async {
          attempts++;
          report(.25);
          await gate.future;
          report(1);
          throw Exception('late');
        },
      );
      final first = q.add(task);
      final next = q.add(TransferTask(
        id: 'b', kind: TransferKind.download, label: 'b', run: (_) async {},
      ));
      q.cancel(task.id);
      expect(task.status, TransferStatus.cancelled);
      await Future.wait([first, next]).timeout(const Duration(seconds: 1));
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(task.lastProgress, .25);
      expect(task.status, TransferStatus.cancelled);
      expect(attempts, 1);
      expect(q.tasks.last.status, TransferStatus.done);
    });

    test('cancelKind stops retry delay, waiting and restored tasks of one kind', () async {
      final q = TransferQueue(maxConcurrent: 1, baseBackoff: const Duration(hours: 1));
      addTearDown(q.dispose);
      final running = q.add(TransferTask(
        id: 'a', kind: TransferKind.upload, label: 'a',
        run: (_) async => throw Exception('retry'),
      ));
      final waiting = q.add(TransferTask(
        id: 'b', kind: TransferKind.upload, label: 'b', run: (_) async => fail('ran'),
      ));
      q.restorePaused(TransferTask(
        id: 'c', kind: TransferKind.upload, label: 'c', run: (_) async => fail('ran'),
      ));
      await Future<void>.delayed(Duration.zero);
      q.pauseKind(TransferKind.upload);
      q.cancelKind(TransferKind.upload);
      expect(q.tasks.map((t) => t.status), everyElement(TransferStatus.cancelled));
      expect(q.isKindPaused(TransferKind.upload), isFalse);
      await Future.wait([running, waiting]).timeout(const Duration(seconds: 1));
    });

    test('runs at most maxConcurrent tasks', () async {
      var running = 0, peak = 0;
      final q = TransferQueue(maxConcurrent: 2);
      final done = <Future<void>>[];
      for (var i = 0; i < 5; i++) {
        done.add(q.add(TransferTask(
          id: 't$i', kind: TransferKind.upload, label: 'f$i',
          run: (_) async {
            running++;
            peak = peak > running ? peak : running;
            await Future<void>.delayed(const Duration(milliseconds: 20));
            running--;
          },
        )));
      }
      await Future.wait(done);
      expect(peak, 2);
    });

    test('retries 3 times with backoff then marks failed', () async {
      var attempts = 0;
      final q = TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero);
      final task = TransferTask(
        id: 'x', kind: TransferKind.download, label: 'f',
        run: (_) async { attempts++; throw Exception('net'); },
      );
      await q.add(task);
      expect(attempts, 3);
      expect(task.status, TransferStatus.failed);
    });

    test('cancelled task does not run', () async {
      final q = TransferQueue(maxConcurrent: 1);
      var ran = false;
      final slow = q.add(TransferTask(id: 's', kind: TransferKind.upload, label: 's',
          run: (_) => Future<void>.delayed(const Duration(milliseconds: 50))));
      final t = TransferTask(id: 'c', kind: TransferKind.upload, label: 'c',
          run: (_) async { ran = true; });
      final fut = q.add(t);
      q.cancel('c');
      await Future.wait([slow, fut]);
      expect(ran, isFalse);
      expect(t.status, TransferStatus.cancelled);
    });

    test('progress reported through task', () async {
      final q = TransferQueue(maxConcurrent: 1);
      final t = TransferTask(id: 'p', kind: TransferKind.upload, label: 'p',
          run: (report) async { report(0.5); report(1.0); });
      final seen = <double>[];
      t.progress.listen(seen.add);
      await q.add(t);
      await Future<void>.delayed(Duration.zero);
      expect(seen, [0.5, 1.0]);
    });
    test('clearFinished removes done cancelled failed tasks', () async {
      final q = TransferQueue(maxConcurrent: 1);
      final t1 = TransferTask(id: '1', kind: TransferKind.upload, label: 'a', run: (_) async {});
      final t2 = TransferTask(id: '2', kind: TransferKind.upload, label: 'b', run: (_) async { throw Exception('x'); });
      await q.add(t1);
      await q.add(t2);
      expect(t1.status, TransferStatus.done);
      expect(t2.status, TransferStatus.failed);
      q.clearFinished();
      expect(q.tasks, isEmpty);
    });

    test('startTask resumes paused task', () async {
      final q = TransferQueue(maxConcurrent: 1);
      var ran = false;
      final t = TransferTask(
        id: 'p',
        kind: TransferKind.upload,
        label: 'p',
        run: (_) async { ran = true; },
      );
      q.restorePaused(t);
      expect(t.status, TransferStatus.paused);
      await q.startTask(t);
      expect(ran, isTrue);
      expect(t.status, TransferStatus.done);
    });

    test('per-task onStatusChange isolates multiple owners sharing one queue', () async {
      final q = TransferQueue(maxConcurrent: 2);
      final statusesA = <TransferStatus>[];
      final statusesB = <TransferStatus>[];
      final tA = TransferTask(
        id: 'a',
        kind: TransferKind.download,
        label: 'a',
        onStatusChange: (t) => statusesA.add(t.status),
        run: (_) async {},
      );
      final tB = TransferTask(
        id: 'b',
        kind: TransferKind.download,
        label: 'b',
        onStatusChange: (t) => statusesB.add(t.status),
        run: (_) async {},
      );
      await Future.wait([q.add(tA), q.add(tB)]);
      expect(statusesA, containsAllInOrder([TransferStatus.queued, TransferStatus.running, TransferStatus.done]));
      expect(statusesB, containsAllInOrder([TransferStatus.queued, TransferStatus.running, TransferStatus.done]));
      expect(statusesA.length, 3);
      expect(statusesB.length, 3);
    });

    test('hasActiveTasks reflects queued/running state and removeTask unblocks queued task', () async {
      final q = TransferQueue(maxConcurrent: 1);
      expect(q.hasActiveTasks, isFalse);

      var ranSecond = false;
      final blocker = q.add(TransferTask(
        id: 'first',
        kind: TransferKind.upload,
        label: 'first',
        run: (_) => Future<void>.delayed(const Duration(milliseconds: 40)),
      ));
      expect(q.hasActiveTasks, isTrue);

      final secondFut = q.add(TransferTask(
        id: 'second',
        kind: TransferKind.upload,
        label: 'second',
        run: (_) async { ranSecond = true; },
      ));
      q.removeTask('second');

      await Future.wait([blocker, secondFut]);
      expect(ranSecond, isFalse);
      expect(q.hasActiveTasks, isFalse);
    });

    test('reset cancels pending tasks, drops stale completions, and stays reusable', () async {
      final q = TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero);
      var callbackCalls = 0;
      final t1 = TransferTask(
        id: 'old1',
        kind: TransferKind.upload,
        label: 'old1',
        onStatusChange: (_) => callbackCalls++,
        run: (_) => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      final t2 = TransferTask(
        id: 'old2',
        kind: TransferKind.upload,
        label: 'old2',
        onStatusChange: (_) => callbackCalls++,
        run: (_) async {},
      );
      final f1 = q.add(t1);
      final f2 = q.add(t2);
      q.reset();

      await Future.wait([f1, f2]);
      expect(q.tasks, isEmpty);
      expect(q.hasActiveTasks, isFalse);
      final callsAtReset = callbackCalls;
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(callbackCalls, callsAtReset);

      var ranFresh = false;
      await q.add(TransferTask(
        id: 'fresh',
        kind: TransferKind.upload,
        label: 'fresh',
        run: (_) async { ranFresh = true; },
      ));
      expect(ranFresh, isTrue);
      q.dispose();
    });

    test('pauseKind/resumeKind/cancelKind isolate upload and download directions', () async {
      final q = TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero);
      final gate = Completer<void>();
      final order = <String>[];

      final t1 = TransferTask(
        id: 'blocker',
        kind: TransferKind.download,
        label: 'blocker',
        run: (_) async {
          order.add('blocker');
          await gate.future;
        },
      );
      final up1 = TransferTask(
        id: 'up1',
        kind: TransferKind.upload,
        label: 'up1',
        run: (_) async { order.add('up1'); },
      );
      final dl1 = TransferTask(
        id: 'dl1',
        kind: TransferKind.download,
        label: 'dl1',
        run: (_) async { order.add('dl1'); },
      );

      final f1 = q.add(t1);
      final fUp = q.add(up1);
      final fDl = q.add(dl1);

      q.pauseKind(TransferKind.upload);
      expect(q.isKindPaused(TransferKind.upload), isTrue);
      expect(up1.status, TransferStatus.paused);

      gate.complete();
      await Future.wait([f1, fDl]);
      expect(order, ['blocker', 'dl1']);
      expect(up1.status, TransferStatus.paused);

      q.resumeKind(TransferKind.upload);
      await fUp;
      expect(up1.status, TransferStatus.done);
      expect(order, ['blocker', 'dl1', 'up1']);

      // Test cancelKind on queued download only
      final gate2 = Completer<void>();
      final blocker2 = TransferTask(
        id: 'b2',
        kind: TransferKind.upload,
        label: 'b2',
        run: (_) => gate2.future,
      );
      final dlCancel = TransferTask(
        id: 'dlC',
        kind: TransferKind.download,
        label: 'dlC',
        run: (_) async { fail('should be cancelled'); },
      );
      final fB2 = q.add(blocker2);
      final fDlC = q.add(dlCancel);
      q.cancelKind(TransferKind.download);
      await fDlC;
      expect(dlCancel.status, TransferStatus.cancelled);
      gate2.complete();
      await fB2;
      expect(blocker2.status, TransferStatus.done);
      q.dispose();
    });

    test('FloodWait <= 60s retries cleanly; > 60s pauses direction once and sets cooldown', () async {
      final qShort = TransferQueue(
        maxConcurrent: 1,
        baseBackoff: Duration.zero,
        floodDelayOverride: (_) => Duration.zero,
      );
      var attempts = 0;
      await qShort.add(TransferTask(
        id: 'fw-short',
        kind: TransferKind.upload,
        label: 'fw-short',
        run: (_) async {
          attempts++;
          if (attempts == 1) throw Exception('FLOOD_WAIT_5');
        },
      ));
      expect(attempts, 2);
      // After zero-duration override delay expires, cooldown clears automatically.
      expect(qShort.floodWaitRemaining, isNull);
      qShort.dispose();

      final qLong = TransferQueue(
        maxConcurrent: 1,
        baseBackoff: Duration.zero,
      );
      final longTask = TransferTask(
        id: 'fw-long',
        kind: TransferKind.upload,
        label: 'fw-long',
        run: (_) async { throw Exception('FLOOD_WAIT_120'); },
      );
      await qLong.add(longTask);
      expect(longTask.status, TransferStatus.paused);
      expect(qLong.isKindPaused(TransferKind.upload), isTrue);
      expect(qLong.floodWaitRemaining, isNotNull);
      qLong.dispose();
    });

    test('startTask reuses waiting completer for paused task, cancelKind clears paused flag, removeTask marks paused cancelled', () async {
      final q = TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero);
      final gate = Completer<void>();
      final blocker = TransferTask(
        id: 'blk',
        kind: TransferKind.download,
        label: 'blk',
        run: (_) => gate.future,
      );
      final pausedUp = TransferTask(
        id: 'p-up',
        kind: TransferKind.upload,
        label: 'p-up',
        run: (_) async {},
      );
      final fBlk = q.add(blocker);
      final fOrig = q.add(pausedUp);
      q.pauseKind(TransferKind.upload);
      expect(pausedUp.status, TransferStatus.paused);

      // Calling startTask on an already-waiting paused task must not duplicate it.
      final fDup = q.startTask(pausedUp);
      expect(identical(fOrig, fDup), isTrue);

      gate.complete();
      await Future.wait([fBlk, fOrig]);
      expect(pausedUp.status, TransferStatus.done);

      // cancelKind clears _pausedKinds when nothing is running in that direction.
      final gate2 = Completer<void>();
      final blocker2 = TransferTask(
        id: 'blk2',
        kind: TransferKind.upload,
        label: 'blk2',
        run: (_) => gate2.future,
      );
      final pDl = TransferTask(
        id: 'p-dl',
        kind: TransferKind.download,
        label: 'p-dl',
        run: (_) async {},
      );
      final fBlk2 = q.add(blocker2);
      final fPDl = q.add(pDl);
      q.pauseKind(TransferKind.download);
      q.cancelKind(TransferKind.download);
      await fPDl;
      expect(q.isKindPaused(TransferKind.download), isFalse);

      // removeTask marks direction-paused waiting task as cancelled.
      final pDl2 = TransferTask(
        id: 'p-dl2',
        kind: TransferKind.download,
        label: 'p-dl2',
        run: (_) async {},
      );
      final fPDl2 = q.add(pDl2);
      q.pauseKind(TransferKind.download);
      q.removeTask('p-dl2');
      await fPDl2;
      expect(pDl2.status, TransferStatus.cancelled);

      gate2.complete();
      await fBlk2;
      q.dispose();
    });

    test('independentDirections allows downloads to run while uploads occupy all upload slots', () async {
      final q = TransferQueue(maxConcurrent: 2, independentDirections: true);
      addTearDown(q.dispose);
      final gate = Completer<void>();
      final u1 = q.add(TransferTask(
        id: 'u1',
        kind: TransferKind.upload,
        label: 'u1',
        run: (_) => gate.future,
      ));
      final u2 = q.add(TransferTask(
        id: 'u2',
        kind: TransferKind.upload,
        label: 'u2',
        run: (_) => gate.future,
      ));
      var downloadDone = false;
      final d1 = q.add(TransferTask(
        id: 'd1',
        kind: TransferKind.download,
        label: 'd1',
        run: (_) async {
          downloadDone = true;
        },
      ));
      await d1.timeout(const Duration(seconds: 1));
      expect(downloadDone, isTrue);
      gate.complete();
      await Future.wait([u1, u2]).timeout(const Duration(seconds: 1));
    });

    test('independentDirections enforces maxConcurrent per direction', () async {
      final q = TransferQueue(maxConcurrent: 2, independentDirections: true);
      addTearDown(q.dispose);
      var upRun = 0, upPeak = 0;
      var dlRun = 0, dlPeak = 0;
      var allRun = 0, allPeak = 0;
      final futures = <Future<void>>[];
      for (var i = 0; i < 4; i++) {
        futures.add(q.add(TransferTask(
          id: 'u$i',
          kind: TransferKind.upload,
          label: 'u$i',
          run: (_) async {
            upRun++;
            allRun++;
            if (upRun > upPeak) upPeak = upRun;
            if (allRun > allPeak) allPeak = allRun;
            await Future<void>.delayed(const Duration(milliseconds: 30));
            upRun--;
            allRun--;
          },
        )));
        futures.add(q.add(TransferTask(
          id: 'd$i',
          kind: TransferKind.download,
          label: 'd$i',
          run: (_) async {
            dlRun++;
            allRun++;
            if (dlRun > dlPeak) dlPeak = dlRun;
            if (allRun > allPeak) allPeak = allRun;
            await Future<void>.delayed(const Duration(milliseconds: 30));
            dlRun--;
            allRun--;
          },
        )));
      }
      await Future.wait(futures);
      expect(upPeak, 2);
      expect(dlPeak, 2);
      expect(allPeak, 4);
    });

    test('progress tracker resets speed to zero after stall without advancing bytes', () async {
      final q = TransferQueue(maxConcurrent: 1);
      addTearDown(q.dispose);
      final task = TransferTask(
        id: 'stall-speed',
        kind: TransferKind.download,
        label: 'stall-speed',
        totalBytes: 1000,
        run: (report) async {
          report(0.0, bytesDone: 0, bytesTotal: 1000);
          await Future<void>.delayed(const Duration(milliseconds: 280));
          report(0.5, bytesDone: 500, bytesTotal: 1000);
          await Future<void>.delayed(const Duration(milliseconds: 3050));
          report(0.5, bytesDone: 500, bytesTotal: 1000);
        },
      );
      final speeds = <double>[];
      task.stats.listen((s) => speeds.add(s.bytesPerSecond));
      await q.add(task);
      expect(speeds.any((v) => v > 0), isTrue);
      expect(speeds.last, 0);
    });

    test('queue aggregate speed returns zero when a running task is silent for >= 3s', () async {
      final q = TransferQueue(maxConcurrent: 1);
      addTearDown(q.dispose);
      final gate = Completer<void>();
      final task = TransferTask(
        id: 'silent',
        kind: TransferKind.download,
        label: 'silent',
        totalBytes: 1000,
        run: (report) async {
          report(0.0, bytesDone: 0, bytesTotal: 1000);
          await Future<void>.delayed(const Duration(milliseconds: 280));
          report(0.5, bytesDone: 500, bytesTotal: 1000);
          await gate.future;
        },
      );
      final done = q.add(task);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(q.downloadBytesPerSecond, greaterThan(0));
      task.lastProgressAt = DateTime.now().subtract(const Duration(seconds: 4));
      expect(q.downloadBytesPerSecond, 0);
      gate.complete();
      await done;
    });
  });
}
