import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/video_overlay_controller.dart';

ActiveVideoSession _session({
  required String id,
  int messageId = 1,
  bool encrypted = false,
  int? lockEpoch,
  Future<void> Function()? onDisposeAsync,
  void Function()? onClosed,
}) {
  return ActiveVideoSession(
    sessionId: id,
    chatId: -1001,
    entry: VaultEntry(
      messageId: messageId,
      path: encrypted ? '/Movies/clip_$id.mp4.tvenc' : '/Movies/clip_$id.mp4',
      size: 1024,
      sha256: '',
      mtime: DateTime.utc(2027, 1, 1),
      enc: encrypted ? const VaultEncryptionMeta(origExt: 'mp4') : null,
    ),
    mediaUri: 'file:///tmp/clip_$id.mp4',
    displayTitle: 'Clip $id',
    unlockedAtLockEpoch: lockEpoch,
    onDisposeAsync: onDisposeAsync,
    onClosed: onClosed,
  );
}

void main() {
  group('VideoOverlayController', () {
    test('transitions expanded -> fullscreen -> expanded -> mini via handleBack',
        () {
      final controller = VideoOverlayController();
      expect(controller.hasActiveSession, isFalse);
      expect(controller.capturesBack, isFalse);
      expect(controller.handleBack(), isFalse);

      controller.open(_session(id: 'a'));
      expect(controller.hasActiveSession, isTrue);
      expect(controller.mode, VideoPresentationMode.expanded);
      expect(controller.capturesBack, isTrue);

      controller.enterFullscreen();
      expect(controller.mode, VideoPresentationMode.fullscreen);
      expect(controller.capturesBack, isTrue);

      expect(controller.handleBack(), isTrue);
      expect(controller.mode, VideoPresentationMode.expanded);

      expect(controller.handleBack(), isTrue);
      expect(controller.mode, VideoPresentationMode.mini);
      expect(controller.capturesBack, isFalse);

      expect(controller.handleBack(), isFalse);
      expect(controller.hasActiveSession, isTrue);

      controller.expand();
      expect(controller.mode, VideoPresentationMode.expanded);
    });

    test('opening a new session disposes the previous session once', () async {
      final controller = VideoOverlayController();
      var disposedA = 0;
      var closedA = 0;

      controller.open(
        _session(
          id: 'a',
          onDisposeAsync: () async {
            disposedA++;
          },
          onClosed: () => closedA++,
        ),
      );
      controller.open(_session(id: 'b', messageId: 2));
      await Future<void>.delayed(Duration.zero);

      expect(controller.activeSession?.sessionId, 'b');
      expect(disposedA, 1);
      expect(closedA, 1);

      await controller.close();
      expect(controller.hasActiveSession, isFalse);
      expect(disposedA, 1);
    });

    test('handleVaultLockEpoch closes encrypted session on epoch change only',
        () async {
      final controller = VideoOverlayController();
      var closedPlain = 0;
      var closedEnc = 0;

      controller.open(
        _session(
          id: 'plain',
          encrypted: false,
          lockEpoch: 1,
          onClosed: () => closedPlain++,
        ),
      );
      controller.handleVaultLockEpoch(2);
      await Future<void>.delayed(Duration.zero);
      expect(controller.hasActiveSession, isTrue);
      expect(closedPlain, 0);

      controller.open(
        _session(
          id: 'enc',
          messageId: 2,
          encrypted: true,
          lockEpoch: 2,
          onClosed: () => closedEnc++,
        ),
      );
      // Same epoch keeps session alive.
      controller.handleVaultLockEpoch(2);
      await Future<void>.delayed(Duration.zero);
      expect(controller.hasActiveSession, isTrue);
      expect(closedEnc, 0);

      // Epoch change closes encrypted session immediately.
      controller.handleVaultLockEpoch(3);
      await Future<void>.delayed(Duration.zero);
      expect(controller.hasActiveSession, isFalse);
      expect(closedEnc, 1);
    });
  });

  group('handleStreamRecoveryAction', () {
    test('download closes overlay, enqueues download, and opens transfers in order',
        () async {
      final calls = <String>[];
      await handleStreamRecoveryAction(
        action: StreamRecovery.download,
        closeOverlay: () async => calls.add('close'),
        onRetry: () async => calls.add('retry'),
        onEnqueueDownload: () async => calls.add('enqueue'),
        onOpenTransfers: () => calls.add('transfers'),
      );

      expect(calls, ['close', 'enqueue', 'transfers']);
    });

    test('retry closes overlay and retries without enqueueing or opening transfers',
        () async {
      final calls = <String>[];
      await handleStreamRecoveryAction(
        action: StreamRecovery.retry,
        closeOverlay: () async => calls.add('close'),
        onRetry: () async => calls.add('retry'),
        onEnqueueDownload: () async => calls.add('enqueue'),
        onOpenTransfers: () => calls.add('transfers'),
      );

      expect(calls, ['close', 'retry']);
    });
  });
}
