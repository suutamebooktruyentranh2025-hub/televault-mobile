import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../utils/cover_picker.dart';
import 'telegram/td_client.dart';

const List<String> _kKnownCoverExts = ['.jpg', '.png', '.webp', '.jpeg'];

class CoverPrefetchProgress {
  final bool running;
  final int? chatId;
  final int total;
  final int processed;
  final int downloaded;
  final int cached;
  final int failed;
  final String currentTitle;
  final bool cancelled;

  const CoverPrefetchProgress({
    required this.running,
    this.chatId,
    required this.total,
    required this.processed,
    required this.downloaded,
    required this.cached,
    required this.failed,
    this.currentTitle = '',
    this.cancelled = false,
  });
}

/// Silent, bounded, on-demand cover thumbnail cache backed by TDLib `downloadFile`.
///
/// Downloads thumbnails directly (preferring `document.thumbnail` over the full
/// image document) without polluting the user-visible `TransferQueue`.
class CoverCacheService {
  final TdSender _td;
  final String _cacheRootPath;
  final int _maxConcurrent;
  final Duration _failureCooldown;
  final Duration _requestTimeout;

  int _active = 0;
  final _waiters = Queue<Completer<void>>();
  final _inFlight = <String, Future<String?>>{};
  final _inFlightCancelChecks = <String, List<bool Function()>>{};
  final _memCache = <String, String>{};
  final _knownDiskMisses = <String>{};
  final _failedUntil = <String, DateTime>{};
  late final String _canonicalRoot = p.canonicalize(_cacheRootPath);
  final StreamController<CoverPrefetchProgress> prefetchProgress =
      StreamController<CoverPrefetchProgress>.broadcast();
  final StreamController<({int chatId, int messageId, String path})> onCoverCached =
      StreamController<({int chatId, int messageId, String path})>.broadcast();
  CoverPrefetchProgress? _currentPrefetch;
  bool _prefetchCancelled = false;
  bool _disposed = false;

  CoverPrefetchProgress? get currentPrefetch => _currentPrefetch;
  bool get isPrefetching => _currentPrefetch?.running == true;

  CoverCacheService({
    required TdSender td,
    required String cacheRootPath,
    int maxConcurrent = 4,
    Duration failureCooldown = const Duration(seconds: 60),
    Duration requestTimeout = const Duration(seconds: 15),
  })  : _td = td,
        _cacheRootPath = p.normalize(cacheRootPath),
        _maxConcurrent = maxConcurrent < 1 ? 1 : maxConcurrent,
        _failureCooldown = failureCooldown,
        _requestTimeout = requestTimeout;

  String _key(int chatId, int messageId) => '$chatId:$messageId';

  String _safeChatSegment(int chatId) => chatId.toString().replaceAll(RegExp(r'[^0-9-]'), '');

  String _destPathFor(int chatId, int messageId, String ext) {
    final safeExt = ext.startsWith('.') ? ext.toLowerCase() : '.$ext'.toLowerCase();
    return p.normalize(p.join(_cacheRootPath, 'tg', _safeChatSegment(chatId), '$messageId$safeExt'));
  }

  bool _isContained(String targetPath) {
    final abs = p.canonicalize(targetPath);
    return p.isWithin(_canonicalRoot, abs);
  }

  /// Zero-I/O memory-only lookup for fast synchronous builds while scrolling.
  String? getMemoryCachedPath(int chatId, int messageId) {
    if (chatId == 0 || messageId <= 0) return null;
    return _memCache[_key(chatId, messageId)];
  }

  bool _allCallersCancelled(String key) {
    final checks = _inFlightCancelChecks[key];
    if (checks == null || checks.isEmpty) return false;
    return checks.every((check) => check());
  }

  String? getCachedPathSync(
    int chatId,
    int messageId, {
    String? existingLocalPath,
  }) {
    if (existingLocalPath != null &&
        existingLocalPath.isNotEmpty &&
        File(existingLocalPath).existsSync()) {
      return existingLocalPath;
    }
    if (chatId == 0 || messageId <= 0) return null;
    final key = _key(chatId, messageId);
    final memo = _memCache[key];
    if (memo != null && File(memo).existsSync()) return memo;
    if (_knownDiskMisses.contains(key)) return null;
    for (final ext in _kKnownCoverExts) {
      final candidate = _destPathFor(chatId, messageId, ext);
      if (_isContained(candidate) && File(candidate).existsSync()) {
        _memCache[key] = candidate;
        _knownDiskMisses.remove(key);
        return candidate;
      }
    }
    _knownDiskMisses.add(key);
    return null;
  }

  Future<String?> _findCachedOnDiskAsync(
    int chatId,
    int messageId, {
    String? existingLocalPath,
  }) async {
    if (existingLocalPath != null &&
        existingLocalPath.isNotEmpty &&
        await File(existingLocalPath).exists()) {
      return existingLocalPath;
    }
    if (chatId == 0 || messageId <= 0) return null;
    final key = _key(chatId, messageId);
    final memo = _memCache[key];
    if (memo != null) {
      if (await File(memo).exists()) return memo;
      _memCache.remove(key);
    }
    if (_knownDiskMisses.contains(key)) return null;
    for (final ext in _kKnownCoverExts) {
      final candidate = _destPathFor(chatId, messageId, ext);
      if (_isContained(candidate) && await File(candidate).exists()) {
        _memCache[key] = candidate;
        _knownDiskMisses.remove(key);
        return candidate;
      }
    }
    _knownDiskMisses.add(key);
    return null;
  }

  Future<String?> getCoverPath({
    required int chatId,
    required int messageId,
    String? existingLocalPath,
    bool Function()? isCancelled,
  }) async {
    if (_disposed || chatId == 0 || messageId <= 0) return null;
    final key = _key(chatId, messageId);

    final memHit = _memCache[key];
    if (memHit != null) return memHit;

    final diskHit = await _findCachedOnDiskAsync(
      chatId,
      messageId,
      existingLocalPath: existingLocalPath,
    );
    if (diskHit != null) return diskHit;
    if (_disposed || (isCancelled?.call() ?? false)) return null;

    final failExp = _failedUntil[key];
    if (failExp != null && DateTime.now().isBefore(failExp)) {
      return null;
    }

    final checks = _inFlightCancelChecks.putIfAbsent(key, () => []);
    checks.add(isCancelled ?? () => false);

    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _fetchWithSlot(chatId, messageId, key);
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(key);
      _inFlightCancelChecks.remove(key);
    }
  }

  Future<void> _acquireSlot() async {
    if (_active < _maxConcurrent) {
      _active++;
      return;
    }
    final c = Completer<void>();
    _waiters.add(c);
    await c.future;
  }

  void _releaseSlot() {
    if (_waiters.isNotEmpty) {
      final next = _waiters.removeFirst();
      next.complete();
    } else {
      _active = (_active - 1).clamp(0, _maxConcurrent);
    }
  }

  Future<String?> _fetchWithSlot(int chatId, int messageId, String key) async {
    if (_disposed || _allCallersCancelled(key)) return null;
    await _acquireSlot();
    try {
      if (_disposed || _allCallersCancelled(key)) return null;
      final path = await _downloadCover(chatId, messageId);
      if (_disposed) return null;
      if (path != null) {
        _memCache[key] = path;
        _knownDiskMisses.remove(key);
        _failedUntil.remove(key);
        if (!onCoverCached.isClosed) {
          onCoverCached.add((chatId: chatId, messageId: messageId, path: path));
        }
        return path;
      }
      _failedUntil[key] = DateTime.now().add(_failureCooldown);
      return null;
    } catch (_) {
      if (_disposed) return null;
      _failedUntil[key] = DateTime.now().add(_failureCooldown);
      return null;
    } finally {
      _releaseSlot();
    }
  }

  int _tdId(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw) ?? -1;
    return -1;
  }

  ({int fileId, String ext})? _extractCoverFile(Map<String, dynamic> msg) {
    final content = msg['content'] as Map<String, dynamic>?;
    if (content?['@type'] != 'messageDocument') return null;
    final doc = content!['document'] as Map<String, dynamic>?;
    if (doc == null) return null;

    // Fast path: prefer Telegram's pre-generated thumbnail file.
    final thumb = doc['thumbnail'] as Map<String, dynamic>?;
    final thumbFile = thumb?['file'] as Map<String, dynamic>?;
    final thumbId = _tdId(thumbFile?['id']);
    if (thumbId > 0) {
      return (fileId: thumbId, ext: '.jpg');
    }

    final file = doc['document'] as Map<String, dynamic>?;
    final fileId = _tdId(file?['id']);
    final size = (file?['size'] as num?)?.toInt() ?? 0;
    final fileName = (doc['file_name'] as String?) ?? '';
    if (fileId <= 0 || size <= 0 || size > kMaxCoverSourceBytes) return null;
    final rawExt = p.extension(fileName).toLowerCase();
    final ext = _kKnownCoverExts.contains(rawExt) ? rawExt : '.jpg';
    return (fileId: fileId, ext: ext);
  }

  Future<void> _cancelDownload(int fileId) async {
    try {
      await _td.send({
        '@type': 'cancelDownloadFile',
        'file_id': fileId,
        'only_if_pending': false,
      });
    } catch (_) {
      // Best-effort cleanup when a cover request times out or fails.
    }
  }

  Future<String?> _downloadCover(int chatId, int messageId) async {
    final msg = await _td
        .send({'@type': 'getMessage', 'chat_id': chatId, 'message_id': messageId})
        .timeout(_requestTimeout);
    final picked = _extractCoverFile(msg);
    if (picked == null) return null;

    String? sourcePath;
    var completed = false;
    _td.acquireDownload(picked.fileId);
    try {
      final dl = await _td.send({
        '@type': 'downloadFile',
        'file_id': picked.fileId,
        'priority': 1,
        'synchronous': true,
      }).timeout(_requestTimeout);

      final local = dl['local'] as Map<String, dynamic>? ?? const {};
      if (local['is_downloading_completed'] == true) {
        sourcePath = local['path'] as String?;
      } else {
        sourcePath = await _waitForDownload(picked.fileId);
      }
      completed = sourcePath != null && sourcePath.isNotEmpty;
    } finally {
      if (_td.releaseDownload(picked.fileId) && !completed) {
        unawaited(_cancelDownload(picked.fileId));
      }
    }

    if (_disposed ||
        sourcePath == null ||
        sourcePath.isEmpty ||
        !File(sourcePath).existsSync()) {
      return null;
    }

    final dest = _destPathFor(chatId, messageId, picked.ext);
    if (!_isContained(dest)) return null;
    final parent = Directory(p.dirname(dest));
    if (!parent.existsSync()) parent.createSync(recursive: true);

    final tmpPath = '$dest.tmp-${DateTime.now().microsecondsSinceEpoch}';
    try {
      await File(sourcePath).copy(tmpPath);
      await File(tmpPath).rename(dest);
      return dest;
    } finally {
      final tmp = File(tmpPath);
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync();
        } catch (_) {}
      }
    }
  }

  Future<String?> _waitForDownload(int fileId) async {
    final completer = Completer<String?>();
    final sub = _td.updates.listen((u) {
      if (u['@type'] != 'updateFile') return;
      final file = u['file'] as Map<String, dynamic>?;
      if (file == null || _tdId(file['id']) != fileId) return;
      final local = file['local'] as Map<String, dynamic>? ?? const {};
      if (local['is_downloading_completed'] == true && !completer.isCompleted) {
        completer.complete(local['path'] as String?);
      }
    });
    try {
      return await completer.future.timeout(_requestTimeout, onTimeout: () => null);
    } finally {
      await sub.cancel();
    }
  }

  void cancelPrefetch() {
    _prefetchCancelled = true;
  }

  Future<CoverPrefetchProgress> prefetchCovers({
    required int chatId,
    required List<CoverPrefetchTarget> targets,
    int concurrency = 4,
  }) async {
    if (_disposed) {
      return CoverPrefetchProgress(
        running: false,
        chatId: chatId,
        total: 0,
        processed: 0,
        downloaded: 0,
        cached: 0,
        failed: 0,
      );
    }
    if (isPrefetching) {
      return _currentPrefetch!;
    }

    final total = targets.length;
    if (total == 0) {
      final summary = CoverPrefetchProgress(
        running: false,
        chatId: chatId,
        total: 0,
        processed: 0,
        downloaded: 0,
        cached: 0,
        failed: 0,
      );
      _currentPrefetch = null;
      if (!prefetchProgress.isClosed) prefetchProgress.add(summary);
      return summary;
    }

    _prefetchCancelled = false;
    var processed = 0;
    var downloaded = 0;
    var cached = 0;
    var failed = 0;
    var currentTitle = '';
    var lastEmitAt = DateTime.fromMillisecondsSinceEpoch(0);

    void emit(bool running, {bool force = false, bool cancelled = false}) {
      final now = DateTime.now();
      if (!force && now.difference(lastEmitAt).inMilliseconds < 100) return;
      lastEmitAt = now;
      final snap = CoverPrefetchProgress(
        running: running,
        chatId: chatId,
        total: total,
        processed: processed,
        downloaded: downloaded,
        cached: cached,
        failed: failed,
        currentTitle: currentTitle,
        cancelled: cancelled,
      );
      _currentPrefetch = running ? snap : null;
      if (!prefetchProgress.isClosed) prefetchProgress.add(snap);
    }

    emit(true, force: true);

    final limit = concurrency.clamp(1, 8).clamp(1, total);
    var cursor = 0;

    Future<void> worker() async {
      while (true) {
        if (_disposed || _prefetchCancelled) return;
        final idx = cursor;
        if (idx >= total) return;
        cursor = idx + 1;

        final item = targets[idx];
        currentTitle = item.folderName;

        final cachedPath = getCachedPathSync(
          chatId,
          item.messageId,
          existingLocalPath: item.localPath,
        );
        if (cachedPath != null) {
          cached++;
          processed++;
          emit(true);
          continue;
        }

        if (_disposed || _prefetchCancelled) return;

        try {
          final resolved = await getCoverPath(
            chatId: chatId,
            messageId: item.messageId,
            existingLocalPath: item.localPath,
          );
          if (resolved != null) {
            downloaded++;
          } else {
            failed++;
          }
        } catch (_) {
          failed++;
        } finally {
          processed++;
          emit(true);
        }
      }
    }

    await Future.wait([for (var i = 0; i < limit; i++) worker()]);

    final cancelled = _prefetchCancelled || _disposed;
    final summary = CoverPrefetchProgress(
      running: false,
      chatId: chatId,
      total: total,
      processed: processed,
      downloaded: downloaded,
      cached: cached,
      failed: failed,
      currentTitle: currentTitle,
      cancelled: cancelled,
    );
    _currentPrefetch = null;
    if (!prefetchProgress.isClosed) prefetchProgress.add(summary);
    return summary;
  }

  void dispose() {
    _disposed = true;
    _prefetchCancelled = true;
    while (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
    }
    _inFlight.clear();
    _inFlightCancelChecks.clear();
    _memCache.clear();
    _knownDiskMisses.clear();
    _failedUntil.clear();
    unawaited(prefetchProgress.close());
    unawaited(onCoverCached.close());
  }
}
