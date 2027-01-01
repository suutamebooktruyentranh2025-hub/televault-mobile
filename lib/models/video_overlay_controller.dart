import 'dart:async';

import 'package:flutter/foundation.dart';

import '../utils/video_subtitle_discovery.dart';
import 'vault_entry.dart';

enum StreamRecovery { retry, download }

/// Executes a user-selected [StreamRecovery] action after a video stream error.
///
/// For [StreamRecovery.download], closes the active overlay (if any), enqueues
/// the download, and navigates to the Transfers tab without blocking on a modal
/// progress dialog.
Future<void> handleStreamRecoveryAction({
  required StreamRecovery action,
  required Future<void> Function() closeOverlay,
  required Future<void> Function() onRetry,
  required Future<void> Function() onEnqueueDownload,
  required VoidCallback onOpenTransfers,
}) async {
  await closeOverlay();
  if (action == StreamRecovery.retry) {
    await onRetry();
  } else if (action == StreamRecovery.download) {
    await onEnqueueDownload();
    onOpenTransfers();
  }
}

enum VideoPresentationMode { mini, expanded, fullscreen }

class ActiveVideoSession {
  const ActiveVideoSession({
    required this.sessionId,
    required this.chatId,
    required this.entry,
    required this.mediaUri,
    this.streaming = false,
    this.localSourcePath,
    required this.displayTitle,
    this.externalSubtitles = const <ExternalSubtitleCandidate>[],
    this.onLoadExternalSubtitle,
    this.siblingVideos = const <VaultEntry>[],
    this.onSelectSiblingVideo,
    this.unlockedAtLockEpoch,
    this.onDisposeAsync,
    this.onClosed,
    this.onStreamRecovery,
  });

  final String sessionId;
  final int chatId;
  final VaultEntry entry;
  final String mediaUri;
  final bool streaming;
  final String? localSourcePath;
  final String displayTitle;
  final List<ExternalSubtitleCandidate> externalSubtitles;
  final Future<String?> Function(ExternalSubtitleCandidate candidate)?
      onLoadExternalSubtitle;
  final List<VaultEntry> siblingVideos;
  final ValueChanged<VaultEntry>? onSelectSiblingVideo;
  final int? unlockedAtLockEpoch;
  final Future<void> Function()? onDisposeAsync;
  final VoidCallback? onClosed;
  final Future<void> Function(StreamRecovery action)? onStreamRecovery;
}

/// Manages a single active video playback overlay across `mini`, `expanded`,
/// and `fullscreen` presentation modes so switching modes never reloads media.
class VideoOverlayController extends ChangeNotifier {
  ActiveVideoSession? _activeSession;
  VideoPresentationMode _mode = VideoPresentationMode.expanded;
  final Set<String> _disposedSessionIds = <String>{};

  ActiveVideoSession? get activeSession => _activeSession;
  VideoPresentationMode get mode => _mode;
  bool get hasActiveSession => _activeSession != null;
  bool get capturesBack =>
      _activeSession != null && _mode != VideoPresentationMode.mini;

  void open(
    ActiveVideoSession session, {
    VideoPresentationMode initialMode = VideoPresentationMode.expanded,
  }) {
    final previous = _activeSession;
    _activeSession = session;
    _mode = initialMode;
    notifyListeners();
    if (previous != null && previous.sessionId != session.sessionId) {
      unawaited(_cleanupSession(previous));
    }
  }

  void minimize() {
    if (_activeSession == null || _mode == VideoPresentationMode.mini) return;
    _mode = VideoPresentationMode.mini;
    notifyListeners();
  }

  void expand() {
    if (_activeSession == null || _mode == VideoPresentationMode.expanded) {
      return;
    }
    _mode = VideoPresentationMode.expanded;
    notifyListeners();
  }

  void enterFullscreen() {
    if (_activeSession == null || _mode == VideoPresentationMode.fullscreen) {
      return;
    }
    _mode = VideoPresentationMode.fullscreen;
    notifyListeners();
  }

  void exitFullscreen() {
    if (_activeSession == null || _mode != VideoPresentationMode.fullscreen) {
      return;
    }
    _mode = VideoPresentationMode.expanded;
    notifyListeners();
  }

  /// Handles back navigation: `fullscreen -> expanded -> mini`.
  /// Returns `false` when in `mini` or inactive so the caller handles back.
  bool handleBack() {
    if (_activeSession == null) return false;
    switch (_mode) {
      case VideoPresentationMode.fullscreen:
        _mode = VideoPresentationMode.expanded;
        notifyListeners();
        return true;
      case VideoPresentationMode.expanded:
        _mode = VideoPresentationMode.mini;
        notifyListeners();
        return true;
      case VideoPresentationMode.mini:
        return false;
    }
  }

  void handleVaultLockEpoch(int currentLockEpoch) {
    final session = _activeSession;
    if (session == null || !session.entry.isEncrypted) return;
    final unlockedAt = session.unlockedAtLockEpoch;
    if (unlockedAt != null && unlockedAt != currentLockEpoch) {
      unawaited(close());
    }
  }

  Future<void> close() async {
    final session = _activeSession;
    if (session == null) return;
    _activeSession = null;
    _mode = VideoPresentationMode.expanded;
    notifyListeners();
    await _cleanupSession(session);
  }

  Future<void> _cleanupSession(ActiveVideoSession session) async {
    if (!_disposedSessionIds.add(session.sessionId)) return;
    try {
      await session.onDisposeAsync?.call();
    } catch (e) {
      debugPrint('[VideoOverlay] dispose error: $e');
    } finally {
      session.onClosed?.call();
    }
  }

  @override
  void dispose() {
    final session = _activeSession;
    _activeSession = null;
    if (session != null) {
      unawaited(_cleanupSession(session));
    }
    super.dispose();
  }
}
