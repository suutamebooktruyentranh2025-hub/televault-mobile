import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'td_client.dart';

/// Prefix for synthetic `@extra` tags sent when draining orphaned TDLib clients.
const String kOrphanCloseExtraPrefix = '__televault_orphan_close_';

/// Returns true when [error] is TDLib's in-process `td.binlog` lock error
/// typically triggered after a Flutter Hot Restart.
bool isTdBinlogInProcessLockError(Object error) {
  if (error is! TdException || error.code != 400) return false;
  final msg = error.message.toLowerCase();
  return msg.contains("can't lock file") &&
      msg.contains('already in use by current program');
}

/// Computes bounded prior positive client IDs (`[max(1, current - maxProbeCount) .. current - 1]`)
/// to probe if an in-process lock occurs despite an empty active-client store.
List<int> computePriorClientIdProbes(
  int currentClientId, {
  int maxProbeCount = 16,
}) {
  if (currentClientId <= 1 || maxProbeCount <= 0) return const <int>[];
  final start = math.max(1, currentClientId - maxProbeCount);
  return <int>[for (var id = start; id < currentClientId; id++) id];
}

/// Extracts `@client_id` if [raw] is a valid TDLib `updateAuthorizationState`
/// payload transitioning to `authorizationStateClosed`; otherwise returns null.
int? closedClientIdFromTdUpdate(String raw) {
  if (!raw.contains('authorizationStateClosed')) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return null;
  }
  if (decoded is! Map<String, dynamic>) return null;
  final rawType = decoded['@type'];
  if (rawType is! String || rawType != 'updateAuthorizationState') return null;
  final authState = decoded['authorization_state'];
  if (authState is! Map<String, dynamic>) return null;
  final rawStateType = authState['@type'];
  if (rawStateType is! String || rawStateType != 'authorizationStateClosed') {
    return null;
  }
  final cid = TdActiveClientStore._asInt(decoded['@client_id']);
  return (cid != null && cid > 0) ? cid : null;
}

/// Tracks active TDLib `clientId` values scoped to the current OS process PID so
/// Flutter Hot Restart can close orphaned native clients before creating a new one.
final class TdActiveClientStore {
  TdActiveClientStore(this.file, {int? currentPid}) : _currentPid = currentPid ?? pid;

  static int _tmpSeq = 0;

  final File file;
  final int _currentPid;

  /// Returns positive deduplicated client IDs recorded for the current OS PID.
  /// Returns an empty list on missing/corrupt files or when saved PID differs
  /// (e.g. a cold launch in a fresh OS process).
  List<int> readStaleClientIdsForCurrentProcess() {
    try {
      if (!file.existsSync()) return const <int>[];
      final Object? decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) return const <int>[];
      final int? savedPid = _asInt(decoded['pid']);
      if (savedPid != _currentPid) return const <int>[];
      final Object? rawIds = decoded['clientIds'];
      if (rawIds is! List) return const <int>[];
      return _normalizeIds(rawIds);
    } catch (_) {
      return const <int>[];
    }
  }

  /// Persists [clientId] under the current OS PID. Non-positive IDs are ignored.
  void recordActiveClient(int clientId) {
    if (clientId <= 0) return;
    final current = readStaleClientIdsForCurrentProcess().toList(growable: true);
    if (!current.contains(clientId)) {
      current.add(clientId);
    }
    _writeAtomic(current);
  }

  /// Removes [clientId] for the current OS PID, deleting the file when empty.
  void removeActiveClient(int clientId) {
    if (clientId <= 0) return;
    final existing = readStaleClientIdsForCurrentProcess();
    if (!existing.contains(clientId)) return;
    final current =
        existing.where((id) => id != clientId).toList(growable: false);
    if (current.isEmpty) {
      _deleteQuietly();
      return;
    }
    _writeAtomic(current);
  }

  /// Replaces the persisted client ID list for the current OS PID atomically.
  void replaceActiveClients(List<int> clientIds) {
    final normalized = _normalizeIds(clientIds);
    if (normalized.isEmpty) {
      _deleteQuietly();
      return;
    }
    _writeAtomic(normalized);
  }

  void _writeAtomic(List<int> ids) {
    File? tmp;
    try {
      file.parent.createSync(recursive: true);
      final tmpPath =
          '${file.path}.tmp.${_currentPid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}';
      tmp = File(tmpPath);
      final payload = jsonEncode(<String, Object>{
        'pid': _currentPid,
        'clientIds': ids,
      });
      tmp.writeAsStringSync(payload, flush: true);
      tmp.renameSync(file.path);
    } on FileSystemException {
      // Never block TDLib startup on transient local storage errors.
    } finally {
      if (tmp != null) {
        try {
          if (tmp.existsSync()) tmp.deleteSync();
        } on FileSystemException {
          // Ignore best-effort temp cleanup errors.
        }
      }
    }
  }

  void _deleteQuietly() {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Ignore best-effort delete errors.
    }
  }

  static List<int> _normalizeIds(Iterable<Object?> rawIds) {
    final seen = <int>{};
    final out = <int>[];
    for (final item in rawIds) {
      if (item is int && item > 0 && seen.add(item)) {
        out.add(item);
      }
    }
    return out;
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}

/// Sends `close` to each orphaned TDLib client in [staleClientIds] and drains
/// responses up to [maxWait] (or [idleGrace] of genuine queue idleness for
/// completely silent unacknowledged IDs).
///
/// Returns only IDs confirmed closed (via `authorizationStateClosed`, an
/// explicit already-closed/invalid-client error reply when not already closing,
/// or complete silence past [idleGrace] with no proof-of-life events). IDs
/// proven alive or closing are retained in storage if [maxWait] expires before
/// `authorizationStateClosed` arrives, and IDs whose `send()` threw are also
/// retained without stalling the drain loop.
Future<Set<int>> closeOrphanedTdClients({
  required List<int> staleClientIds,
  required void Function(int clientId, String requestJson) send,
  required String? Function(double timeoutSeconds) receive,
  Duration maxWait = const Duration(seconds: 5),
  Duration idleGrace = const Duration(milliseconds: 400),
  DateTime Function()? now,
}) async {
  final pending = <int>{
    for (final id in staleClientIds)
      if (id > 0) id,
  };
  if (pending.isEmpty) return <int>{};

  final clock = now ?? DateTime.now;
  final acknowledgedClosing = <int>{};
  final seenAlive = <int>{};
  final confirmedDone = <int>{};

  for (final id in pending.toList(growable: false)) {
    try {
      send(
        id,
        jsonEncode(<String, Object>{
          '@type': 'close',
          '@extra': '$kOrphanCloseExtraPrefix$id',
        }),
      );
    } catch (_) {
      // Do not falsely mark as closed and do not stall waiting for an unsent close.
      pending.remove(id);
    }
  }
  if (pending.isEmpty) return confirmedDone;

  final start = clock();
  var lastEventAt = start;
  var iterations = 0;

  while (pending.isNotEmpty && clock().difference(start) < maxWait) {
    final String? raw = receive(0.05);
    if (raw != null) {
      lastEventAt = clock();
      _handleOrphanEvent(
        raw,
        pending: pending,
        acknowledgedClosing: acknowledgedClosing,
        seenAlive: seenAlive,
        confirmedDone: confirmedDone,
      );
      if (pending.isEmpty) break;
    } else if (clock().difference(lastEventAt) >= idleGrace) {
      // Only evict completely silent IDs when td_receive is genuinely idle.
      final silentIds = pending
          .where((id) =>
              !acknowledgedClosing.contains(id) && !seenAlive.contains(id))
          .toList(growable: false);
      for (final id in silentIds) {
        confirmedDone.add(id);
        pending.remove(id);
      }
      if (pending.isEmpty) break;
    }

    if (raw == null || ++iterations % 64 == 0) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  return confirmedDone;
}

bool _isAlreadyClosedOrInvalidClientError(Object? rawMessage) {
  if (rawMessage is! String) return false;
  final msg = rawMessage.toLowerCase();
  return (msg.contains('closed') && !msg.contains('closing')) ||
      msg.contains('invalid client') ||
      msg.contains('unknown client');
}

void _handleOrphanEvent(
  String raw, {
  required Set<int> pending,
  required Set<int> acknowledgedClosing,
  required Set<int> seenAlive,
  required Set<int> confirmedDone,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return;
  }
  if (decoded is! Map<String, dynamic>) return;

  final int? cid = TdActiveClientStore._asInt(decoded['@client_id']);
  if (cid == null || !pending.contains(cid)) return;

  final rawExtra = decoded['@extra'];
  final String? extra = rawExtra is String ? rawExtra : null;
  final rawType = decoded['@type'];
  final String? type = rawType is String ? rawType : null;

  if (extra == '$kOrphanCloseExtraPrefix$cid') {
    if (type == 'error') {
      if (!acknowledgedClosing.contains(cid) &&
          _isAlreadyClosedOrInvalidClientError(decoded['message'])) {
        confirmedDone.add(cid);
        pending.remove(cid);
      } else {
        seenAlive.add(cid);
        acknowledgedClosing.add(cid);
      }
    } else if (type == 'ok') {
      seenAlive.add(cid);
      acknowledgedClosing.add(cid);
    } else {
      seenAlive.add(cid);
    }
    return;
  }

  seenAlive.add(cid);

  if (type == 'updateAuthorizationState') {
    final authState = decoded['authorization_state'];
    if (authState is Map<String, dynamic>) {
      final rawStateType = authState['@type'];
      final String? stateType = rawStateType is String ? rawStateType : null;
      if (stateType == 'authorizationStateClosing' ||
          stateType == 'authorizationStateLoggingOut') {
        acknowledgedClosing.add(cid);
      } else if (stateType == 'authorizationStateClosed') {
        confirmedDone.add(cid);
        pending.remove(cid);
      }
    }
  }
}
