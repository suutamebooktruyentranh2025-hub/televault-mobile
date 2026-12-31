import 'dart:async';

import '../utils/flood_wait.dart';

enum TransferKind { upload, download, batch }

enum TransferStatus { queued, running, paused, done, failed, cancelled }

typedef ProgressReporter = void Function(double fraction, {int? bytesDone, int? bytesTotal});
typedef TaskBody = Future<void> Function(ProgressReporter report);
typedef TransferStatusCallback = void Function(TransferTask task);

class TransferProgressInfo {
  final double fraction;
  final int bytesDone;
  final int bytesTotal;
  final double bytesPerSecond;
  final Duration? eta;

  const TransferProgressInfo({
    required this.fraction,
    required this.bytesDone,
    required this.bytesTotal,
    required this.bytesPerSecond,
    this.eta,
  });

  static const empty = TransferProgressInfo(
    fraction: 0,
    bytesDone: 0,
    bytesTotal: 0,
    bytesPerSecond: 0,
  );
}

class _ProgressTracker {
  static const _alpha = 0.3;
  double _emaSpeed = 0;
  DateTime? _lastAt;
  int _lastBytes = 0;

  TransferProgressInfo update(int bytesDone, int bytesTotal) {
    final now = DateTime.now();
    if (_lastAt != null && bytesDone > _lastBytes) {
      final dt = now.difference(_lastAt!).inMicroseconds / 1e6;
      if (dt >= 0.25) {
        final instant = (bytesDone - _lastBytes) / dt;
        _emaSpeed = _alpha * instant + (1 - _alpha) * _emaSpeed;
        _lastAt = now;
        _lastBytes = bytesDone;
      }
    } else if (_lastAt != null &&
        bytesDone == _lastBytes &&
        now.difference(_lastAt!).inMilliseconds >= 3000) {
      _emaSpeed = 0;
      _lastAt = now;
    } else if (_lastAt == null) {
      _lastAt = now;
      _lastBytes = bytesDone;
    }

    final fraction = bytesTotal > 0 ? (bytesDone / bytesTotal).clamp(0.0, 1.0) : 0.0;
    Duration? eta;
    if (_emaSpeed > 0 && bytesTotal > bytesDone) {
      eta = Duration(seconds: ((bytesTotal - bytesDone) / _emaSpeed).round().clamp(1, 86400));
    }
    return TransferProgressInfo(
      fraction: fraction,
      bytesDone: bytesDone,
      bytesTotal: bytesTotal,
      bytesPerSecond: _emaSpeed,
      eta: eta,
    );
  }

  void reset() {
    _emaSpeed = 0;
    _lastAt = null;
    _lastBytes = 0;
  }
}

class TransferCancelledException implements Exception {
  const TransferCancelledException();
}

class TransferTask {
  final String id;
  final TransferKind kind;
  final String label;
  TaskBody run;
  /// False for work that requires a fresh user-supplied key after completion.
  final bool restartable;
  bool _committed = false;
  bool get committed => _committed;
  bool get canRetry => restartable && !_committed && status == TransferStatus.failed;

  /// A confirmed send or verified file is now being published to the index.
  void markCommitted() {
    throwIfCancelled();
    _committed = true;
  }

  /// Metadata for retry / restore after app restart.
  final String? localPath;
  final String? destPath;
  final int? messageId;
  int? totalBytes;
  int? persistId;

  TransferStatusCallback? onStatusChange;
  void Function()? onRetry;
  void Function()? onResume;

  TransferStatus status = TransferStatus.queued;
  Object? error;
  final _cancelled = Completer<void>();

  bool get canCancel => !_committed && (status == TransferStatus.queued ||
      status == TransferStatus.running || status == TransferStatus.paused);

  void _cancel() {
    if (!canCancel) return;
    status = TransferStatus.cancelled;
    _cancelled.complete();
  }

  void throwIfCancelled() {
    if (status == TransferStatus.cancelled) throw const TransferCancelledException();
  }

  /// Stop waiting even if the underlying operation will only finish later.
  Future<T> waitFor<T>(Future<T> operation) => Future.any([
    operation,
    _cancelled.future.then<T>((_) => throw const TransferCancelledException()),
  ]);

  final _progress = StreamController<double>.broadcast();
  final _stats = StreamController<TransferProgressInfo>.broadcast();
  final _tracker = _ProgressTracker();
  bool _disposed = false;

  Stream<double> get progress => _progress.stream;
  Stream<TransferProgressInfo> get stats => _stats.stream;
  double lastProgress = 0;
  DateTime? lastProgressAt;
  TransferProgressInfo lastStats = TransferProgressInfo.empty;
  String? uploaderLabel;
  String? uploaderType;

  TransferTask({
    required this.id,
    required this.kind,
    required this.label,
    required this.run,
    this.restartable = true,
    this.localPath,
    this.destPath,
    this.messageId,
    this.totalBytes,
    this.persistId,
    this.onStatusChange,
    this.onRetry,
    this.onResume,
  });

  void _report(double f, {int? bytesDone, int? bytesTotal}) {
    if (_disposed || status != TransferStatus.running) return;
    lastProgress = f;
    lastProgressAt = DateTime.now();
    if (!_progress.isClosed) _progress.add(f);
    final total = bytesTotal ?? totalBytes ?? 0;
    final done = bytesDone ?? (total > 0 ? (total * f).round() : 0);
    if (total > 0) {
      lastStats = _tracker.update(done, total);
      if (!_stats.isClosed) _stats.add(lastStats);
    }
  }

  void resetForRetry() {
    error = null;
    lastProgress = 0;
    lastProgressAt = null;
    lastStats = TransferProgressInfo.empty;
    uploaderLabel = null;
    uploaderType = null;
    _tracker.reset();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _progress.close();
    _stats.close();
  }
}

class TransferQueue {
  int maxConcurrent;
  final bool independentDirections;
  final Duration baseBackoff;
  final int maxAttempts;
  final Duration Function(int seconds)? floodDelayOverride;
  TransferStatusCallback? onStatusChange;

  final _waiting = <(TransferTask, Completer<void>)>[];
  final _activeCompleters = <Completer<void>>{};
  final _pausedKinds = <TransferKind>{};
  final _runningByKind = <TransferKind, int>{};
  DateTime? _floodWaitUntil;
  Timer? _floodTimer;
  final tasks = <TransferTask>[];
  int _running = 0;
  int _epoch = 0;
  bool _disposed = false;

  final changes = StreamController<void>.broadcast();

  TransferQueue({
    this.maxConcurrent = 2,
    this.independentDirections = false,
    this.baseBackoff = const Duration(seconds: 2),
    this.maxAttempts = 3,
    this.floodDelayOverride,
    this.onStatusChange,
  });

  bool isKindPaused(TransferKind kind) => _pausedKinds.contains(kind);

  DateTime? get floodWaitUntil => _floodWaitUntil;

  Duration? get floodWaitRemaining {
    final until = _floodWaitUntil;
    if (until == null) return null;
    final rem = until.difference(DateTime.now());
    return rem.isNegative || rem == Duration.zero ? null : rem;
  }

  double _activeSpeedFor(TransferTask task, DateTime now) {
    final lastAt = task.lastProgressAt;
    if (lastAt == null || now.difference(lastAt).inMilliseconds >= 3000) {
      return 0;
    }
    return task.lastStats.bytesPerSecond;
  }

  double get uploadBytesPerSecond {
    final now = DateTime.now();
    return tasks
        .where((t) => t.kind == TransferKind.upload && t.status == TransferStatus.running)
        .fold<double>(0, (sum, t) => sum + _activeSpeedFor(t, now));
  }

  double get downloadBytesPerSecond {
    final now = DateTime.now();
    return tasks
        .where((t) => t.kind == TransferKind.download && t.status == TransferStatus.running)
        .fold<double>(0, (sum, t) => sum + _activeSpeedFor(t, now));
  }

  bool get hasActiveTasks => tasks.any(
        (t) => t.status == TransferStatus.queued || t.status == TransferStatus.running,
      );

  /// Pauses queued tasks of [kind] while keeping their awaiting completers alive.
  void pauseKind(TransferKind kind) {
    if (_disposed) return;
    _pausedKinds.add(kind);
    for (final (task, _) in _waiting) {
      if (task.kind == kind && task.status == TransferStatus.queued) {
        task.status = TransferStatus.paused;
        _notify(task);
      }
    }
    if (!changes.isClosed) changes.add(null);
  }

  /// Resumes paused tasks of [kind] and starts pumping eligible queued tasks.
  void resumeKind(TransferKind kind) {
    if (_disposed) return;
    _pausedKinds.remove(kind);
    final waitingIds = <String>{};
    for (final (task, _) in _waiting) {
      if (task.kind == kind) {
        waitingIds.add(task.id);
        if (task.status == TransferStatus.paused) {
          task.status = TransferStatus.queued;
          _notify(task);
        }
      }
    }
    final standalonePaused = tasks
        .where((t) =>
            t.kind == kind &&
            t.status == TransferStatus.paused &&
            !waitingIds.contains(t.id))
        .toList();
    for (final t in standalonePaused) {
      if (t.onResume != null) {
        t.onResume!();
      } else {
        unawaited(startTask(t));
      }
    }
    if (!changes.isClosed) changes.add(null);
    _pump();
  }

  void _setFloodWait(Duration duration) {
    _floodTimer?.cancel();
    _floodWaitUntil = DateTime.now().add(duration);
    if (duration > Duration.zero) {
      _floodTimer = Timer(duration, () {
        _floodWaitUntil = null;
        _floodTimer = null;
        if (!_disposed && !changes.isClosed) changes.add(null);
      });
    } else {
      _floodWaitUntil = null;
      _floodTimer = null;
    }
    if (!_disposed && !changes.isClosed) changes.add(null);
  }

  void _clearFloodWait() {
    _floodTimer?.cancel();
    _floodTimer = null;
    _floodWaitUntil = null;
  }

  Future<void> _cancellableDelay(TransferTask task, Duration duration) async {
    if (duration <= Duration.zero || _disposed) return;
    final completer = Completer<void>();
    final timer = Timer(duration, completer.complete);
    try {
      await task.waitFor(completer.future);
    } on TransferCancelledException {
      // The retry loop checks the task state before starting another attempt.
    } finally {
      timer.cancel();
    }
  }

  void cancelKind(TransferKind kind) {
    if (_disposed) return;
    _pausedKinds.remove(kind);
    _cancelTasks(tasks.where((t) => t.kind == kind));
  }

  void cancel(String taskId) => _cancelTasks(tasks.where((t) => t.id == taskId));

  void cancelGroup(Set<TransferTask> group) => _cancelTasks(tasks.where(group.contains));

  void _cancelTasks(Iterable<TransferTask> selection) {
    if (_disposed) return;
    final targets = selection.where((t) => t.canCancel).toSet();
    _waiting.removeWhere((item) {
      if (!targets.contains(item.$1)) return false;
      if (!item.$2.isCompleted) item.$2.complete();
      return true;
    });
    for (final task in targets) {
      task._cancel();
      _notify(task);
    }
    for (final kind in targets.map((t) => t.kind).toSet()) {
      if (!tasks.any((t) => t.kind == kind && t.canCancel)) {
        _pausedKinds.remove(kind);
      }
    }
    if (!changes.isClosed) changes.add(null);
    _pump();
  }

  /// Retries all failed tasks of [kind].
  void retryFailedKind(TransferKind kind) {
    if (_disposed) return;
    _pausedKinds.remove(kind);
    final failed = tasks
        .where((t) => t.kind == kind && t.canRetry)
        .toList();
    for (final t in failed) {
      if (t.onRetry != null) {
        t.onRetry!();
      } else {
        unawaited(startTask(t));
      }
    }
  }

  Future<void> add(TransferTask task, {Future<void> Function()? prepare}) {
    if (_disposed) return Future.value();
    tasks.add(task);
    if (prepare == null) return _schedule(task);
    return _prepare(task, prepare);
  }

  Future<void> _prepare(TransferTask task, Future<void> Function() prepare) async {
    // Make the task cancellable while its SQLite record is being created.
    _notify(task);
    try {
      await prepare();
    } catch (error) {
      if (task.status == TransferStatus.cancelled) return;
      task.error = error;
      task.status = TransferStatus.failed;
      _notify(task);
      return;
    }
    if (task.status == TransferStatus.cancelled) return;
    if (isKindPaused(task.kind)) task.status = TransferStatus.paused;
    return _schedule(task);
  }

  Future<void> _schedule(TransferTask task) {
    final completer = Completer<void>();
    _waiting.add((task, completer));
    _notify(task);
    _pump();
    return completer.future;
  }

  /// Khôi phục task từ SQLite — không tự chạy (queued → paused; failed giữ nguyên).
  void restorePaused(TransferTask task) {
    if (_disposed) return;
    if (task.status == TransferStatus.queued) {
      task.status = TransferStatus.paused;
    }
    tasks.add(task);
    if (!changes.isClosed) changes.add(null);
  }

  /// Bắt đầu task đã pause hoặc retry task failed (đã reset status).
  Future<void> startTask(TransferTask task) {
    if (_disposed) return Future.value();
    if (task.status == TransferStatus.failed && !task.canRetry) return Future.value();
    final existingIdx = _waiting.indexWhere((item) => item.$1.id == task.id);
    if (existingIdx != -1) {
      final (existingTask, existingCompleter) = _waiting[existingIdx];
      if (existingTask.status == TransferStatus.paused) {
        _pausedKinds.remove(existingTask.kind);
        existingTask.status = TransferStatus.queued;
        _notify(existingTask);
      }
      _pump();
      return existingCompleter.future;
    }
    if (task.status == TransferStatus.paused || task.status == TransferStatus.failed) {
      task.resetForRetry();
      task.status = TransferStatus.queued;
      final completer = Completer<void>();
      _waiting.add((task, completer));
      _notify(task);
      _pump();
      return completer.future;
    }
    if (task.status == TransferStatus.queued) {
      final completer = Completer<void>();
      _waiting.add((task, completer));
      _pump();
      return completer.future;
    }
    return Future.value();
  }

  void removeTask(String taskId) {
    final removedWaiting = <(TransferTask, Completer<void>)>[];
    _waiting.removeWhere((item) {
      if (item.$1.id == taskId) {
        removedWaiting.add(item);
        return true;
      }
      return false;
    });
    for (final (task, completer) in removedWaiting) {
      if (task.status == TransferStatus.queued ||
          task.status == TransferStatus.paused) {
        task.status = TransferStatus.cancelled;
      }
      if (!completer.isCompleted) completer.complete();
    }
    final removedTasks = tasks.where((t) => t.id == taskId).toList();
    tasks.removeWhere((t) => t.id == taskId);
    for (final t in removedTasks) {
      t.onStatusChange = null;
      t.onRetry = null;
      t.onResume = null;
      if (t.status != TransferStatus.running) {
        t.dispose();
      }
    }
    if (!changes.isClosed) changes.add(null);
  }

  void clearFinished() {
    final toRemove = tasks
        .where((t) =>
            t.status == TransferStatus.done ||
            t.status == TransferStatus.cancelled ||
            t.status == TransferStatus.failed)
        .toList();
    tasks.removeWhere((t) =>
        t.status == TransferStatus.done ||
        t.status == TransferStatus.cancelled ||
        t.status == TransferStatus.failed);
    for (final t in toRemove) {
      t.onStatusChange = null;
      t.onRetry = null;
      t.onResume = null;
      t.dispose();
    }
    if (!changes.isClosed) changes.add(null);
  }

  /// Cancels and clears all tasks (e.g., on account switch or sign-out) without
  /// closing [changes] so the queue can be reused for the next session.
  void reset() {
    _epoch++;
    _running = 0;
    _runningByKind.clear();
    _pausedKinds.clear();
    _clearFloodWait();
    while (_waiting.isNotEmpty) {
      final (task, completer) = _waiting.removeAt(0);
      if (task.status == TransferStatus.queued || task.status == TransferStatus.paused) {
        task.status = TransferStatus.cancelled;
      }
      if (!completer.isCompleted) completer.complete();
    }
    for (final completer in _activeCompleters) {
      if (!completer.isCompleted) completer.complete();
    }
    _activeCompleters.clear();
    for (final t in tasks) {
      t.onStatusChange = null;
      t.onRetry = null;
      t.onResume = null;
      if (t.status == TransferStatus.running || t.status == TransferStatus.queued) {
        t._cancel();
      }
      if (t.status != TransferStatus.running) {
        t.dispose();
      }
    }
    tasks.clear();
    if (!changes.isClosed) changes.add(null);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    reset();
    changes.close();
  }

  void notifyTaskChanged(TransferTask task) {
    if (!_disposed) _notify(task);
  }

  void _notify(TransferTask task) {
    if (!changes.isClosed) changes.add(null);
    task.onStatusChange?.call(task);
    onStatusChange?.call(task);
  }

  void _pump() {
    if (_disposed) return;
    while (_waiting.isNotEmpty) {
      if (!independentDirections && _running >= maxConcurrent) break;
      // Find next runnable queued task whose direction is not paused (and has
      // an available slot when directions run independently).
      final nextIdx = _waiting.indexWhere(
        (item) =>
            item.$1.status == TransferStatus.queued &&
            !_pausedKinds.contains(item.$1.kind) &&
            (!independentDirections ||
                (_runningByKind[item.$1.kind] ?? 0) < maxConcurrent),
      );
      if (nextIdx == -1) break;

      final (task, completer) = _waiting.removeAt(nextIdx);
      final taskEpoch = _epoch;
      _running++;
      _runningByKind[task.kind] = (_runningByKind[task.kind] ?? 0) + 1;
      _activeCompleters.add(completer);
      _execute(task, taskEpoch).whenComplete(() {
        _activeCompleters.remove(completer);
        if (!completer.isCompleted) completer.complete();
        if (taskEpoch != _epoch) {
          task.dispose();
          return;
        }
        _running--;
        final kindCount = (_runningByKind[task.kind] ?? 1) - 1;
        if (kindCount <= 0) {
          _runningByKind.remove(task.kind);
        } else {
          _runningByKind[task.kind] = kindCount;
        }
        if (!_disposed) {
          if (task.status != TransferStatus.cancelled) _notify(task);
          _pump();
        }
      });
    }
  }

  Future<void> _execute(TransferTask task, int taskEpoch) async {
    task.status = TransferStatus.running;
    _notify(task);
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (_disposed || taskEpoch != _epoch || task.status == TransferStatus.cancelled) {
        task.status = TransferStatus.cancelled;
        return;
      }
      try {
        await task.waitFor(task.run(task._report));
        if (_disposed || taskEpoch != _epoch || task.status == TransferStatus.cancelled) {
          task.status = TransferStatus.cancelled;
          return;
        }
        task.status = TransferStatus.done;
        return;
      } catch (e) {
        if (_disposed || taskEpoch != _epoch || task.status == TransferStatus.cancelled) {
          task.status = TransferStatus.cancelled;
          return;
        }
        task.error = e;
        if (task.committed) {
          task.status = TransferStatus.failed;
          return;
        }
        final floodSec = parseFloodWaitSeconds(e);
        if (floodSec != null) {
          final waitSec = floodSec + kFloodWaitBufferSeconds;
          if (floodSec > kFloodWaitPauseThresholdSeconds) {
            _setFloodWait(Duration(seconds: waitSec));
            pauseKind(task.kind);
            task.status = task.restartable ? TransferStatus.paused : TransferStatus.failed;
            if (!task.restartable && !_waiting.any((item) => item.$1.kind == task.kind)) {
              _pausedKinds.remove(task.kind);
            }
            return;
          }
          if (attempt == maxAttempts) {
            task.status = TransferStatus.failed;
            return;
          }
          final delay = floodDelayOverride != null
              ? floodDelayOverride!(waitSec)
              : Duration(seconds: waitSec);
          _setFloodWait(delay);
          await _cancellableDelay(task, delay);
          continue;
        }
        if (attempt == maxAttempts) {
          task.status = TransferStatus.failed;
          return;
        }
        await _cancellableDelay(task, baseBackoff * attempt);
      }
    }
  }
}
