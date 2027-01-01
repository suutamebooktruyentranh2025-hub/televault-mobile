import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../models/vault_entry.dart';
import 'td_client.dart';

/// Random access across Telegram documents. Resolves only the parts touched
/// by the player, including when it probes the end of an MP4 before playback.
class TelegramVideoSource {
  TelegramVideoSource({
    required this.td,
    required this.resolve,
    required this.size,
    required List<VaultFilePart> parts,
    this.previewBudget,
    this.cacheBudget = 64 * 1024 * 1024,
    this.stallKickInterval = const Duration(seconds: 8),
    this.stallTimeout = const Duration(seconds: 45),
  }) : _parts = [...parts]..sort((a, b) => a.offset.compareTo(b.offset)) {
    var end = 0;
    for (final part in _parts) {
      if (part.offset != end || part.size <= 0 || part.size > size - end) {
        throw const FormatException('Invalid video parts');
      }
      end += part.size;
    }
    if (size <= 0 || end != size) {
      throw const FormatException('Incomplete video');
    }
  }

  final TdSender td;
  final Future<int> Function(int messageId) resolve;
  final int size;
  final int cacheBudget;
  final int? previewBudget;
  final Duration stallKickInterval;
  final Duration stallTimeout;
  int _requestedBytes = 0;

  int _reserve(int wanted) {
    final remaining = previewBudget! - _requestedBytes;
    if (remaining <= 0) throw StateError('Thumbnail byte limit reached');
    final count = min(wanted, min(remaining, 512 * 1024));
    _requestedBytes += count;
    return count;
  }

  final List<VaultFilePart> _parts;
  final _ids = <int, Future<int>>{};
  final _files = <int, _Window>{};
  static final _clients = Expando<Map<int, _Window>>();
  bool _closed = false;

  Future<Uint8List> read(
    int offset,
    int count, {
    bool Function()? cancelled,
  }) async {
    bool closed() => _closed || (cancelled?.call() ?? false);
    if (closed()) throw StateError('Closed video');
    if (offset < 0 || count < 0 || offset > size - count) {
      throw RangeError('Invalid range');
    }
    final result = BytesBuilder(copy: false);
    for (final part in _parts) {
      if (count == 0) break;
      if (offset >= part.offset + part.size) continue;
      final start = offset - part.offset;
      final length = min(count, part.size - start);
      final windowSize = cacheBudget.clamp(256 * 1024, 2 * 1024 * 1024);
      late final _Window window;
      late final Uint8List bytes;
      var switchAttempts = 0;
      while (true) {
        final id =
            await (_ids[part.messageId] ??= resolve(part.messageId).catchError((
          Object e,
          StackTrace st,
        ) {
          _ids.remove(part.messageId);
          Error.throwWithStackTrace(e, st);
        }));
        if (closed()) throw StateError('Closed video');
        final windows = _clients[td] ??= {};
        final currentWindow = _files.putIfAbsent(id, () {
          final shared = windows[id] ??= _Window(td, id);
          shared.users++;
          return shared;
        });
        try {
          bytes = await currentWindow.read(
            start,
            length,
            part.size,
            windowSize,
            previewBudget == null ? null : _reserve,
            closed,
            stallKickInterval: stallKickInterval,
            stallTimeout: stallTimeout,
            onStallRefresh: () async {
              final refreshed = await resolve(part.messageId);
              if (!closed()) {
                _ids[part.messageId] = Future<int>.value(refreshed);
              }
              return refreshed;
            },
          );
          window = currentWindow;
          break;
        } on _FileIdChangedException catch (e) {
          if (closed()) throw StateError('Closed video');
          _ids[part.messageId] = Future<int>.value(e.fileId);
          if (++switchAttempts > 3) {
            throw TimeoutException('Video file id changed repeatedly');
          }
        }
      }
      if (closed()) throw StateError('Closed video');
      result.add(bytes);
      offset += length;
      count -= length;
      // Drop old, exclusively streamed documents before retaining new parts.
      if (_files.values.fold<int>(0, (sum, w) => sum + w.cached) >
          cacheBudget) {
        for (final old in _files.values.toList()) {
          if (old != window && old.users == 1) await old.trim();
        }
        if (window.cached > cacheBudget && window.users == 1) {
          await window.trim();
        }
      }
    }
    return result.takeBytes();
  }

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    await Future.wait(
      _files.values.map((window) async {
        if (--window.users != 0) return;
        await window.close();
        if (window.users == 0 && _clients[td]?[window.id] == window) {
          _clients[td]?.remove(window.id);
          td.watchFullDownload(window.id, null);
        }
      }),
    );
  }
}

class _FileIdChangedException implements Exception {
  final int fileId;
  const _FileIdChangedException(this.fileId);
}

/// TDLib maintains one active offset per file. Serialize short reads across
/// players and let a full download take over without changing its offset.
class _Window {
  _Window(this.td, this.id) {
    td.watchFullDownload(id, () {
      _owned = false;
      _requested = false;
    });
  }

  final TdSender td;
  final int id;
  int users = 0;
  int cached = 0;
  bool _owned = false;
  bool _requested = false;
  bool _initialized = false;
  int _start = 0;
  int _end = 0;
  Future<void> _tail = Future.value();

  Future<Map<String, dynamic>> _send(
    String method, [
    Map<String, dynamic> args = const {},
  ]) => td.send({'@type': method, 'file_id': id, ...args});

  Future<T> _awaitBounded<T>(
    Future<T> future,
    Stopwatch timer,
    Duration stallTimeout,
    bool Function() closed,
  ) async {
    if (closed()) throw StateError('Closed video');
    final remaining = stallTimeout - timer.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Video stalled');
    }
    final completer = Completer<T>();
    Timer? cancelPoll;
    Timer? deadlineTimer;

    void finishError(Object error, [StackTrace? stackTrace]) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }

    deadlineTimer = Timer(remaining, () {
      finishError(TimeoutException('Video stalled'));
    });
    cancelPoll = Timer.periodic(const Duration(milliseconds: 25), (_) {
      if (closed()) {
        finishError(StateError('Closed video'));
      }
    });

    future.then(
      (value) {
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        finishError(error, stackTrace);
      },
    );

    try {
      return await completer.future;
    } finally {
      cancelPoll.cancel();
      deadlineTimer.cancel();
    }
  }

  Future<Uint8List> read(
    int start,
    int length,
    int size,
    int windowSize,
    int Function(int)? reserve,
    bool Function() closed, {
    Duration stallKickInterval = const Duration(seconds: 8),
    Duration stallTimeout = const Duration(seconds: 45),
    Future<int?> Function()? onStallRefresh,
  }) {
    final next = _tail.then(
      (_) => _read(
        start,
        length,
        size,
        windowSize,
        reserve,
        closed,
        stallKickInterval: stallKickInterval,
        stallTimeout: stallTimeout,
        onStallRefresh: onStallRefresh,
      ),
    );
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<Uint8List> _read(
    int start,
    int length,
    int size,
    int windowSize,
    int Function(int)? reserve,
    bool Function() closed, {
    required Duration stallKickInterval,
    required Duration stallTimeout,
    Future<int?> Function()? onStallRefresh,
  }) async {
    final output = BytesBuilder(copy: false);
    var offset = start;
    var transientErrors = 0;
    final timer = Stopwatch()..start();
    var lastKickMs = 0;
    var kickCount = 0;
    var wake = Completer<void>();
    final sub = td.updates.listen((event) {
      if (event['@type'] == 'updateFile' &&
          event['file']?['id'] == id &&
          !wake.isCompleted) {
        wake.complete();
      }
    });
    try {
      while (offset < start + length) {
        if (closed()) throw StateError('Closed video');
        if (timer.elapsed > stallTimeout) {
          throw TimeoutException('Video stalled');
        }
        final Map<String, dynamic> file;
        try {
          file = await _send('getFile');
        } on TdException {
          if (++transientErrors > 3 || closed()) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 350 * transientErrors));
          continue;
        } on TimeoutException {
          if (++transientErrors > 3 || closed()) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 350 * transientErrors));
          continue;
        }
        final reportedSize = (file['size'] as int? ?? 0) > 0
            ? file['size'] as int
            : (file['expected_size'] as int? ?? 0);
        if (reportedSize > 0 && reportedSize != size) {
          throw const FormatException('Video size changed');
        }
        final local = file['local'] as Map;
        final complete = local['is_downloading_completed'] == true;
        final downloaded = local['downloaded_size'] as int? ?? 0;
        if (!_initialized) {
          _initialized = true;
          _owned =
              !complete &&
              !td.hasFullDownload(id) &&
              local['is_downloading_active'] != true;
        }
        cached = _owned ? downloaded : 0;
        final int prefix;
        try {
          prefix = complete
              ? size - offset
              : (await _send('getFileDownloadedPrefixSize', {
                      'offset': offset,
                    }))['size']
                    as int;
        } on TdException {
          if (++transientErrors > 3 || closed()) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 350 * transientErrors));
          continue;
        } on TimeoutException {
          if (++transientErrors > 3 || closed()) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 350 * transientErrors));
          continue;
        }
        if (closed()) throw StateError('Closed video');
        final path = local['path'] as String?;
        if (prefix > 0) {
          final take = min(prefix, start + length - offset);
          Uint8List? bytes;
          if (path != null && path.isNotEmpty) {
            try {
              final raf = await File(path).open();
              try {
                await raf.setPosition(offset);
                bytes = await raf.read(take);
              } finally {
                await raf.close();
              }
            } on FileSystemException {
              // The partial file can be renamed by TDLib at completion.
            }
          }
          if (bytes == null || bytes.isEmpty) {
            final count = min(take, 256 * 1024);
            final part = await _send('readFilePart', {
              'offset': offset,
              'count': count,
            });
            bytes = base64Decode(part['data'] as String);
            if (bytes.length != count) {
              throw const FormatException('Short video read');
            }
          }
          output.add(bytes);
          offset += bytes.length;
          timer.reset();
          lastKickMs = 0;
          kickCount = 0;
          continue;
        }
        if (!complete && local['can_be_downloaded'] == false) {
          throw StateError('Video unavailable');
        }
        // The thumbnail decoder must never redirect a foreground stream.
        if (reserve != null && (users > 1 || td.hasFullDownload(id))) {
          throw StateError('Video is already in use');
        }
        if (!td.hasFullDownload(id) &&
            prefix == 0 &&
            _requested &&
            timer.elapsedMilliseconds - lastKickMs >=
                stallKickInterval.inMilliseconds) {
          kickCount++;
          try {
            await _awaitBounded(
              _send('cancelDownloadFile', {'only_if_pending': false}),
              timer,
              stallTimeout,
              closed,
            );
          } on StateError {
            rethrow;
          } on TimeoutException {
            if (closed()) throw StateError('Closed video');
            if (timer.elapsed >= stallTimeout) rethrow;
          } catch (_) {
            // Best-effort cancel so TDLib resets an active stalled download.
          }
          int? refreshedId;
          if (onStallRefresh != null) {
            try {
              refreshedId = await _awaitBounded(
                onStallRefresh(),
                timer,
                stallTimeout,
                closed,
              );
            } on StateError {
              rethrow;
            } on TimeoutException {
              if (closed()) throw StateError('Closed video');
              if (timer.elapsed >= stallTimeout) rethrow;
            } catch (_) {
              // Best-effort file_reference refresh.
            }
          }
          if (closed()) throw StateError('Closed video');
          if (refreshedId != null && refreshedId != id) {
            _requested = false;
            throw _FileIdChangedException(refreshedId);
          }
          if (kickCount >= 2) {
            try {
              await _awaitBounded(
                td.send({
                  '@type': 'setNetworkType',
                  'type': {'@type': 'networkTypeOther'},
                }),
                timer,
                stallTimeout,
                closed,
              );
            } on StateError {
              rethrow;
            } on TimeoutException {
              if (closed()) throw StateError('Closed video');
              if (timer.elapsed >= stallTimeout) rethrow;
            } catch (_) {
              // Best-effort DC socket reset on persistent stall.
            }
          }
          if (closed()) throw StateError('Closed video');
          if (timer.elapsed >= stallTimeout) {
            throw TimeoutException('Video stalled');
          }
          _requested = false;
        }
        if (!td.hasFullDownload(id) &&
            prefix == 0 &&
            (!_requested ||
                offset < _start ||
                offset >= _end ||
                local['is_downloading_active'] == false)) {
          final wanted = min(size - offset, windowSize);
          final amount = reserve?.call(wanted) ?? wanted;
          _start = offset;
          _end = offset + amount;
          _requested = true;
          lastKickMs = timer.elapsedMilliseconds;
          final Map<String, dynamic> response;
          try {
            response = await _send('downloadFile', {
              'priority': reserve == null ? 24 : 1,
              'offset': offset,
              'limit': _end - offset,
              'synchronous': false,
            });
          } on TdException {
            _requested = false;
            if (++transientErrors > 3 || closed()) rethrow;
            await Future<void>.delayed(Duration(milliseconds: 350 * transientErrors));
            continue;
          } on TimeoutException {
            _requested = false;
            if (++transientErrors > 3 || closed()) rethrow;
            await Future<void>.delayed(Duration(milliseconds: 350 * transientErrors));
            continue;
          }
          final state = response['local'] as Map?;
          if (state?['is_downloading_completed'] == true ||
              state?['is_downloading_active'] != false) {
            continue;
          }
        }
        final wakeTimeout = stallKickInterval < const Duration(milliseconds: 250)
            ? stallKickInterval
            : const Duration(milliseconds: 250);
        await wake.future.timeout(wakeTimeout, onTimeout: () {});
        wake = Completer<void>();
      }
      return output.takeBytes();
    } finally {
      // A new seek may fall inside an abandoned window.
      if (closed()) _end = 0;
      await sub.cancel();
    }
  }

  Future<void> trim() {
    final next = _tail.then((_) => _evict());
    _tail = next;
    return next;
  }

  Future<void> _evict() async {
    if (!_owned || cached == 0 || users != 1 || td.hasFullDownload(id)) return;
    try {
      await _send('cancelDownloadFile', {'only_if_pending': false});
      if (!_owned || users != 1 || td.hasFullDownload(id)) return;
      await _deleteOwned();
    } catch (_) {
      // Preserve the measured size if eviction failed.
    }
  }

  Future<void> _deleteOwned() async {
    _requested = false;
    await _send('deleteFile');
    final file = await _send('getFile');
    cached = file['local']?['downloaded_size'] as int? ?? cached;
  }

  Future<void> close() {
    final next = _tail.then((_) => _closeIfUnused());
    _tail = next;
    return next;
  }

  Future<void> _closeIfUnused() async {
    if (users != 0) return;
    if ((!_requested && (!_owned || cached == 0)) || td.hasFullDownload(id)) {
      return;
    }
    try {
      await _send('cancelDownloadFile', {'only_if_pending': false});
      if (_owned && users == 0 && !td.hasFullDownload(id)) {
        await _deleteOwned();
      }
    } catch (_) {
      // A cold start can reclaim partial data when TDLib becomes available.
    }
  }
}
