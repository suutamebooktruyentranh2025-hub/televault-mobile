import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../services/index_db.dart';
import '../update/app_update_checker.dart';
import '../update/version_check_result.dart';

/// Manages GitHub Releases update checks, persistence, and announcement state.
class AppUpdateProvider extends ChangeNotifier {
  AppUpdateProvider({
    AppUpdateChecker? checker,
    Future<String> Function()? versionLoader,
    DateTime Function()? now,
    Duration resumeThrottle = const Duration(hours: 6),
    bool? autoCheckOnAttach,
  })  : _checker = checker ?? const AppUpdateChecker(),
        _versionLoader = versionLoader ?? _defaultVersionLoader,
        _now = now ?? DateTime.now,
        _resumeThrottle = resumeThrottle,
        _autoCheckOnAttach =
            autoCheckOnAttach ?? !Platform.environment.containsKey('FLUTTER_TEST');

  static Future<String> _defaultVersionLoader() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final v = info.version.trim();
      return v.isEmpty ? '1.0.0' : v;
    } catch (_) {
      return '1.0.0';
    }
  }

  final AppUpdateChecker _checker;
  final Future<String> Function() _versionLoader;
  final DateTime Function() _now;
  final Duration _resumeThrottle;
  final bool _autoCheckOnAttach;

  IndexDb? _db;
  int _dbGeneration = 0;
  String appVersion = '';
  VersionCheckResult? lastResult;
  bool checking = false;
  bool autoCheckUpdates = true;
  String? skippedUpdateVersion;
  String? acknowledgedUpdateVersion;
  bool announcementDialogPending = false;
  bool modalOpen = false;
  String? _dismissedRemoteVersion;
  DateTime? _lastResumeCheckAt;
  bool _versionLoaded = false;
  bool _disposed = false;
  bool _autoCheckDirty = false;
  bool _skipDirty = false;
  bool _ackDirty = false;
  Future<VersionCheckResult>? _inFlightCheck;

  bool get updateAvailable => lastResult?.hasUpdate == true;
  String? get remoteVersion => lastResult?.remoteVersion;

  bool get shouldShowBanner {
    final res = lastResult;
    if (res == null || !res.hasUpdate) return false;
    final remote = res.remoteVersion;
    if (remote.isEmpty) return false;
    if (remote == skippedUpdateVersion) return false;
    if (remote == _dismissedRemoteVersion) return false;
    return true;
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> attachDb(IndexDb db) async {
    if (_disposed || _db == db) return;
    _db = db;
    final gen = ++_dbGeneration;
    _autoCheckDirty = false;
    _skipDirty = false;
    _ackDirty = false;

    final loadedAuto = await db.getAutoCheckUpdates();
    if (_disposed || gen != _dbGeneration) return;
    final loadedSkip = await db.getSkippedUpdateVersion();
    if (_disposed || gen != _dbGeneration) return;
    final loadedAck = await db.getAcknowledgedUpdateVersion();
    if (_disposed || gen != _dbGeneration) return;

    if (!_autoCheckDirty) autoCheckUpdates = loadedAuto;
    if (!_skipDirty) skippedUpdateVersion = loadedSkip;
    if (!_ackDirty) {
      acknowledgedUpdateVersion = loadedAck;
      _dismissedRemoteVersion = loadedAck;
    }

    await loadVersion();
    if (_disposed || gen != _dbGeneration) return;

    // Recompute pending flag for the newly attached account DB.
    final currentRes = lastResult;
    if (currentRes != null && currentRes.hasUpdate) {
      final remote = currentRes.remoteVersion;
      announcementDialogPending =
          remote != acknowledgedUpdateVersion && remote != skippedUpdateVersion;
    }
    _safeNotify();

    if (_autoCheckOnAttach && autoCheckUpdates) {
      unawaited(checkSilently());
    }
  }

  Future<void> loadVersion() async {
    if (_versionLoaded && appVersion.isNotEmpty) return;
    final loaded = (await _versionLoader()).trim();
    if (_disposed) return;
    appVersion = loaded.isEmpty ? '1.0.0' : loaded;
    _versionLoaded = true;
    _safeNotify();
  }

  Future<void> setAutoCheckUpdates(bool enabled) async {
    _autoCheckDirty = true;
    autoCheckUpdates = enabled;
    await _db?.setAutoCheckUpdates(enabled);
    _safeNotify();
  }

  Future<void> acknowledgeUpdateAnnouncement() async {
    final remote = lastResult?.remoteVersion;
    if (remote == null || remote.isEmpty || !updateAvailable) return;
    _ackDirty = true;
    acknowledgedUpdateVersion = remote;
    _dismissedRemoteVersion = remote;
    announcementDialogPending = false;
    await _db?.setAcknowledgedUpdateVersion(remote);
    _safeNotify();
  }

  Future<void> skipUpdateVersion(String version) async {
    final trimmed = version.trim();
    if (trimmed.isEmpty) return;
    _skipDirty = true;
    skippedUpdateVersion = trimmed;
    _dismissedRemoteVersion = trimmed;
    announcementDialogPending = false;
    await _db?.setSkippedUpdateVersion(trimmed);
    _safeNotify();
  }

  void dismissUpdateBanner() {
    final remote = lastResult?.remoteVersion;
    if (remote == null || remote.isEmpty) return;
    _dismissedRemoteVersion = remote;
    _safeNotify();
  }

  void consumeAnnouncementDialogPending() {
    if (!announcementDialogPending) return;
    announcementDialogPending = false;
  }

  void setModalOpen(bool open) {
    modalOpen = open;
  }

  Future<void> maybeCheckUpdateAfterResume() async {
    if (!autoCheckUpdates || _disposed) return;
    final currentTime = _now();
    final prev = _lastResumeCheckAt;
    if (prev != null && currentTime.difference(prev) < _resumeThrottle) return;
    final ok = await _runSilentCheck();
    if (ok) {
      _lastResumeCheckAt = currentTime;
    }
  }

  Future<VersionCheckResult> _startOrShareCheck({
    required bool scheduleAnnouncementDialog,
  }) {
    final existing = _inFlightCheck;
    if (existing != null) return existing;

    late final Future<VersionCheckResult> task;
    task = () async {
      checking = true;
      _safeNotify();
      try {
        await loadVersion();
        final result = await _checker.check(currentVersion: appVersion);
        _applyResult(
          result,
          scheduleAnnouncementDialog: scheduleAnnouncementDialog,
        );
        return result;
      } finally {
        if (identical(_inFlightCheck, task)) {
          _inFlightCheck = null;
        }
        checking = false;
        _safeNotify();
      }
    }();
    _inFlightCheck = task;
    return task;
  }

  Future<bool> _runSilentCheck() async {
    if (_disposed) return false;
    try {
      await _startOrShareCheck(scheduleAnnouncementDialog: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> checkSilently() async {
    await _runSilentCheck();
  }

  Future<VersionCheckResult> checkForUpdatesNow() async {
    final result = await _startOrShareCheck(scheduleAnnouncementDialog: false);
    announcementDialogPending = false;
    return result;
  }

  void _applyResult(
    VersionCheckResult result, {
    required bool scheduleAnnouncementDialog,
  }) {
    if (_disposed) return;
    lastResult = result;
    if (!result.hasUpdate) {
      _dismissedRemoteVersion = null;
      announcementDialogPending = false;
      return;
    }
    final remote = result.remoteVersion;
    if (scheduleAnnouncementDialog) {
      announcementDialogPending =
          remote != acknowledgedUpdateVersion && remote != skippedUpdateVersion;
    } else {
      announcementDialogPending = false;
    }
    if (_dismissedRemoteVersion != null && _dismissedRemoteVersion != remote) {
      _dismissedRemoteVersion = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _dbGeneration++;
    super.dispose();
  }
}
