import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:uuid/uuid.dart';

import 'td_active_client_store.dart';
import 'td_ffi.dart';

class Incoming {
  final String? extra;
  final Map<String, dynamic> object;
  const Incoming(this.extra, this.object);
  bool get isUpdate => extra == null;
}

Incoming classifyIncoming(Map<String, dynamic> obj) =>
    Incoming(obj['@extra'] as String?, obj);

bool isTdError(Map<String, dynamic> obj) => obj['@type'] == 'error';

class TdException implements Exception {
  final int code;
  final String message;
  TdException(this.code, this.message);
  @override
  String toString() => 'TdException($code, $message)';
}

abstract class TdSender {
  Stream<Map<String, dynamic>> get updates;
  Future<Map<String, dynamic>> send(Map<String, dynamic> request);
}

Future<void> _tdWorkerMain(List<Object?> args) async {
  final mainSendPort = args[0] as SendPort;
  final activeClientsFilePath = args.length > 1 ? args[1] as String? : null;
  final probePriorClientIds = args.length > 2 && args[2] == true;
  final store = (activeClientsFilePath != null && activeClientsFilePath.isNotEmpty)
      ? TdActiveClientStore(File(activeClientsFilePath))
      : null;
  try {
    final ffi = TdFfi.open();
    final legacyApi = ffi.legacySetTdlibParameters;
    ffi.execute(jsonEncode({'@type': 'setLogVerbosityLevel', 'new_verbosity_level': 1}));

    final remainingOrphanIds = <int>{};
    late final int clientId;

    if (probePriorClientIds) {
      // Allocate the new client ID first so we know the upper bound of any
      // untracked in-process client IDs that may still hold td.binlog.
      clientId = ffi.createClientId();
      final storedIds =
          store?.readStaleClientIdsForCurrentProcess() ?? const <int>[];
      final staleIds = <int>{
        ...storedIds,
        ...computePriorClientIdProbes(clientId),
      }.toList(growable: false);
      if (staleIds.isNotEmpty) {
        final closedIds = await closeOrphanedTdClients(
          staleClientIds: staleIds,
          send: ffi.send,
          receive: ffi.receive,
        );
        final remaining = staleIds
            .where((id) => !closedIds.contains(id))
            .toList(growable: false);
        remainingOrphanIds.addAll(remaining);
        store?.replaceActiveClients(remaining);
      }
      store?.recordActiveClient(clientId);
    } else {
      if (store != null) {
        final staleIds = store.readStaleClientIdsForCurrentProcess();
        if (staleIds.isNotEmpty) {
          final closedIds = await closeOrphanedTdClients(
            staleClientIds: staleIds,
            send: ffi.send,
            receive: ffi.receive,
          );
          final remaining = staleIds
              .where((id) => !closedIds.contains(id))
              .toList(growable: false);
          remainingOrphanIds.addAll(remaining);
          if (closedIds.isNotEmpty) {
            store.replaceActiveClients(remaining);
          }
        }
      }
      clientId = ffi.createClientId();
      store?.recordActiveClient(clientId);
    }

    final workerPort = ReceivePort();
    var stopped = false;
    mainSendPort.send(['ready', clientId, workerPort.sendPort, legacyApi]);

    workerPort.listen((message) {
      if (message == 'shutdown') {
        stopped = true;
        workerPort.close();
      } else if (message is String && !stopped) {
        ffi.send(clientId, message);
      }
    });

    while (!stopped) {
      final raw = ffi.receive(0.05);
      if (raw != null && !stopped) {
        if (store != null) {
          final closedCid = closedClientIdFromTdUpdate(raw);
          if (closedCid != null &&
              (closedCid == clientId || remainingOrphanIds.remove(closedCid))) {
            store.removeActiveClient(closedCid);
          }
        }
        mainSendPort.send(['raw', raw]);
      }
      await Future<void>.delayed(Duration.zero);
    }
  } catch (e, st) {
    mainSendPort.send(['error', e.toString(), st.toString()]);
  }
}

class TdClient implements TdSender {
  late final int _clientId;
  SendPort? _workerSendPort;
  Isolate? _isolate;
  ReceivePort? _receivePort;
  ReceivePort? _exitPort;
  Completer<void>? _workerExited;
  bool _closed = false;
  bool legacySetTdlibParameters = true;
  final _uuid = const Uuid();
  final _pending = <String, Completer<Map<String, dynamic>>>{};
  final _updateBuffer = <Map<String, dynamic>>[];
  late final StreamController<Map<String, dynamic>> _updatesCtrl;

  @override
  Stream<Map<String, dynamic>> get updates => _updatesCtrl.stream;

  TdClient._() {
    _updatesCtrl = StreamController<Map<String, dynamic>>.broadcast(
      onListen: () {
        for (final u in _updateBuffer) {
          if (!_updatesCtrl.isClosed) _updatesCtrl.add(u);
        }
      },
    );
  }

  static Future<TdClient> start({
    String? activeClientsFilePath,
    bool probePriorClientIds = false,
  }) async {
    final c = TdClient._();
    final ready = Completer<void>();
    final port = ReceivePort();
    final exitPort = ReceivePort();
    final workerExited = Completer<void>();
    c._receivePort = port;
    c._exitPort = exitPort;
    c._workerExited = workerExited;
    exitPort.listen((_) {
      if (!workerExited.isCompleted) workerExited.complete();
    });
    port.listen((message) {
      if (message is! List) return;
      switch (message[0]) {
        case 'ready':
          c._clientId = message[1] as int;
          c._workerSendPort = message[2] as SendPort;
          c.legacySetTdlibParameters = message[3] as bool;
          if (!ready.isCompleted) ready.complete();
        case 'error':
          if (!ready.isCompleted) {
            ready.completeError(StateError('TDLib worker: ${message[1]}'));
          }
        case 'raw':
          if (!c._closed) c._onIncoming(message[1] as String);
      }
    });
    c._isolate = await Isolate.spawn(
      _tdWorkerMain,
      [port.sendPort, activeClientsFilePath, probePriorClientIds],
      onExit: exitPort.sendPort,
    );
    try {
      await ready.future.timeout(const Duration(seconds: 20), onTimeout: () {
        throw StateError('TDLib worker timeout — kiểm tra libtdjson.dylib trong app bundle');
      });
    } catch (_) {
      await c.close();
      rethrow;
    }
    return c;
  }

  void _onIncoming(String raw) {
    final obj = jsonDecode(raw) as Map<String, dynamic>;
    final cid = obj['@client_id'];
    if (cid != null && _clientIdOf(cid) != _clientId) return;

    final inc = classifyIncoming(obj);
    if (inc.isUpdate) {
      _updateBuffer.add(inc.object);
      if (_updateBuffer.length > 128) _updateBuffer.removeAt(0);
      if (!_updatesCtrl.isClosed) _updatesCtrl.add(inc.object);
    } else {
      final completer = _pending.remove(inc.extra);
      if (completer == null || completer.isCompleted) return;
      if (isTdError(inc.object)) {
        completer.completeError(
            TdException(inc.object['code'] as int? ?? 0, inc.object['message'] as String? ?? ''));
      } else {
        completer.complete(inc.object);
      }
    }
  }

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) {
    if (_closed || _workerSendPort == null) {
      return Future.error(StateError('TdClient closed'));
    }
    final extra = _uuid.v4();
    final completer = Completer<Map<String, dynamic>>();
    _pending[extra] = completer;
    _workerSendPort!.send(jsonEncode({...request, '@extra': extra}));
    return completer.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        _pending.remove(extra);
        throw TimeoutException('TDLib request timeout: ${request['@type']}');
      },
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _workerSendPort?.send('shutdown');
    _workerSendPort = null;

    final err = StateError('TdClient closed');
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(err);
    }
    _pending.clear();

    _receivePort?.close();
    _receivePort = null;
    if (!_updatesCtrl.isClosed) {
      await _updatesCtrl.close();
    }

    final iso = _isolate;
    _isolate = null;
    final exited = _workerExited;
    try {
      if (iso != null && exited != null && !exited.isCompleted) {
        try {
          await exited.future.timeout(const Duration(milliseconds: 500));
        } on TimeoutException {
          iso.kill(priority: Isolate.immediate);
          try {
            await exited.future.timeout(const Duration(milliseconds: 500));
          } on TimeoutException {
            // Best-effort exit wait after immediate kill.
          }
        }
      }
    } finally {
      _exitPort?.close();
      _exitPort = null;
      _workerExited = null;
    }
  }

  static int _clientIdOf(Object cid) {
    if (cid is int) return cid;
    if (cid is num) return cid.toInt();
    if (cid is String) return int.tryParse(cid) ?? -1;
    return -1;
  }
}
