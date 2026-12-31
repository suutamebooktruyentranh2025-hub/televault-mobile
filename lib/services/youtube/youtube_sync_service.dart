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
import 'youtube_engine.dart';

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

class YoutubeSyncService extends ChangeNotifier {
  final IndexDb _accountDb;
  final YoutubeDownloaderEngine engine;
  final MediaMuxer muxer;
  final Future<Directory> Function() _stagingRootProvider;
  final Future<VaultService?> Function(int chatId) _resolveVault;
  final Future<Uint8List?> Function(int chatId)? _resolveMasterSecret;
  final bool _enableWakelock;

  List<YoutubePlaylistSummary> _playlists = const [];
  YoutubeSyncRunState? _activeRun;
  bool _starting = false;
  bool _pauseRequested = false;
  bool _cancelRequested = false;
  TransferTask? _activeUploadTask;
  TransferQueue? _activeUploadQueue;
  bool _disposed = false;

  YoutubeSyncService({
    required IndexDb accountDb,
    required this.engine,
    required this.muxer,
    required Future<Directory> Function() stagingRootProvider,
    required Future<VaultService?> Function(int chatId) resolveVault,
    Future<Uint8List?> Function(int chatId)? resolveMasterSecret,
    bool enableWakelock = false,
  })  : _accountDb = accountDb,
        _stagingRootProvider = stagingRootProvider,
        _resolveVault = resolveVault,
        _resolveMasterSecret = resolveMasterSecret,
        _enableWakelock = enableWakelock;

  List<YoutubePlaylistSummary> get playlists => _playlists;
  YoutubeSyncRunState? get activeRun => _activeRun;
  bool get isRunning => _starting || _activeRun?.running == true;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  /// Loads saved playlists from DB and removes orphaned temp staging dirs.
  Future<void> init() async {
    await _sweepStagingRoot();
    await refreshPlaylists();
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
    final normalized = record.copyWith(
      destFolder: normalizeYoutubeDestFolder(record.destFolder),
    );
    await _accountDb.upsertYoutubePlaylist(normalized);
    await refreshPlaylists();
    return normalized;
  }

  Future<void> removePlaylist(String playlistId) async {
    if (_activeRun?.playlistId == playlistId && isRunning) {
      cancelSync();
    }
    await _accountDb.deleteYoutubePlaylist(playlistId);
    await refreshPlaylists();
  }

  /// Requests pause-between-videos: finishes the current in-flight video then stops.
  void pauseSync() {
    if (!isRunning) return;
    _pauseRequested = true;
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
      _safeNotify();
    }
  }

  /// Cancels the active sync run immediately and aborts any active upload.
  void cancelSync() {
    if (!isRunning) return;
    _cancelRequested = true;
    final task = _activeUploadTask;
    final queue = _activeUploadQueue;
    if (task != null && queue != null && task.canCancel) {
      queue.cancel(task.id);
    }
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

  Future<void> syncPlaylist(
    String playlistId, {
    bool retryFailedOnly = false,
  }) async {
    if (isRunning) {
      throw StateError('A YouTube sync is already running');
    }
    _starting = true;
    _pauseRequested = false;
    _cancelRequested = false;
    Uint8List? masterSecret;
    try {
      final playlist = await _accountDb.getYoutubePlaylist(playlistId);
      if (playlist == null) {
        throw StateError('Playlist not found: $playlistId');
      }

      final vault = await _resolveVault(playlist.targetChatId);
      if (vault == null) {
        throw StateError('Target vault is unavailable or read-only');
      }

      if (playlist.encryptEnabled) {
        masterSecret = await _resolveMasterSecret?.call(playlist.targetChatId);
        if (masterSecret == null || _cancelRequested || _disposed) {
          return; // User cancelled passphrase unlock or sync.
        }
      }

      final fetched = await engine.fetchPlaylistVideos(playlistId);
      if (_cancelRequested || _disposed) return;
      final syncedIds = await _accountDb.getSyncedYoutubeVideoIds(playlistId);
      final existingVaultIds = <String>{};
      final existingEntries = await vault.db.getAll();
      final folderPrefix = normalizeYoutubeDestFolder(playlist.destFolder);
      final idRe = RegExp(r'\[([\w\-]{6,})\]');
      for (final e in existingEntries) {
        if (e.isDir || !e.path.startsWith(folderPrefix)) continue;
        final m = idRe.firstMatch(e.name);
        if (m != null) existingVaultIds.add(m.group(1)!);
      }

      Set<String>? retryIds;
      if (retryFailedOnly) {
        final rows = await _accountDb.listYoutubeSyncedVideos(playlistId);
        retryIds = {
          for (final r in rows)
            if (r.status == YoutubeSyncedVideoStatus.failed) r.videoId,
        };
      }

      final toProcess = fetched.where((v) {
        if (retryIds != null) return retryIds.contains(v.videoId);
        return !syncedIds.contains(v.videoId) &&
            !existingVaultIds.contains(v.videoId);
      }).toList(growable: false);

      await _runBatch(
        playlistId: playlistId,
        playlistTitle: playlist.title,
        destFolder: folderPrefix,
        preferredHeight: playlist.preferredQuality,
        encryptEnabled: playlist.encryptEnabled,
        masterSecret: masterSecret,
        vault: vault,
        videos: toProcess,
      );

      if (!_cancelRequested && !_pauseRequested && !_disposed) {
        await _accountDb.upsertYoutubePlaylist(
          playlist.copyWith(lastSyncedAt: DateTime.now().toUtc()),
        );
      }
      await refreshPlaylists();
    } finally {
      _starting = false;
      masterSecret?.fillRange(0, masterSecret.length, 0);
    }
  }

  Future<void> importSingleVideo({
    required YoutubeVideoItem video,
    required String destFolder,
    required int targetChatId,
    int preferredQuality = 1080,
    bool encryptEnabled = false,
  }) async {
    if (isRunning) {
      throw StateError('A YouTube sync is already running');
    }
    _starting = true;
    _pauseRequested = false;
    _cancelRequested = false;
    Uint8List? masterSecret;
    try {
      final vault = await _resolveVault(targetChatId);
      if (vault == null) {
        throw StateError('Target vault is unavailable or read-only');
      }

      if (encryptEnabled) {
        masterSecret = await _resolveMasterSecret?.call(targetChatId);
        if (masterSecret == null || _cancelRequested || _disposed) {
          return;
        }
      }

      await _runBatch(
        playlistId: kYoutubeSinglePlaylistId,
        playlistTitle: video.title,
        destFolder: normalizeYoutubeDestFolder(destFolder),
        preferredHeight: preferredQuality,
        encryptEnabled: encryptEnabled,
        masterSecret: masterSecret,
        vault: vault,
        videos: [video],
      );
      await refreshPlaylists();
    } finally {
      _starting = false;
      masterSecret?.fillRange(0, masterSecret.length, 0);
    }
  }

  Future<void> _runBatch({
    required String playlistId,
    required String playlistTitle,
    required String destFolder,
    required int preferredHeight,
    required bool encryptEnabled,
    required Uint8List? masterSecret,
    required VaultService vault,
    required List<YoutubeVideoItem> videos,
  }) async {
    final progressItems = videos
        .map((v) => YoutubeActiveVideoProgress(
              videoId: v.videoId,
              title: v.title,
              stage: YoutubeVideoStage.queued,
            ))
        .toList();

    var completed = 0;
    var failed = 0;
    var skipped = 0;

    void emit({bool running = true}) {
      _activeRun = YoutubeSyncRunState(
        playlistId: playlistId,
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
        items: List.unmodifiable(progressItems),
      );
      _safeNotify();
    }

    void updateItem(int idx, YoutubeActiveVideoProgress next) {
      progressItems[idx] = next;
      emit();
    }

    await _setWakelock(true);
    emit(running: true);

    try {
      final stagingRoot = await _stagingRootProvider();
      for (var i = 0; i < videos.length; i++) {
        if (_cancelRequested || _pauseRequested || _disposed) break;
        final video = videos[i];
        final fileName = buildYoutubeVideoFileName(video.title, video.videoId);
        final vaultPath = '$destFolder$fileName';
        final workDir = Directory(p.join(stagingRoot.path, video.videoId));

        try {
          await workDir.create(recursive: true);
          updateItem(
            i,
            progressItems[i].copyWith(
              stage: YoutubeVideoStage.downloading,
              fraction: 0,
            ),
          );

          final plan = await engine.resolveDownloadPlan(
            video.videoId,
            preferredHeight: preferredHeight,
          );
          if (_cancelRequested || _disposed) break;

          final totalBytes = plan.totalBytes > 0 ? plan.totalBytes : 1;
          var videoBytes = 0;
          var audioBytes = 0;

          void reportDl() {
            final received = videoBytes + audioBytes;
            final frac = (received / totalBytes).clamp(0.0, 1.0);
            updateItem(
              i,
              progressItems[i].copyWith(
                stage: YoutubeVideoStage.downloading,
                fraction: frac,
                bytesDone: received,
                bytesTotal: plan.totalBytes > 0 ? plan.totalBytes : null,
              ),
            );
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
                  updateItem(
                    i,
                    progressItems[i].copyWith(
                      stage: YoutubeVideoStage.downloading,
                      fraction: frac,
                      clearBytes: true,
                    ),
                  );
                }
              },
              isCancelled: () => _cancelRequested || _disposed,
            );
          } else {
            // Download video then audio sequentially so Android clients do not
            // reject concurrent streams from the same manifest with HTTP 403.
            await engine.downloadStreamToFile(
              plan.videoStream,
              videoTrackFile,
              onProgress: (r, _) {
                videoBytes = r;
                reportDl();
              },
              isCancelled: () => _cancelRequested || _disposed,
            );
            if (_cancelRequested || _disposed) break;
            await engine.downloadStreamToFile(
              plan.audioStream!,
              audioTrackFile,
              onProgress: (r, _) {
                audioBytes = r;
                reportDl();
              },
              isCancelled: () => _cancelRequested || _disposed,
            );
            if (_cancelRequested || _disposed) break;

            updateItem(
              i,
              progressItems[i].copyWith(
                stage: YoutubeVideoStage.muxing,
                fraction: 0,
                clearBytes: true,
              ),
            );
            await muxer.muxMp4(
              videoPath: videoTrackFile.path,
              audioPath: audioTrackFile.path,
              outputPath: muxedOutputFile.path,
            );
            // Release raw tracks immediately to halve peak staging disk usage during upload.
            for (final raw in [videoTrackFile, audioTrackFile]) {
              if (await raw.exists()) {
                try {
                  await raw.delete();
                } catch (_) {}
              }
            }
          }
          if (_cancelRequested || _disposed) break;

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
                      muxedOutputFile,
                      vaultPath,
                      masterSecret: masterSecret,
                    )
                  : vault.enqueueUpload(muxedOutputFile, vaultPath);

          _activeUploadTask = task;
          _activeUploadQueue = vault.queue;
          final progressSub = task.progress.listen((frac) {
            if (_disposed) return;
            updateItem(
              i,
              progressItems[i].copyWith(
                stage: YoutubeVideoStage.uploading,
                fraction: frac,
                bytesDone:
                    task.lastStats.bytesDone > 0 ? task.lastStats.bytesDone : null,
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
              encryptEnabled ? '$vaultPath.tvenc' : vaultPath;
          await _accountDb.upsertYoutubeSyncedVideo(YoutubeSyncedVideoRecord(
            playlistId: playlistId,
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
          failed++;
          await _accountDb.upsertYoutubeSyncedVideo(YoutubeSyncedVideoRecord(
            playlistId: playlistId,
            videoId: video.videoId,
            title: video.title,
            vaultPath: vaultPath,
            status: YoutubeSyncedVideoStatus.failed,
            error: e.toString(),
            syncedAt: DateTime.now().toUtc(),
          ));
          updateItem(
            i,
            progressItems[i].copyWith(
              stage: YoutubeVideoStage.failed,
              clearBytes: true,
              error: e.toString(),
            ),
          );
        } finally {
          if (await workDir.exists()) {
            try {
              await workDir.delete(recursive: true);
            } catch (_) {}
          }
        }
      }
    } finally {
      await _setWakelock(false);
      emit(running: false);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelRequested = true;
    final task = _activeUploadTask;
    final queue = _activeUploadQueue;
    if (task != null && queue != null && task.canCancel) {
      queue.cancel(task.id);
    }
    engine.dispose();
    super.dispose();
  }
}
