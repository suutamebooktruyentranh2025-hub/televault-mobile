import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/reading_progress.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/utils/file_viewer_kind.dart';
import 'package:televault/utils/video_playback_resume.dart';

void main() {
  group('resolveResumePositionMs', () {
    test('returns saved position when mid-video', () {
      expect(
        resolveResumePositionMs(
          savedPositionMs: 42000,
          savedDurationMs: 120000,
        ),
        42000,
      );
    });

    test('returns 0 when saved position is non-positive', () {
      expect(
        resolveResumePositionMs(savedPositionMs: 0, savedDurationMs: 120000),
        0,
      );
      expect(
        resolveResumePositionMs(savedPositionMs: -500, savedDurationMs: 120000),
        0,
      );
    });

    test('returns 0 when video is within trailing end margin', () {
      expect(
        resolveResumePositionMs(
          savedPositionMs: 117000,
          savedDurationMs: 120000,
        ),
        0,
      );
      expect(
        resolveResumePositionMs(
          savedPositionMs: 120000,
          savedDurationMs: 120000,
        ),
        0,
      );
    });

    test('keeps saved position when saved duration is unknown (0)', () {
      expect(
        resolveResumePositionMs(savedPositionMs: 30000, savedDurationMs: 0),
        30000,
      );
    });
  });

  group('shouldApplyFallbackSeek', () {
    test('triggers when start did not land within tolerance and user has not seeked', () {
      expect(
        shouldApplyFallbackSeek(
          targetResumeMs: 60000,
          currentPositionMs: 500,
          durationMs: 180000,
          userHasSeeked: false,
        ),
        isTrue,
      );
    });

    test('does not trigger when already within tolerance', () {
      expect(
        shouldApplyFallbackSeek(
          targetResumeMs: 60000,
          currentPositionMs: 59000,
          durationMs: 180000,
          userHasSeeked: false,
        ),
        isFalse,
      );
    });

    test('does not trigger after user manually seeks', () {
      expect(
        shouldApplyFallbackSeek(
          targetResumeMs: 60000,
          currentPositionMs: 1000,
          durationMs: 180000,
          userHasSeeked: true,
        ),
        isFalse,
      );
    });

    test('does not trigger when target is near end or duration is 0', () {
      expect(
        shouldApplyFallbackSeek(
          targetResumeMs: 178000,
          currentPositionMs: 500,
          durationMs: 180000,
          userHasSeeked: false,
        ),
        isFalse,
      );
      expect(
        shouldApplyFallbackSeek(
          targetResumeMs: 60000,
          currentPositionMs: 500,
          durationMs: 0,
          userHasSeeked: false,
        ),
        isFalse,
      );
    });
  });

  group('shouldPersistPlaybackPosition', () {
    test('returns false when duration is unknown', () {
      expect(
        shouldPersistPlaybackPosition(
          positionMs: 10000,
          durationMs: 0,
          pendingResumeMs: 0,
          resumeSettled: true,
          userHasSeeked: false,
        ),
        isFalse,
      );
    });

    test('blocks clobbering saved progress with early playback before resume settles', () {
      expect(
        shouldPersistPlaybackPosition(
          positionMs: 0,
          durationMs: 120000,
          pendingResumeMs: 45000,
          resumeSettled: false,
          userHasSeeked: false,
        ),
        isFalse,
      );
      expect(
        shouldPersistPlaybackPosition(
          positionMs: 1499,
          durationMs: 120000,
          pendingResumeMs: 45000,
          resumeSettled: false,
          userHasSeeked: false,
        ),
        isFalse,
      );
      expect(
        shouldPersistPlaybackPosition(
          positionMs: 3000,
          durationMs: 120000,
          pendingResumeMs: 45000,
          resumeSettled: false,
          userHasSeeked: false,
        ),
        isFalse,
      );
      expect(
        shouldPersistPlaybackPosition(
          positionMs: 10000,
          durationMs: 120000,
          pendingResumeMs: 45000,
          resumeSettled: false,
          userHasSeeked: false,
        ),
        isFalse,
      );
      expect(
        shouldPersistPlaybackPosition(
          positionMs: 44500,
          durationMs: 120000,
          pendingResumeMs: 45000,
          resumeSettled: false,
          userHasSeeked: false,
        ),
        isTrue,
      );
    });

    test('allows saving 0 once resume is settled or user explicitly seeked to 0', () {
      expect(
        shouldPersistPlaybackPosition(
          positionMs: 0,
          durationMs: 120000,
          pendingResumeMs: 45000,
          resumeSettled: true,
          userHasSeeked: false,
        ),
        isTrue,
      );
      expect(
        shouldPersistPlaybackPosition(
          positionMs: 0,
          durationMs: 120000,
          pendingResumeMs: 45000,
          resumeSettled: false,
          userHasSeeked: true,
        ),
        isTrue,
      );
    });
  });

  group('computePersistedPositionMs', () {
    test('clamps to [0, durationMs] and snaps near-end / completed to durationMs', () {
      expect(
        computePersistedPositionMs(positionMs: -100, durationMs: 60000),
        0,
      );
      expect(
        computePersistedPositionMs(positionMs: 32500, durationMs: 60000),
        32500,
      );
      expect(
        computePersistedPositionMs(positionMs: 57500, durationMs: 60000),
        60000,
      );
      expect(
        computePersistedPositionMs(
          positionMs: 12000,
          durationMs: 60000,
          completed: true,
        ),
        60000,
      );
      expect(
        computePersistedPositionMs(positionMs: 10000, durationMs: 0),
        0,
      );
    });
  });

  group('shouldRecoverFromUnexpectedReset', () {
    test('recovers when Android VideoOutput.Resize resets position to 0 during startup guard', () {
      expect(
        shouldRecoverFromUnexpectedReset(
          targetResumeMs: 60000,
          currentPositionMs: 0,
          lastPositionMs: 60000,
          durationMs: 240000,
          userHasSeeked: false,
          isCompleted: false,
          withinStartupGuardWindow: true,
        ),
        isTrue,
      );
      expect(
        shouldRecoverFromUnexpectedReset(
          targetResumeMs: 45000,
          currentPositionMs: 320,
          lastPositionMs: 0,
          durationMs: 180000,
          userHasSeeked: false,
          isCompleted: false,
          withinStartupGuardWindow: true,
        ),
        isTrue,
      );
    });

    test('does not trigger outside guard window, after user seek, or on natural EOF loop', () {
      expect(
        shouldRecoverFromUnexpectedReset(
          targetResumeMs: 60000,
          currentPositionMs: 0,
          lastPositionMs: 60000,
          durationMs: 240000,
          userHasSeeked: false,
          isCompleted: false,
          withinStartupGuardWindow: false,
        ),
        isFalse,
      );
      expect(
        shouldRecoverFromUnexpectedReset(
          targetResumeMs: 60000,
          currentPositionMs: 0,
          lastPositionMs: 60000,
          durationMs: 240000,
          userHasSeeked: true,
          isCompleted: false,
          withinStartupGuardWindow: true,
        ),
        isFalse,
      );
      expect(
        shouldRecoverFromUnexpectedReset(
          targetResumeMs: 10000,
          currentPositionMs: 0,
          lastPositionMs: 14500,
          durationMs: 15000,
          userHasSeeked: false,
          isCompleted: false,
          withinStartupGuardWindow: true,
        ),
        isFalse,
      );
    });
  });

  group('isPrematureStreamEnd & isUnexpectedMidStreamLoopReset', () {
    test('detects aborted stream EOF mid-video', () {
      expect(
        isPrematureStreamEnd(lastPositionMs: 42000, durationMs: 180000),
        isTrue,
      );
      expect(
        isUnexpectedMidStreamLoopReset(
          streaming: true,
          currentPositionMs: 0,
          lastPositionMs: 42000,
          durationMs: 180000,
          userHasSeeked: false,
        ),
        isTrue,
      );
    });

    test('ignores genuine EOF, short clips, local files, and manual seek to 0',
        () {
      expect(
        isPrematureStreamEnd(lastPositionMs: 176500, durationMs: 180000),
        isFalse,
      );
      expect(
        isPrematureStreamEnd(lastPositionMs: 2500, durationMs: 4000),
        isFalse,
      );
      expect(
        isUnexpectedMidStreamLoopReset(
          streaming: false,
          currentPositionMs: 0,
          lastPositionMs: 42000,
          durationMs: 180000,
          userHasSeeked: false,
        ),
        isFalse,
      );
      expect(
        isUnexpectedMidStreamLoopReset(
          streaming: true,
          currentPositionMs: 0,
          lastPositionMs: 42000,
          durationMs: 180000,
          userHasSeeked: true,
        ),
        isFalse,
      );
    });
  });

  group('IndexDb reading_progress round-trip', () {
    late Directory tempDir;
    late IndexDb db;

    setUpAll(() {
      sqfliteFfiInit();
    });

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('televault_resume_db_');
      db = await IndexDb.open(
        databaseFactoryFfi,
        p.join(tempDir.path, 'account.db'),
      );
    });

    tearDown(() async {
      await db.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists mid-video position and resets to 0 after completion', () async {
      final mid = ReadingProgress.compute(
        chatId: -1001,
        messageId: 42,
        kind: ViewerKind.video,
        positionInt: computePersistedPositionMs(
          positionMs: 85000,
          durationMs: 180000,
        ),
        totalInt: 180000,
      );
      await db.upsertReadingProgress(mid);

      final loadedMid = await db.getReadingProgress(-1001, 42);
      expect(loadedMid, isNotNull);
      expect(
        resolveResumePositionMs(
          savedPositionMs: loadedMid!.positionInt,
          savedDurationMs: loadedMid.totalInt,
        ),
        85000,
      );

      final done = ReadingProgress.compute(
        chatId: -1001,
        messageId: 42,
        kind: ViewerKind.video,
        positionInt: computePersistedPositionMs(
          positionMs: 10000,
          durationMs: 180000,
          completed: true,
        ),
        totalInt: 180000,
      );
      await db.upsertReadingProgress(done);

      final loadedDone = await db.getReadingProgress(-1001, 42);
      expect(loadedDone, isNotNull);
      expect(loadedDone!.positionInt, 180000);
      expect(loadedDone.progressFraction, 1.0);
      expect(
        resolveResumePositionMs(
          savedPositionMs: loadedDone.positionInt,
          savedDurationMs: loadedDone.totalInt,
        ),
        0,
      );
    });
  });

  group('resolveNextSiblingVideo', () {
    VaultEntry ep(int id) => VaultEntry(
          messageId: id,
          path: '/Shows/ep_$id.mp4',
          size: 1024,
          sha256: '',
          mtime: DateTime.utc(2027, 1, 1),
        );

    final list = [ep(1), ep(2), ep(3)];

    test('returns next video when enabled, not looping, and not last', () {
      final next = resolveNextSiblingVideo(
        siblingVideos: list,
        currentMessageId: 1,
        autoPlayNext: true,
        loopVideo: false,
      );
      expect(next?.messageId, 2);

      final next2 = resolveNextSiblingVideo(
        siblingVideos: list,
        currentMessageId: 2,
        autoPlayNext: true,
        loopVideo: false,
      );
      expect(next2?.messageId, 3);
    });

    test('returns null on last video, when disabled, or when looping', () {
      expect(
        resolveNextSiblingVideo(
          siblingVideos: list,
          currentMessageId: 3,
          autoPlayNext: true,
          loopVideo: false,
        ),
        isNull,
      );
      expect(
        resolveNextSiblingVideo(
          siblingVideos: list,
          currentMessageId: 1,
          autoPlayNext: false,
          loopVideo: false,
        ),
        isNull,
      );
      expect(
        resolveNextSiblingVideo(
          siblingVideos: list,
          currentMessageId: 1,
          autoPlayNext: true,
          loopVideo: true,
        ),
        isNull,
      );
    });

    test('returns null when list has < 2 items or current id is missing', () {
      expect(
        resolveNextSiblingVideo(
          siblingVideos: [ep(1)],
          currentMessageId: 1,
          autoPlayNext: true,
          loopVideo: false,
        ),
        isNull,
      );
      expect(
        resolveNextSiblingVideo(
          siblingVideos: list,
          currentMessageId: 99,
          autoPlayNext: true,
          loopVideo: false,
        ),
        isNull,
      );
    });
  });

  group('shouldEscalateStalledRecovery', () {
    test('escalates when streaming has no error and is completed, buffering, or stuck',
        () {
      expect(
        shouldEscalateStalledRecovery(
          streaming: true,
          hasError: false,
          playing: false,
          buffering: false,
          completed: true,
          currentPositionMs: 42000,
          stalledAtMs: 42000,
        ),
        isTrue,
      );
      expect(
        shouldEscalateStalledRecovery(
          streaming: true,
          hasError: false,
          playing: true,
          buffering: true,
          completed: false,
          currentPositionMs: 42000,
          stalledAtMs: 42000,
        ),
        isTrue,
      );
      expect(
        shouldEscalateStalledRecovery(
          streaming: true,
          hasError: false,
          playing: true,
          buffering: false,
          completed: false,
          currentPositionMs: 42300,
          stalledAtMs: 42000,
        ),
        isTrue,
      );
    });

    test('does not escalate when paused, errored, non-streaming, or progressing',
        () {
      expect(
        shouldEscalateStalledRecovery(
          streaming: false,
          hasError: false,
          playing: true,
          buffering: true,
          completed: false,
          currentPositionMs: 42000,
          stalledAtMs: 42000,
        ),
        isFalse,
      );
      expect(
        shouldEscalateStalledRecovery(
          streaming: true,
          hasError: true,
          playing: true,
          buffering: true,
          completed: false,
          currentPositionMs: 42000,
          stalledAtMs: 42000,
        ),
        isFalse,
      );
      expect(
        shouldEscalateStalledRecovery(
          streaming: true,
          hasError: false,
          playing: false,
          buffering: true,
          completed: false,
          currentPositionMs: 42000,
          stalledAtMs: 42000,
        ),
        isFalse,
      );
      expect(
        shouldEscalateStalledRecovery(
          streaming: true,
          hasError: false,
          playing: true,
          buffering: false,
          completed: false,
          currentPositionMs: 44000,
          stalledAtMs: 42000,
        ),
        isFalse,
      );
    });
  });
}
