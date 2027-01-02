import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../models/youtube_sync_models.dart';
import '../index_db.dart';
import '../transfer_service.dart';
import '../vault_service.dart';
import 'media_muxer_platform.dart';
import 'native_yt_dlp_engine.dart';
import 'youtube_engine.dart';
import 'youtube_staging_budget.dart';
import 'youtube_sync_queue.dart';

export 'youtube_sync_queue.dart';

enum YoutubeVideoStage {
  queued,
  downloading,
  muxing,
  uploading,
  synced,
  failed,
  skipped,
}

class YoutubeActiveVideoProgress {
  final String videoId;
  final String title;
  final String? thumbnailUrl;
  final YoutubeVideoStage stage;
  final double fraction;
  final int? bytesDone;
  final int? bytesTotal;
  final String? error;
  final String? uploaderLabel;
  final String? uploaderType;

  const YoutubeActiveVideoProgress({
    required this.videoId,
    required this.title,
    this.thumbnailUrl,
    required this.stage,
    this.fraction = 0,
    this.bytesDone,
    this.bytesTotal,
    this.error,
    this.uploaderLabel,
    this.uploaderType,
  });

  double get stageFraction => fraction.isFinite ? fraction.clamp(0.0, 1.0) : 0.0;

  int get stagePercent => (stageFraction * 100).round().clamp(0, 100);

  double get overallFraction => switch (stage) {
        YoutubeVideoStage.queued => 0.0,
        YoutubeVideoStage.downloading => 0.45 * stageFraction,
        YoutubeVideoStage.muxing => 0.50,
        YoutubeVideoStage.uploading => 0.55 + 0.45 * stageFraction,
        YoutubeVideoStage.synced || YoutubeVideoStage.skipped => 1.0,
        YoutubeVideoStage.failed => 0.0,
      };

  YoutubeActiveVideoProgress copyWith({
    String? thumbnailUrl,
    YoutubeVideoStage? stage,
    double? fraction,
    int? bytesDone,
    int? bytesTotal,
    bool clearBytes = false,
    String? error,
    String? uploaderLabel,
    String? uploaderType,
  }) =>
      YoutubeActiveVideoProgress(
        videoId: videoId,
        title: title,
        thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
        stage: stage ?? this.stage,
        fraction: fraction ?? this.fraction,
        bytesDone: clearBytes ? null : (bytesDone ?? this.bytesDone),
        bytesTotal: clearBytes ? null : (bytesTotal ?? this.bytesTotal),
        error: error,
        uploaderLabel: uploaderLabel ?? this.uploaderLabel,
        uploaderType: uploaderType ?? this.uploaderType,
      );
}

class YoutubeSyncRunState {
  final String playlistId;
  final String playlistTitle;
  final int targetChatId;
  final String destFolder;
  final bool running;
  final bool paused;
  final bool cancelled;
  final int total;
  final int completed;
  final int failed;
  final int skipped;
  final List<YoutubeActiveVideoProgress> items;

  const YoutubeSyncRunState({
    required this.playlistId,
    required this.playlistTitle,
    this.targetChatId = 0,
    this.destFolder = kYoutubeDefaultRootFolder,
    required this.running,
    this.paused = false,
    this.cancelled = false,
    required this.total,
    this.completed = 0,
    this.failed = 0,
    this.skipped = 0,
    this.items = const [],
  });

  double get overallFraction {
    if (total <= 0) return running ? 0.0 : 1.0;
    if (items.isEmpty) {
      return ((completed + failed + skipped) / total).clamp(0.0, 1.0);
    }
    var sum = 0.0;
    for (final item in items) {
      sum += item.overallFraction;
    }
    return (sum / total).clamp(0.0, 1.0);
  }

  int get overallPercent => (overallFraction * 100).round().clamp(0, 100);
}

class YoutubePlaylistSummary {
  final YoutubePlaylistRecord playlist;
  final int syncedCount;
  final int failedCount;
  final int skippedCount;

  const YoutubePlaylistSummary({
    required this.playlist,
    required this.syncedCount,
    required this.failedCount,
    required this.skippedCount,
  });
}

class _PreparedVideo {
  final YoutubeVideoItem video;
  final String fileName;
  final String vaultPath;
  final Directory workDir;
  final File outputFile;
  final int estimatedBytes;

  const _PreparedVideo({
    required this.video,
    required this.fileName,
    required this.vaultPath,
    required this.workDir,
    required this.outputFile,
    required this.estimatedBytes,
  });
}

class _QueuedJobEntry {
  final YoutubeSyncJobSnapshot snapshot;
  final Completer<void> done = Completer<void>();
  bool cancelRequested = false;
  late YoutubeSyncJobSnapshot current = snapshot;

  _QueuedJobEntry(this.snapshot);
}

class YoutubeSyncService extends ChangeNotifier {
  static const Duration _inspectCacheTtl = Duration(minutes: 10);
  static const int _inspectCacheMaxEntries = 10;
  static const int _maxRecentJobs = 12;

  final IndexDb _accountDb;
  final YoutubeDownloaderEngine engine;
  final MediaMuxer muxer;
  final Future<Directory> Function() _stagingRootProvider;
  final Future<VaultService?> Function(int chatId) _resolveVault;
  final Future<Uint8List?> Function(int chatId)? _resolveMasterSecret;
  final Future<int?> Function(String path)? _freeDiskSpaceProvider;
  final bool _enableWakelock;

  List<YoutubePlaylistSummary> _playlists = const [];
  YoutubeSyncRunState? _activeRun;
  YoutubeActiveVideoProgress? _prefetchingItem;

  final List<_QueuedJobEntry> _pendingQueue = [];
  final List<YoutubeSyncJobSnapshot> _recentJobs = [];
  final Map<String, _QueuedJobEntry> _jobsById = {};
  final Map<String, ({YoutubeSourceInfo info, DateTime cachedAt})>
      _inspectCache = {};

  _QueuedJobEntry? _activeEntry;
  Future<void>? _initFuture;
  bool _pumpRunning = false;
  bool _pauseRequested = false;
  bool _queuePaused = false;
  bool _cancelRequested = false;
  bool _prefetchCancelRequested = false;
  int _jobSeq = 0;

  TransferTask? _activeUploadTask;
  TransferQueue? _activeUploadQueue;
  Future<void> _persistChain = Future<void>.value();
  bool _queueRestored = false;
  bool _disposed = false;

  YoutubeSyncService({
    required IndexDb accountDb,
    required this.engine,
    required this.muxer,
    required Future<Directory> Function() stagingRootProvider,
    required Future<VaultService?> Function(int chatId) resolveVault,
    Future<Uint8List?> Function(int chatId)? resolveMasterSecret,
    Future<int?> Function(String path)? freeDiskSpaceProvider,
    bool enableWakelock = false,
  })  : _accountDb = accountDb,
        _stagingRootProvider = stagingRootProvider,
        _resolveVault = resolveVault,
        _resolveMasterSecret = resolveMasterSecret,
        _freeDiskSpaceProvider = freeDiskSpaceProvider ??
            (engine is NativeYtDlpEngine ? engine.getFreeDiskSpace : null),
        _enableWakelock = enableWakelock;

  List<YoutubePlaylistSummary> get playlists => _playlists;
  YoutubeSyncRunState? get activeRun => _activeRun;
  YoutubeActiveVideoProgress? get prefetchingItem => _prefetchingItem;

  YoutubeSyncJobSnapshot? get activeJob => _activeEntry?.current;
  List<YoutubeSyncJobSnapshot> get queuedJobs =>
      List.unmodifiable(_pendingQueue.map((e) => e.current));
  List<YoutubeSyncJobSnapshot> get recentJobs => List.unmodifiable(_recentJobs);

  bool get isRunning => _activeEntry != null || _activeRun?.running == true;
  bool get hasPendingWork => isRunning || _pendingQueue.isNotEmpty;
  bool get isPaused => _queuePaused;

  YoutubeSyncJobSnapshot? jobById(String jobId) {
    final entry = _jobsById[jobId];
    if (entry != null) return entry.current;
    for (final job in _recentJobs) {
      if (job.jobId == jobId) return job;
    }
    return null;
  }

  /// Returns `true` when [playlistId] has a queued or currently running job.
  bool isPlaylistLocked(String playlistId) {
    final active = _activeEntry;
    if (active != null &&
        active.current.request.sourceKind == YoutubeSyncSourceKind.playlist &&
        active.current.request.canonicalId == playlistId) {
      return true;
    }
    for (final entry in _pendingQueue) {
      if (entry.current.request.sourceKind == YoutubeSyncSourceKind.playlist &&
          entry.current.request.canonicalId == playlistId) {
        return true;
      }
    }
    return false;
  }

  Future<({YoutubeQuickPrefs? prefs, bool corrupted})> loadQuickPrefs() =>
      _accountDb.loadYoutubeQuickPrefs();

  Future<void> saveQuickPrefs(YoutubeQuickPrefs prefs) =>
      _accountDb.setYoutubeQuickPrefs(prefs);

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _setWakelock(bool enabled) async {
    if (!_enableWakelock) return;
    try {
      if (enabled) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  /// Loads saved playlists from DB and removes orphaned temp staging dirs.
  Future<void> init() {
    final existing = _initFuture;
    if (existing != null) return existing;
    final future = _initImpl();
    _initFuture = future;
    return future;
  }

  Future<void> _initImpl() async {
    await _sweepStagingRoot();
    await refreshPlaylists();
    await _restorePendingQueue();
  }

  YoutubeSyncRequest _requestForPersistence(_QueuedJobEntry entry) {
    final req = entry.current.request;
    final resolvedTitle = entry.current.title.trim();
    final resolvedFolder = entry.current.destFolder.trim();
    return YoutubeSyncRequest(
      sourceKind: req.sourceKind,
      canonicalId: req.canonicalId,
      canonicalUrl: req.canonicalUrl,
      title: resolvedTitle.isNotEmpty ? resolvedTitle : req.title,
      targetChatId: req.targetChatId,
      destFolder: resolvedFolder.isNotEmpty
          ? normalizeYoutubeDestFolder(resolvedFolder)
          : req.destFolder,
      preferredQuality: req.preferredQuality,
      encryptEnabled: req.encryptEnabled,
      retryFailedOnly: req.retryFailedOnly,
      savePlaylistRecord: req.savePlaylistRecord,
    );
  }

  Future<void> _persistPendingQueue() {
    if (_disposed || !_queueRestored) return Future<void>.value();
    final items = <YoutubeSyncRequest>[];
    final active = _activeEntry;
    if (active != null && !active.cancelRequested) {
      items.add(_requestForPersistence(active));
    }
    for (final entry in _pendingQueue) {
      if (!entry.cancelRequested) {
        items.add(_requestForPersistence(entry));
      }
    }
    final next = _persistChain.then((_) {
      if (_disposed) return Future<void>.value();
      return _accountDb.saveYoutubePendingQueue(items);
    }).catchError((Object e) {
      debugPrint('[YoutubeSync] Failed to persist queue: $e');
    });
    _persistChain = next;
    return next;
  }

  Future<void> _restorePendingQueue() async {
    final saved = await _accountDb.loadYoutubePendingQueue();
    final hadPreExisting = _pendingQueue.isNotEmpty || _activeEntry != null;
    try {
      if (saved.isEmpty || _disposed) return;
      var restored = 0;
      for (final req in saved) {
        final key = req.dedupKey;
        final active = _activeEntry;
        if (active != null && active.current.request.dedupKey == key) continue;
        if (_pendingQueue.any((e) => e.current.request.dedupKey == key)) continue;
        final jobId = 'ytjob_${++_jobSeq}';
        final initialDest = req.destFolder != null &&
                req.destFolder!.trim().isNotEmpty
            ? normalizeYoutubeDestFolder(req.destFolder!)
            : (req.sourceKind == YoutubeSyncSourceKind.video
                ? kYoutubeSingleVideosFolder
                : kYoutubeDefaultRootFolder);
        final snapshot = YoutubeSyncJobSnapshot(
          jobId: jobId,
          request: req,
          status: YoutubeSyncJobStatus.queued,
          title: req.title?.trim().isNotEmpty == true
              ? req.title!.trim()
              : req.canonicalId,
          destFolder: initialDest,
          createdAt: DateTime.now().toUtc(),
        );
        final entry = _QueuedJobEntry(snapshot);
        _pendingQueue.add(entry);
        _jobsById[jobId] = entry;
        restored++;
      }
      if (restored > 0) {
        _queuePaused = true;
        _safeNotify();
      }
    } finally {
      _queueRestored = true;
      if (hadPreExisting && !_disposed) {
        await _persistPendingQueue();
      }
    }
  }

  Future<void> _sweepStagingRoot() async {
    try {
      final root = await _stagingRootProvider();
      if (!await root.exists()) return;
      await for (final entity in root.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> refreshPlaylists() async {
    final rows = await _accountDb.listYoutubePlaylists();
    final summaries = <YoutubePlaylistSummary>[];
    for (final pl in rows) {
      final counts = await _accountDb.countYoutubeSyncedVideos(pl.playlistId);
      summaries.add(YoutubePlaylistSummary(
        playlist: pl,
        syncedCount: counts.synced,
        failedCount: counts.failed,
        skippedCount: counts.skipped,
      ));
    }
    _playlists = List.unmodifiable(summaries);
    _safeNotify();
  }

  Future<YoutubePlaylistRecord> savePlaylist(YoutubePlaylistRecord record) async {
    if (isPlaylistLocked(record.playlistId)) {
      throw StateError('Playlist is currently queued or syncing');
    }
    final normalized = record.copyWith(
      destFolder: normalizeYoutubeDestFolder(record.destFolder),
    );
    await _accountDb.upsertYoutubePlaylist(normalized);
    await refreshPlaylists();
    return normalized;
  }

  Future<void> removePlaylist(String playlistId) async {
    if (isPlaylistLocked(playlistId)) {
      throw StateError('Playlist is currently queued or syncing');
    }
    await _accountDb.deleteYoutubePlaylist(playlistId);
    await refreshPlaylists();
  }

  /// Validates and enqueues a request onto the FIFO sync queue synchronously.
  YoutubeSyncEnqueueResult enqueue(YoutubeSyncRequest request) {
    if (_disposed) {
      return const YoutubeSyncEnqueueResult.rejected(
        YoutubeEnqueueRejectReason.disposed,
      );
    }
    if (request.canonicalId.trim().isEmpty ||
        request.canonicalUrl.trim().isEmpty) {
      return const YoutubeSyncEnqueueResult.rejected(
        YoutubeEnqueueRejectReason.invalidRequest,
      );
    }
    final key = request.dedupKey;
    final active = _activeEntry;
    if (active != null && active.current.request.dedupKey == key) {
      return const YoutubeSyncEnqueueResult.rejected(
        YoutubeEnqueueRejectReason.duplicate,
      );
    }
    for (final entry in _pendingQueue) {
      if (entry.current.request.dedupKey == key) {
        return const YoutubeSyncEnqueueResult.rejected(
          YoutubeEnqueueRejectReason.duplicate,
        );
      }
    }

    final jobId = 'ytjob_${++_jobSeq}';
    final initialDest = request.destFolder != null &&
            request.destFolder!.trim().isNotEmpty
        ? normalizeYoutubeDestFolder(request.destFolder!)
        : (request.sourceKind == YoutubeSyncSourceKind.video
            ? kYoutubeSingleVideosFolder
            : kYoutubeDefaultRootFolder);
    final snapshot = YoutubeSyncJobSnapshot(
      jobId: jobId,
      request: request,
      status: YoutubeSyncJobStatus.queued,
      title: request.title?.trim().isNotEmpty == true
          ? request.title!.trim()
          : request.canonicalId,
      destFolder: initialDest,
      createdAt: DateTime.now().toUtc(),
    );
    final entry = _QueuedJobEntry(snapshot);
    _pendingQueue.add(entry);
    _jobsById[jobId] = entry;
    _persistPendingQueue();
    _safeNotify();
    _ensurePump();
    return YoutubeSyncEnqueueResult.accepted(jobId);
  }

  /// Completes when [jobId] reaches a terminal state (completed/failed/cancelled/paused).
  Future<void> waitForJob(String jobId) {
    final entry = _jobsById[jobId];
    if (entry != null) return entry.done.future;
    return Future<void>.value();
  }

  /// Requests pause-between-videos: finishes the current upload, cancels any
  /// prefetch in flight, and keeps remaining queued jobs waiting until resumed.
  void pauseSync() {
    if (!hasPendingWork) return;
    _pauseRequested = true;
    _queuePaused = true;
    _prefetchCancelRequested = true;
    final active = _activeEntry;
    if (active != null && active.current.isActive) {
      active.current = active.current.copyWith(
        status: YoutubeSyncJobStatus.pausing,
      );
    }
    final run = _activeRun;
    if (run != null) {
      _activeRun = YoutubeSyncRunState(
        playlistId: run.playlistId,
        playlistTitle: run.playlistTitle,
        targetChatId: run.targetChatId,
        destFolder: run.destFolder,
        running: run.running,
        paused: true,
        cancelled: run.cancelled,
        total: run.total,
        completed: run.completed,
        failed: run.failed,
        skipped: run.skipped,
        items: run.items,
      );
    }
    _safeNotify();
  }

  /// Resumes processing queued jobs after a pause.
  void resumeSync() {
    if (_disposed) return;
    _pauseRequested = false;
    _queuePaused = false;
    _prefetchCancelRequested = false;
    _safeNotify();
    _ensurePump();
  }

  /// Cancels a single job (either queued or currently active) without dropping
  /// unrelated queued jobs.
  void cancelJob(String jobId) {
    final active = _activeEntry;
    if (active != null && active.current.jobId == jobId) {
      cancelSync();
      return;
    }
    final idx = _pendingQueue.indexWhere((e) => e.current.jobId == jobId);
    if (idx < 0) return;
    final entry = _pendingQueue.removeAt(idx);
    entry.cancelRequested = true;
    final cancelledSnap = entry.current.copyWith(
      status: YoutubeSyncJobStatus.cancelled,
      completedAt: DateTime.now().toUtc(),
    );
    entry.current = cancelledSnap;
    _recordRecentJob(cancelledSnap);
    if (!entry.done.isCompleted) entry.done.complete();
    _jobsById.remove(jobId);
    if (_pendingQueue.isEmpty && !isRunning) {
      _queuePaused = false;
      _pauseRequested = false;
    }
    _persistPendingQueue();
    _safeNotify();
  }

  /// Cancels the currently active sync run immediately and aborts its upload
  /// and any active prefetch. Queued jobs after it continue normally.
  void cancelSync() {
    if (!isRunning) return;
    _cancelRequested = true;
    _prefetchCancelRequested = true;
    final task = _activeUploadTask;
    final queue = _activeUploadQueue;
    if (task != null && queue != null && task.canCancel) {
      queue.cancel(task.id);
    }
    final active = _activeEntry;
    if (active != null) {
      active.cancelRequested = true;
    }
    _persistPendingQueue();
    final run = _activeRun;
    if (run != null) {
      _activeRun = YoutubeSyncRunState(
        playlistId: run.playlistId,
        playlistTitle: run.playlistTitle,
        targetChatId: run.targetChatId,
        destFolder: run.destFolder,
        running: run.running,
        paused: run.paused,
        cancelled: true,
        total: run.total,
        completed: run.completed,
        failed: run.failed,
        skipped: run.skipped,
        items: run.items,
      );
      _safeNotify();
    }
  }

  /// Backward-compatible wrapper that enqueues a saved playlist and awaits it.
  Future<void> syncPlaylist(
    String playlistId, {
    bool retryFailedOnly = false,
  }) async {
    final playlist = await _accountDb.getYoutubePlaylist(playlistId);
    if (playlist == null) {
      throw StateError('Playlist not found: $playlistId');
    }
    final req = YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.playlist,
      canonicalId: playlistId,
      canonicalUrl: playlist.url,
      title: playlist.title,
      targetChatId: playlist.targetChatId,
      destFolder: playlist.destFolder,
      preferredQuality: playlist.preferredQuality,
      encryptEnabled: playlist.encryptEnabled,
      retryFailedOnly: retryFailedOnly,
      savePlaylistRecord: true,
    );
    final res = enqueue(req);
    if (!res.accepted) {
      throw StateError('A YouTube sync is already running');
    }
    await waitForJob(res.jobId!);
    final snap = jobById(res.jobId!);
    if (snap != null &&
        snap.status == YoutubeSyncJobStatus.failed &&
        snap.total == 0 &&
        snap.error != null) {
      throw StateError(snap.error!);
    }
  }

  /// Backward-compatible wrapper that enqueues a single video and awaits it.
  Future<void> importSingleVideo({
    required YoutubeVideoItem video,
    required String destFolder,
    required int targetChatId,
    int preferredQuality = 1080,
    bool encryptEnabled = false,
  }) async {
    final req = YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: video.videoId,
      canonicalUrl: 'https://www.youtube.com/watch?v=${video.videoId}',
      title: video.title,
      targetChatId: targetChatId,
      destFolder: normalizeYoutubeDestFolder(destFolder),
      preferredQuality: preferredQuality,
      encryptEnabled: encryptEnabled,
      preFetchedInfo: YoutubeSourceInfo(
        kind: YoutubeUrlKind.video,
        videoId: video.videoId,
        title: video.title,
        author: video.author,
        thumbnailUrl: video.thumbnailUrl,
        videoCount: 1,
        videos: [video],
      ),
    );
    final res = enqueue(req);
    if (!res.accepted) {
      throw StateError('A YouTube sync is already running');
    }
    await waitForJob(res.jobId!);
    final snap = jobById(res.jobId!);
    if (snap != null &&
        snap.status == YoutubeSyncJobStatus.failed &&
        snap.total == 0 &&
        snap.error != null) {
      throw StateError(snap.error!);
    }
  }

  void _ensurePump() {
    if (_pumpRunning || _disposed || _queuePaused) return;
    if (_pendingQueue.isEmpty) return;
    _pumpRunning = true;
    unawaited(_pumpQueue());
  }

  Future<void> _pumpQueue() async {
    try {
      final pendingInit = _initFuture;
      if (pendingInit != null) {
        try {
          await pendingInit;
        } catch (_) {}
      }

      while (!_disposed && !_queuePaused && _pendingQueue.isNotEmpty) {
        final entry = _pendingQueue.removeAt(0);
        if (entry.cancelRequested) continue;
        _activeEntry = entry;
        _pauseRequested = false;
        _cancelRequested = false;
        _prefetchCancelRequested = false;
        _prefetchingItem = null;
        try {
          await _executeJob(entry);
        } finally {
          _activeEntry = null;
          _prefetchingItem = null;
          _recordRecentJob(entry.current);
          if (_pendingQueue.isEmpty && _cancelRequested) {
            _queuePaused = false;
            _pauseRequested = false;
          }
          await _persistPendingQueue();
          if (!entry.done.isCompleted) entry.done.complete();
          _jobsById.remove(entry.current.jobId);
          _safeNotify();
        }
        if (_pauseRequested) {
          _queuePaused = true;
          break;
        }
      }
    } finally {
      _pumpRunning = false;
      if (!_disposed && !_queuePaused && _pendingQueue.isNotEmpty) {
        _ensurePump();
      }
    }
  }

  void _recordRecentJob(YoutubeSyncJobSnapshot snap) {
    _recentJobs.removeWhere((j) => j.jobId == snap.jobId);
    _recentJobs.insert(0, snap);
    while (_recentJobs.length > _maxRecentJobs) {
      _recentJobs.removeLast();
    }
  }

  Future<YoutubeSourceInfo> _inspectWithCache(String canonicalUrl) async {
    final cached = _inspectCache[canonicalUrl];
    if (cached != null &&
        DateTime.now().difference(cached.cachedAt) < _inspectCacheTtl) {
      return cached.info;
    }
    final info = await engine.inspectUrl(canonicalUrl);
    if (_inspectCache.length >= _inspectCacheMaxEntries) {
      _inspectCache.remove(_inspectCache.keys.first);
    }
    _inspectCache[canonicalUrl] = (info: info, cachedAt: DateTime.now());
    return info;
  }

  Future<void> _executeJob(_QueuedJobEntry entry) async {
    final req = entry.current.request;
    Uint8List? masterSecret;

    void updateJob(YoutubeSyncJobSnapshot next) {
      entry.current = next;
      _safeNotify();
    }

    try {
      updateJob(entry.current.copyWith(status: YoutubeSyncJobStatus.inspecting));

      final vault = await _resolveVault(req.targetChatId);
      if (vault == null) {
        updateJob(entry.current.copyWith(
          status: YoutubeSyncJobStatus.failed,
          error: 'Target vault is unavailable or read-only',
          completedAt: DateTime.now().toUtc(),
        ));
        return;
      }

      if (req.encryptEnabled) {
        masterSecret = await _resolveMasterSecret?.call(req.targetChatId);
        if (masterSecret == null || _cancelRequested || _disposed) {
          updateJob(entry.current.copyWith(
            status: YoutubeSyncJobStatus.cancelled,
            completedAt: DateTime.now().toUtc(),
          ));
          return;
        }
      }

      YoutubePlaylistRecord? savedPlaylist;
      String title = req.title?.trim() ?? '';
      String destFolder;
      List<YoutubeVideoItem> fetchedVideos;
      String dbPlaylistId;

      if (req.sourceKind == YoutubeSyncSourceKind.playlist) {
        dbPlaylistId = req.canonicalId;
        savedPlaylist = await _accountDb.getYoutubePlaylist(req.canonicalId);
        if (savedPlaylist != null) {
          title = title.isNotEmpty ? title : savedPlaylist.title;
          destFolder = normalizeYoutubeDestFolder(
            req.destFolder ?? savedPlaylist.destFolder,
          );
          // Saved playlists always fetch fresh video list on re-sync.
          fetchedVideos = await engine.fetchPlaylistVideos(req.canonicalId);
        } else {
          final info = req.preFetchedInfo ??
              await _inspectWithCache(req.canonicalUrl);
          if (_cancelRequested || _disposed) {
            updateJob(entry.current.copyWith(
              status: YoutubeSyncJobStatus.cancelled,
              completedAt: DateTime.now().toUtc(),
            ));
            return;
          }
          title = title.isNotEmpty ? title : info.title;
          destFolder = normalizeYoutubeDestFolder(
            req.destFolder ?? defaultYoutubePlaylistFolder(info.title),
          );
          fetchedVideos = info.videos.isNotEmpty
              ? info.videos
              : await engine.fetchPlaylistVideos(req.canonicalId);

          if (req.savePlaylistRecord) {
            savedPlaylist = YoutubePlaylistRecord(
              playlistId: req.canonicalId,
              url: req.canonicalUrl,
              title: info.title,
              author: info.author,
              thumbnailUrl: info.thumbnailUrl,
              destFolder: destFolder,
              targetChatId: req.targetChatId,
              preferredQuality: req.preferredQuality,
              encryptEnabled: req.encryptEnabled,
              createdAt: DateTime.now().toUtc(),
            );
            await _accountDb.upsertYoutubePlaylist(savedPlaylist);
          }
        }
      } else {
        dbPlaylistId = kYoutubeSinglePlaylistId;
        if (req.preFetchedInfo != null && req.preFetchedInfo!.videos.isNotEmpty) {
          final info = req.preFetchedInfo!;
          title = title.isNotEmpty ? title : info.title;
          fetchedVideos = info.videos;
        } else {
          final info = await _inspectWithCache(req.canonicalUrl);
          if (_cancelRequested || _disposed) {
            updateJob(entry.current.copyWith(
              status: YoutubeSyncJobStatus.cancelled,
              completedAt: DateTime.now().toUtc(),
            ));
            return;
          }
          title = title.isNotEmpty ? title : info.title;
          fetchedVideos = info.videos.isNotEmpty
              ? info.videos
              : [
                  YoutubeVideoItem(
                    videoId: info.videoId ?? req.canonicalId,
                    title: info.title,
                    author: info.author,
                    thumbnailUrl: info.thumbnailUrl,
                  ),
                ];
        }
        destFolder = normalizeYoutubeDestFolder(
          req.destFolder ?? kYoutubeSingleVideosFolder,
        );
      }

      if (_cancelRequested || _disposed) {
        updateJob(entry.current.copyWith(
          status: YoutubeSyncJobStatus.cancelled,
          title: title,
          destFolder: destFolder,
          completedAt: DateTime.now().toUtc(),
        ));
        return;
      }

      // Deduplicate in-batch duplicate videoIds and check exact vault destination.
      final seenBatchIds = <String>{};
      final uniqueFetched = <YoutubeVideoItem>[];
      var skipped = 0;
      for (final v in fetchedVideos) {
        if (!seenBatchIds.add(v.videoId)) {
          skipped++;
          continue;
        }
        uniqueFetched.add(v);
      }

      final existingVaultIds = await vault.db.findYoutubeVideoIdsInFolder(
        destFolder,
        encryptEnabled: req.encryptEnabled,
      );

      Set<String>? retryIds;
      if (req.retryFailedOnly &&
          req.sourceKind == YoutubeSyncSourceKind.playlist) {
        final rows = await _accountDb.listYoutubeSyncedVideos(dbPlaylistId);
        retryIds = {
          for (final r in rows)
            if (r.status == YoutubeSyncedVideoStatus.failed) r.videoId,
        };
      }

      final toProcess = <YoutubeVideoItem>[];
      for (final v in uniqueFetched) {
        if (existingVaultIds.contains(v.videoId)) {
          skipped++;
          continue;
        }
        if (retryIds != null && !retryIds.contains(v.videoId)) {
          continue;
        }
        toProcess.add(v);
      }

      updateJob(entry.current.copyWith(
        status: YoutubeSyncJobStatus.running,
        title: title,
        destFolder: destFolder,
        total: toProcess.length,
        skipped: skipped,
      ));

      _persistPendingQueue();

      final batchResult = await _runBatch(
        entry: entry,
        dbPlaylistId: dbPlaylistId,
        playlistTitle: title,
        destFolder: destFolder,
        preferredHeight: req.preferredQuality,
        encryptEnabled: req.encryptEnabled,
        masterSecret: masterSecret,
        vault: vault,
        videos: toProcess,
        initialSkipped: skipped,
      );

      final finalStatus = _cancelRequested || _disposed
          ? YoutubeSyncJobStatus.cancelled
          : _pauseRequested
              ? YoutubeSyncJobStatus.paused
              : (batchResult.failed > 0 && batchResult.completed == 0)
                  ? YoutubeSyncJobStatus.failed
                  : YoutubeSyncJobStatus.completed;

      if (savedPlaylist != null &&
          finalStatus == YoutubeSyncJobStatus.completed &&
          !_cancelRequested &&
          !_pauseRequested &&
          !_disposed) {
        await _accountDb.upsertYoutubePlaylist(
          savedPlaylist.copyWith(lastSyncedAt: DateTime.now().toUtc()),
        );
      }

      updateJob(entry.current.copyWith(
        status: finalStatus,
        completed: batchResult.completed,
        failed: batchResult.failed,
        skipped: batchResult.skipped,
        error: batchResult.firstError,
        completedAt: DateTime.now().toUtc(),
        items: batchResult.items,
      ));
      await refreshPlaylists();
    } on YoutubeCancelledException {
      updateJob(entry.current.copyWith(
        status: YoutubeSyncJobStatus.cancelled,
        completedAt: DateTime.now().toUtc(),
      ));
    } catch (e) {
      debugPrint('[YoutubeSync] Job failed ${req.canonicalId}: $e');
      updateJob(entry.current.copyWith(
        status: YoutubeSyncJobStatus.failed,
        error: _summarizeError(e),
        completedAt: DateTime.now().toUtc(),
      ));
    } finally {
      masterSecret?.fillRange(0, masterSecret.length, 0);
    }
  }

  static String _summarizeError(Object e) {
    final msg = e.toString().trim();
    if (msg.length > 180) return '${msg.substring(0, 177)}...';
    return msg;
  }

  static bool _isRetryableDownloadError(Object e) {
    if (e is YoutubeCancelledException || e is TransferCancelledException) {
      return false;
    }
    if (e is TimeoutException || e is SocketException) return true;
    final msg = e.toString().toLowerCase();
    if (msg.contains('no space') ||
        msg.contains('enospc') ||
        msg.contains('permission') ||
        msg.contains('403') ||
        msg.contains('404') ||
        msg.contains('unavailable') ||
        msg.contains('private')) {
      return false;
    }
    if (e is HttpException) {
      return msg.contains('500') ||
          msg.contains('502') ||
          msg.contains('503') ||
          msg.contains('504') ||
          msg.contains('connection') ||
          msg.contains('reset');
    }
    return false;
  }

  Future<bool> _canPrefetchVideo({
    required Directory stagingRoot,
    required YoutubeVideoItem video,
    required int preferredHeight,
    required bool encryptEnabled,
    required int activeStagingBytes,
  }) async {
    final freeProvider = _freeDiskSpaceProvider;
    if (freeProvider == null) return false;
    try {
      final freeBytes = await freeProvider(stagingRoot.path);
      if (freeBytes == null || freeBytes <= 0) return false;
      final plan = await engine.resolveDownloadPlan(
        video.videoId,
        preferredHeight: preferredHeight,
      );
      if (plan.totalBytes <= 0) return false;
      return YoutubeStagingBudget.canPrefetch(
        estimatedBytes: plan.totalBytes,
        freeDiskBytes: freeBytes,
        encryptEnabled: encryptEnabled,
        activeStagingBytes: activeStagingBytes,
      );
    } catch (_) {
      return false;
    }
  }

  Future<_PreparedVideo> _prepareVideo({
    required Directory stagingRoot,
    required String jobId,
    required YoutubeVideoItem video,
    required String destFolder,
    required int preferredHeight,
    required void Function(YoutubeActiveVideoProgress next) onProgress,
    required bool Function() isCancelled,
  }) async {
    final fileName = buildYoutubeVideoFileName(video.title, video.videoId);
    final vaultPath = '$destFolder$fileName';
    final workDir = Directory(p.join(stagingRoot.path, '${jobId}_${video.videoId}'));
    await workDir.create(recursive: true);

    var attempt = 0;
    while (true) {
      attempt++;
      try {
        if (isCancelled()) throw const YoutubeCancelledException();
        onProgress(YoutubeActiveVideoProgress(
          videoId: video.videoId,
          title: video.title,
          thumbnailUrl: video.thumbnailUrl,
          stage: YoutubeVideoStage.downloading,
          fraction: 0,
        ));

        final plan = await engine.resolveDownloadPlan(
          video.videoId,
          preferredHeight: preferredHeight,
        );
        if (isCancelled()) throw const YoutubeCancelledException();

        final totalBytes = plan.totalBytes > 0 ? plan.totalBytes : 1;
        var videoBytes = 0;
        var audioBytes = 0;

        void reportDl() {
          final received = videoBytes + audioBytes;
          final frac = (received / totalBytes).clamp(0.0, 1.0);
          onProgress(YoutubeActiveVideoProgress(
            videoId: video.videoId,
            title: video.title,
            thumbnailUrl: video.thumbnailUrl,
            stage: YoutubeVideoStage.downloading,
            fraction: frac,
            bytesDone: received,
            bytesTotal: plan.totalBytes > 0 ? plan.totalBytes : null,
          ));
        }

        final videoTrackFile = File(p.join(workDir.path, 'video.mp4'));
        final audioTrackFile = File(p.join(workDir.path, 'audio.m4a'));
        final muxedOutputFile = File(p.join(workDir.path, fileName));

        if (plan.isMuxedFallback || plan.audioStream == null) {
          await engine.downloadStreamToFile(
            plan.videoStream,
            muxedOutputFile,
            onProgress: (r, t) {
              if (plan.totalBytes > 0) {
                videoBytes = r;
                reportDl();
              } else {
                final denom = t > 0 ? t : 100;
                final frac = (r / denom).clamp(0.0, 1.0);
                onProgress(YoutubeActiveVideoProgress(
                  videoId: video.videoId,
                  title: video.title,
                  thumbnailUrl: video.thumbnailUrl,
                  stage: YoutubeVideoStage.downloading,
                  fraction: frac,
                ));
              }
            },
            isCancelled: isCancelled,
          );
        } else {
          await engine.downloadStreamToFile(
            plan.videoStream,
            videoTrackFile,
            onProgress: (r, _) {
              videoBytes = r;
              reportDl();
            },
            isCancelled: isCancelled,
          );
          if (isCancelled()) throw const YoutubeCancelledException();
          await engine.downloadStreamToFile(
            plan.audioStream!,
            audioTrackFile,
            onProgress: (r, _) {
              audioBytes = r;
              reportDl();
            },
            isCancelled: isCancelled,
          );
          if (isCancelled()) throw const YoutubeCancelledException();

          onProgress(YoutubeActiveVideoProgress(
            videoId: video.videoId,
            title: video.title,
            thumbnailUrl: video.thumbnailUrl,
            stage: YoutubeVideoStage.muxing,
            fraction: 0,
          ));
          await muxer.muxMp4(
            videoPath: videoTrackFile.path,
            audioPath: audioTrackFile.path,
            outputPath: muxedOutputFile.path,
          );
          for (final raw in [videoTrackFile, audioTrackFile]) {
            if (await raw.exists()) {
              try {
                await raw.delete();
              } catch (_) {}
            }
          }
        }
        if (isCancelled()) throw const YoutubeCancelledException();

        var outputSize = plan.totalBytes;
        try {
          if (await muxedOutputFile.exists()) {
            outputSize = await muxedOutputFile.length();
          }
        } catch (_) {}

        return _PreparedVideo(
          video: video,
          fileName: fileName,
          vaultPath: vaultPath,
          workDir: workDir,
          outputFile: muxedOutputFile,
          estimatedBytes: outputSize,
        );
      } catch (e) {
        if (attempt < 2 && !isCancelled() && _isRetryableDownloadError(e)) {
          continue;
        }
        await _deleteDirSafe(workDir);
        rethrow;
      }
    }
  }

  Future<void> _deleteDirSafe(Directory dir) async {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }

  Future<
      ({
        int completed,
        int failed,
        int skipped,
        String? firstError,
        List<YoutubeActiveVideoProgress> items,
      })> _runBatch({
    required _QueuedJobEntry entry,
    required String dbPlaylistId,
    required String playlistTitle,
    required String destFolder,
    required int preferredHeight,
    required bool encryptEnabled,
    required Uint8List? masterSecret,
    required VaultService vault,
    required List<YoutubeVideoItem> videos,
    required int initialSkipped,
  }) async {
    final progressItems = videos
        .map((v) => YoutubeActiveVideoProgress(
              videoId: v.videoId,
              title: v.title,
              thumbnailUrl: v.thumbnailUrl,
              stage: YoutubeVideoStage.queued,
            ))
        .toList();

    var completed = 0;
    var failed = 0;
    final skipped = initialSkipped;
    String? firstError;

    void emit({bool running = true}) {
      _activeRun = YoutubeSyncRunState(
        playlistId: dbPlaylistId,
        playlistTitle: playlistTitle,
        targetChatId: vault.chatId,
        destFolder: destFolder,
        running: running,
        paused: _pauseRequested,
        cancelled: _cancelRequested,
        total: videos.length,
        completed: completed,
        failed: failed,
        skipped: skipped,
        items: List<YoutubeActiveVideoProgress>.unmodifiable(progressItems),
      );
      entry.current = entry.current.copyWith(
        completed: completed,
        failed: failed,
        skipped: skipped,
        items: List<YoutubeActiveVideoProgress>.unmodifiable(progressItems),
      );
      _safeNotify();
    }

    void updateItem(int idx, YoutubeActiveVideoProgress next) {
      progressItems[idx] = next;
      emit();
    }

    await _setWakelock(true);
    emit(running: true);

    Future<_PreparedVideo?>? prefetchedFuture;
    int? prefetchedIndex;

    try {
      final stagingRoot = await _stagingRootProvider();
      for (var i = 0; i < videos.length; i++) {
        if (_cancelRequested || _pauseRequested || _disposed) break;
        final video = videos[i];
        final fileName = buildYoutubeVideoFileName(video.title, video.videoId);
        final vaultPath = '$destFolder$fileName';
        _PreparedVideo? prepared;

        try {
          if (prefetchedIndex == i && prefetchedFuture != null) {
            final pending = prefetchedFuture;
            prefetchedFuture = null;
            prefetchedIndex = null;
            prepared = await pending;
            _prefetchingItem = null;
          }
          if (_cancelRequested || _disposed) {
            if (prepared != null) await _deleteDirSafe(prepared.workDir);
            break;
          }

          prepared ??= await _prepareVideo(
            stagingRoot: stagingRoot,
            jobId: entry.current.jobId,
            video: video,
            destFolder: destFolder,
            preferredHeight: preferredHeight,
            onProgress: (p) => updateItem(i, p),
            isCancelled: () => _cancelRequested || _disposed,
          );
          if (_cancelRequested || _disposed) break;

          // Attempt bounded prefetch for the next video in the same batch while uploading.
          final nextIdx = i + 1;
          if (nextIdx < videos.length &&
              prefetchedFuture == null &&
              !_cancelRequested &&
              !_pauseRequested &&
              !_disposed) {
            final nextVideo = videos[nextIdx];
            final allowed = await _canPrefetchVideo(
              stagingRoot: stagingRoot,
              video: nextVideo,
              preferredHeight: preferredHeight,
              encryptEnabled: encryptEnabled,
              activeStagingBytes: prepared.estimatedBytes,
            );
            if (allowed && !_cancelRequested && !_pauseRequested && !_disposed) {
              prefetchedIndex = nextIdx;
              _prefetchCancelRequested = false;
              prefetchedFuture = _prepareVideo(
                stagingRoot: stagingRoot,
                jobId: entry.current.jobId,
                video: nextVideo,
                destFolder: destFolder,
                preferredHeight: preferredHeight,
                onProgress: (p) {
                  // Never overwrite active upload item progress.
                  _prefetchingItem = p;
                  _safeNotify();
                },
                isCancelled: () =>
                    _cancelRequested || _prefetchCancelRequested || _disposed,
              ).then<_PreparedVideo?>((val) => val, onError: (Object _) {
                _prefetchingItem = null;
                _safeNotify();
                return null;
              });
            }
          }

          updateItem(
            i,
            progressItems[i].copyWith(
              stage: YoutubeVideoStage.uploading,
              fraction: 0,
              clearBytes: true,
            ),
          );

          final (TransferTask task, Future<void> done) =
              (encryptEnabled && masterSecret != null)
                  ? vault.enqueueEncryptedUpload(
                      prepared.outputFile,
                      prepared.vaultPath,
                      masterSecret: masterSecret,
                    )
                  : vault.enqueueUpload(
                      prepared.outputFile,
                      prepared.vaultPath,
                      restartable: false,
                    );

          _activeUploadTask = task;
          _activeUploadQueue = vault.queue;
          final progressSub = task.progress.listen((frac) {
            if (_disposed) return;
            updateItem(
              i,
              progressItems[i].copyWith(
                stage: YoutubeVideoStage.uploading,
                fraction: frac,
                bytesDone: task.lastStats.bytesDone > 0
                    ? task.lastStats.bytesDone
                    : null,
                bytesTotal: task.lastStats.bytesTotal > 0
                    ? task.lastStats.bytesTotal
                    : task.totalBytes,
                uploaderLabel: task.uploaderLabel,
                uploaderType: task.uploaderType,
              ),
            );
          });
          try {
            await done;
          } finally {
            await progressSub.cancel();
            if (identical(_activeUploadTask, task)) {
              _activeUploadTask = null;
              _activeUploadQueue = null;
            }
          }

          if (task.status == TransferStatus.cancelled || _cancelRequested) {
            break;
          }
          if (task.status != TransferStatus.done) {
            throw task.error ?? StateError('Upload failed for ${video.title}');
          }

          final savedPath =
              encryptEnabled ? '${prepared.vaultPath}.tvenc' : prepared.vaultPath;
          await _accountDb.upsertYoutubeSyncedVideo(YoutubeSyncedVideoRecord(
            playlistId: dbPlaylistId,
            videoId: video.videoId,
            title: video.title,
            vaultPath: savedPath,
            status: YoutubeSyncedVideoStatus.synced,
            syncedAt: DateTime.now().toUtc(),
          ));
          completed++;
          updateItem(
            i,
            progressItems[i].copyWith(
              stage: YoutubeVideoStage.synced,
              fraction: 1,
              clearBytes: true,
              uploaderLabel: task.uploaderLabel,
              uploaderType: task.uploaderType,
            ),
          );
        } on YoutubeCancelledException {
          break;
        } on TransferCancelledException {
          break;
        } catch (e) {
          debugPrint('[YoutubeSync] Failed ${video.videoId}: $e');
          final errMsg = _summarizeError(e);
          firstError ??= errMsg;
          failed++;
          await _accountDb.upsertYoutubeSyncedVideo(YoutubeSyncedVideoRecord(
            playlistId: dbPlaylistId,
            videoId: video.videoId,
            title: video.title,
            vaultPath: vaultPath,
            status: YoutubeSyncedVideoStatus.failed,
            error: errMsg,
            syncedAt: DateTime.now().toUtc(),
          ));
          updateItem(
            i,
            progressItems[i].copyWith(
              stage: YoutubeVideoStage.failed,
              clearBytes: true,
              error: errMsg,
            ),
          );
        } finally {
          if (prepared != null) {
            await _deleteDirSafe(prepared.workDir);
          }
        }
      }
    } finally {
      // Wait for any in-flight prefetch to finish and clean up its temp dir.
      if (prefetchedFuture != null) {
        _prefetchCancelRequested = true;
        try {
          final leftover = await prefetchedFuture;
          if (leftover != null) {
            await _deleteDirSafe(leftover.workDir);
          }
        } catch (_) {}
        _prefetchingItem = null;
      }
      await _setWakelock(false);
      emit(running: false);
    }

    return (
      completed: completed,
      failed: failed,
      skipped: skipped,
      firstError: firstError,
      items: List<YoutubeActiveVideoProgress>.unmodifiable(progressItems),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelRequested = true;
    _prefetchCancelRequested = true;
    final task = _activeUploadTask;
    final queue = _activeUploadQueue;
    if (task != null && queue != null && task.canCancel) {
      queue.cancel(task.id);
    }
    for (final entry in _pendingQueue) {
      entry.cancelRequested = true;
      entry.current = entry.current.copyWith(
        status: YoutubeSyncJobStatus.cancelled,
        completedAt: DateTime.now().toUtc(),
      );
      if (!entry.done.isCompleted) entry.done.complete();
    }
    _pendingQueue.clear();
    _jobsById.clear();
    engine.dispose();
    super.dispose();
  }
}
