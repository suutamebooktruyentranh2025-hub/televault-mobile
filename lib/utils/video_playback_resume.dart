import '../models/vault_entry.dart';

const int kVideoResumeEndMarginMs = 3000;
const int kVideoResumeSeekToleranceMs = 1500;
const int kVideoResumeMinToastMs = 5000;
const int kVideoPrematureEofMarginMs = 5000;

/// Resolves the initial resume position in milliseconds from a saved record.
///
/// Returns `0` when there is no positive saved position or when the saved
/// position is already within [endMarginMs] of [savedDurationMs].
int resolveResumePositionMs({
  required int savedPositionMs,
  required int savedDurationMs,
  int endMarginMs = kVideoResumeEndMarginMs,
}) {
  if (savedPositionMs <= 0) return 0;
  if (savedDurationMs > 0 && savedPositionMs >= savedDurationMs - endMarginMs) {
    return 0;
  }
  return savedPositionMs;
}

/// Returns true when a one-shot fallback `player.seek(...)` should be issued
/// because `Media(start:)` did not land close enough to [targetResumeMs].
bool shouldApplyFallbackSeek({
  required int targetResumeMs,
  required int currentPositionMs,
  required int durationMs,
  required bool userHasSeeked,
  int endMarginMs = kVideoResumeEndMarginMs,
  int toleranceMs = kVideoResumeSeekToleranceMs,
}) {
  if (targetResumeMs <= 0 || userHasSeeked || durationMs <= 0) return false;
  if (targetResumeMs >= durationMs - endMarginMs) return false;
  return (currentPositionMs - targetResumeMs).abs() > toleranceMs;
}

/// Guards against clobbering a valid saved resume position while buffering or
/// resume seeking is still pending.
bool shouldPersistPlaybackPosition({
  required int positionMs,
  required int durationMs,
  required int pendingResumeMs,
  required bool resumeSettled,
  required bool userHasSeeked,
  int clobberThresholdMs = kVideoResumeSeekToleranceMs,
}) {
  if (durationMs <= 0) return false;
  if (pendingResumeMs > 0 && !resumeSettled && !userHasSeeked) {
    return (positionMs - pendingResumeMs).abs() <= clobberThresholdMs;
  }
  return true;
}

/// Clamps [positionMs] to `[0, durationMs]` and snaps completed or near-end
/// positions to [durationMs] so the next open starts cleanly from the beginning.
int computePersistedPositionMs({
  required int positionMs,
  required int durationMs,
  bool completed = false,
  int endMarginMs = kVideoResumeEndMarginMs,
}) {
  if (durationMs <= 0) return 0;
  if (completed) return durationMs;
  final clamped = positionMs.clamp(0, durationMs);
  if (clamped >= durationMs - endMarginMs) return durationMs;
  return clamped;
}

/// Returns true when playback unexpectedly snapped back near `00:00` right
/// after starting a resume seek (e.g. `media_kit_video` 1.3.x
/// `AndroidVideoController.widListener` issuing `player.seek(Duration.zero)`
/// upon `SurfaceTexture` resize).
bool shouldRecoverFromUnexpectedReset({
  required int targetResumeMs,
  required int currentPositionMs,
  required int lastPositionMs,
  required int durationMs,
  required bool userHasSeeked,
  required bool isCompleted,
  required bool withinStartupGuardWindow,
  int resetThresholdMs = kVideoResumeSeekToleranceMs,
}) {
  if (targetResumeMs < kVideoResumeEndMarginMs) return false;
  if (!withinStartupGuardWindow || userHasSeeked || isCompleted) return false;
  if (durationMs <= 0) return false;
  if (lastPositionMs >= durationMs - kVideoResumeEndMarginMs) return false;
  return currentPositionMs < resetThresholdMs;
}

/// Returns true when a stream reports EOF/completed while playback was still
/// meaningfully before the end of the video (indicating an aborted HTTP Range
/// socket or network stall rather than natural completion).
bool isPrematureStreamEnd({
  required int lastPositionMs,
  required int durationMs,
  int endMarginMs = kVideoPrematureEofMarginMs,
}) {
  if (durationMs <= endMarginMs) return false;
  return lastPositionMs > kVideoResumeSeekToleranceMs &&
      lastPositionMs < durationMs - endMarginMs;
}

/// Returns true when a streaming player unexpectedly jumps back near `00:00`
/// mid-playback (e.g. `loop-file=yes` reacting to an aborted HTTP socket EOF).
bool isUnexpectedMidStreamLoopReset({
  required bool streaming,
  required int currentPositionMs,
  required int lastPositionMs,
  required int durationMs,
  required bool userHasSeeked,
  int resetThresholdMs = kVideoResumeSeekToleranceMs,
  int endMarginMs = kVideoPrematureEofMarginMs,
}) {
  if (!streaming || userHasSeeked) return false;
  if (currentPositionMs >= resetThresholdMs) return false;
  return isPrematureStreamEnd(
    lastPositionMs: lastPositionMs,
    durationMs: durationMs,
    endMarginMs: endMarginMs,
  );
}

/// Returns the next sibling video after [currentMessageId] when auto-play next
/// is enabled and single-video looping is disabled.
VaultEntry? resolveNextSiblingVideo({
  required List<VaultEntry> siblingVideos,
  required int currentMessageId,
  required bool autoPlayNext,
  required bool loopVideo,
}) {
  if (!autoPlayNext || loopVideo || siblingVideos.length < 2) return null;
  final currentIndex =
      siblingVideos.indexWhere((e) => e.messageId == currentMessageId);
  if (currentIndex < 0 || currentIndex + 1 >= siblingVideos.length) {
    return null;
  }
  return siblingVideos[currentIndex + 1];
}

/// Returns true when a throttled or post-recovery playback recheck should
/// escalate to the next recovery attempt.
bool shouldEscalateStalledRecovery({
  required bool streaming,
  required bool hasError,
  required bool playing,
  required bool buffering,
  required bool completed,
  required int currentPositionMs,
  required int stalledAtMs,
  int progressThresholdMs = 500,
}) {
  if (!streaming || hasError) return false;
  if (completed) return true;
  if (playing && buffering) return true;
  if (playing && (currentPositionMs - stalledAtMs).abs() <= progressThresholdMs) {
    return true;
  }
  return false;
}
