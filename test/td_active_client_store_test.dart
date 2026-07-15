import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/telegram/td_active_client_store.dart';
import 'package:televault/services/telegram/td_client.dart';

void main() {
  late Directory tempDir;
  late File storeFile;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('td_active_client_store_');
    storeFile = File(p.join(tempDir.path, 'nested', '.td_active_clients.json'));
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('TdActiveClientStore', () {
    test('returns empty list when file is missing, corrupt, or has invalid IDs', () {
      final store = TdActiveClientStore(storeFile, currentPid: 100);
      expect(store.readStaleClientIdsForCurrentProcess(), isEmpty);

      storeFile.parent.createSync(recursive: true);
      storeFile.writeAsStringSync('not-json');
      expect(store.readStaleClientIdsForCurrentProcess(), isEmpty);

      storeFile.writeAsStringSync('{"pid": 100, "clientIds": ["bad", 0, -5, 7, 7]}');
      expect(store.readStaleClientIdsForCurrentProcess(), [7]);
    });

    test('returns empty list when saved pid differs and overwrites on record', () {
      storeFile.parent.createSync(recursive: true);
      storeFile.writeAsStringSync('{"pid": 999, "clientIds": [1, 2]}');

      final store = TdActiveClientStore(storeFile, currentPid: 100);
      expect(store.readStaleClientIdsForCurrentProcess(), isEmpty);

      store.recordActiveClient(3);
      expect(store.readStaleClientIdsForCurrentProcess(), [3]);
      final raw = jsonDecode(storeFile.readAsStringSync()) as Map<String, dynamic>;
      expect(raw['pid'], 100);
      expect(raw['clientIds'], [3]);
    });

    test('records, deduplicates, ignores non-positive IDs, removes, and deletes file when empty', () {
      final store = TdActiveClientStore(storeFile, currentPid: 42);
      store.recordActiveClient(0);
      store.recordActiveClient(-3);
      expect(storeFile.existsSync(), isFalse);

      store.recordActiveClient(1);
      store.recordActiveClient(2);
      store.recordActiveClient(1);
      expect(store.readStaleClientIdsForCurrentProcess(), [1, 2]);

      // Removing a missing ID is a no-op.
      store.removeActiveClient(999);
      expect(store.readStaleClientIdsForCurrentProcess(), [1, 2]);

      store.removeActiveClient(1);
      expect(store.readStaleClientIdsForCurrentProcess(), [2]);
      expect(storeFile.existsSync(), isTrue);

      store.removeActiveClient(2);
      expect(storeFile.existsSync(), isFalse);
      expect(store.readStaleClientIdsForCurrentProcess(), isEmpty);
    });

    test('writes atomically without leaving temporary files behind', () {
      final store = TdActiveClientStore(storeFile, currentPid: 42);
      store.recordActiveClient(11);
      store.replaceActiveClients([12, 13, 12]);

      expect(store.readStaleClientIdsForCurrentProcess(), [12, 13]);
      final names = storeFile.parent
          .listSync()
          .map((e) => p.basename(e.path))
          .toList();
      expect(names, ['.td_active_clients.json']);
    });
  });

  group('closeOrphanedTdClients', () {
    test('sends close requests and returns IDs confirmed via authorizationStateClosed', () async {
      final sent = <(int, Map<String, dynamic>)>[];
      final queue = <String>[
        'not-json',
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 99,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        }),
        jsonEncode({
          '@type': 'ok',
          '@client_id': 1,
          '@extra': '__televault_orphan_close_1',
        }),
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 2,
          'authorization_state': {'@type': 'authorizationStateClosing'},
        }),
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 1,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        }),
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 2,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        }),
      ];

      final closed = await closeOrphanedTdClients(
        staleClientIds: [1, 2],
        send: (id, json) =>
            sent.add((id, jsonDecode(json) as Map<String, dynamic>)),
        receive: (_) => queue.isEmpty ? null : queue.removeAt(0),
      );

      expect(closed, {1, 2});
      expect(sent.length, 2);
      expect(sent[0].$1, 1);
      expect(sent[0].$2['@type'], 'close');
      expect(sent[0].$2['@extra'], '__televault_orphan_close_1');
      expect(sent[1].$1, 2);
      expect(sent[1].$2['@extra'], '__televault_orphan_close_2');
    });

    test('treats explicit already-closed/invalid-client error as immediately closed', () async {
      final queue = <String>[
        jsonEncode({
          '@type': 'error',
          '@client_id': 5,
          '@extra': '__televault_orphan_close_5',
          'code': 400,
          'message': 'Client already closed',
        }),
        jsonEncode({
          '@type': 'error',
          '@client_id': 6,
          '@extra': '__televault_orphan_close_6',
          'code': 400,
          'message': 'Invalid client ID',
        }),
      ];
      var receives = 0;

      final closed = await closeOrphanedTdClients(
        staleClientIds: [5, 6],
        send: (_, __) {},
        receive: (_) {
          receives++;
          return queue.isEmpty ? null : queue.removeAt(0);
        },
        idleGrace: const Duration(seconds: 5),
      );

      expect(closed, {5, 6});
      expect(receives, 2);
    });

    test('does not mark client done on closing/aborted error or error after authorizationStateClosing', () async {
      var now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      final queue = <String>[
        jsonEncode({
          '@type': 'error',
          '@client_id': 1,
          '@extra': '__televault_orphan_close_1',
          'code': 400,
          'message': 'Client is closing',
        }),
        jsonEncode({
          '@type': 'error',
          '@client_id': 2,
          '@extra': '__televault_orphan_close_2',
          'code': 500,
          'message': 'Request aborted',
        }),
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 3,
          'authorization_state': {'@type': 'authorizationStateClosing'},
        }),
        jsonEncode({
          '@type': 'error',
          '@client_id': 3,
          '@extra': '__televault_orphan_close_3',
          'code': 400,
          'message': 'Client is closed',
        }),
      ];

      final closed = await closeOrphanedTdClients(
        staleClientIds: [1, 2, 3],
        send: (_, __) {},
        receive: (_) {
          if (queue.isNotEmpty) return queue.removeAt(0);
          now = now.add(const Duration(milliseconds: 250));
          return null;
        },
        idleGrace: const Duration(milliseconds: 300),
        maxWait: const Duration(seconds: 1),
        now: () => now,
      );

      expect(closed, isEmpty);
    });

    test('marks completely silent unacknowledged IDs done after idleGrace', () async {
      var now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      final closed = await closeOrphanedTdClients(
        staleClientIds: [7],
        send: (_, __) {},
        receive: (_) {
          now = now.add(const Duration(milliseconds: 100));
          return null;
        },
        idleGrace: const Duration(milliseconds: 400),
        maxWait: const Duration(seconds: 3),
        now: () => now,
      );

      expect(closed, {7});
    });

    test('keeps chatty live client pending past idleGrace until authorizationStateClosed or maxWait', () async {
      var now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      var polls = 0;

      final closedWhenFinished = await closeOrphanedTdClients(
        staleClientIds: [10],
        send: (_, __) {},
        receive: (_) {
          polls++;
          now = now.add(const Duration(milliseconds: 150));
          if (polls == 1) {
            return jsonEncode({
              '@type': 'updateNewMessage',
              '@client_id': 10,
            });
          }
          if (polls == 6) {
            // Arrives at 900ms, well past idleGrace (300ms) but before maxWait (2s).
            return jsonEncode({
              '@type': 'updateAuthorizationState',
              '@client_id': 10,
              'authorization_state': {'@type': 'authorizationStateClosed'},
            });
          }
          return null;
        },
        idleGrace: const Duration(milliseconds: 300),
        maxWait: const Duration(seconds: 2),
        now: () => now,
      );
      expect(closedWhenFinished, {10});

      // If a live client never reaches authorizationStateClosed before maxWait, retain it.
      now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      var sentUpdate = false;
      final retainedOnTimeout = await closeOrphanedTdClients(
        staleClientIds: [11],
        send: (_, __) {},
        receive: (_) {
          now = now.add(const Duration(milliseconds: 200));
          if (!sentUpdate) {
            sentUpdate = true;
            return jsonEncode({
              '@type': 'updateAuthorizationState',
              '@client_id': 11,
              'authorization_state': {
                '@type': 'authorizationStateWaitTdlibParameters',
              },
            });
          }
          return null;
        },
        idleGrace: const Duration(milliseconds: 300),
        maxWait: const Duration(seconds: 1),
        now: () => now,
      );
      expect(retainedOnTimeout, isEmpty);
    });

    test('does not evaluate idleGrace while receive returns non-null events for other clients', () async {
      var now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      var polls = 0;

      final closed = await closeOrphanedTdClients(
        staleClientIds: [20],
        send: (_, __) {},
        receive: (_) {
          polls++;
          now = now.add(const Duration(milliseconds: 150));
          if (polls <= 5) {
            // 750ms of buffered events for unrelated client 99 (past idleGrace = 300ms).
            return jsonEncode({
              '@type': 'updateConnectionState',
              '@client_id': 99,
            });
          }
          if (polls == 6) {
            // Client 20 finally surfaces as closing after the backlog drains.
            return jsonEncode({
              '@type': 'updateAuthorizationState',
              '@client_id': 20,
              'authorization_state': {'@type': 'authorizationStateClosing'},
            });
          }
          return null;
        },
        idleGrace: const Duration(milliseconds: 300),
        maxWait: const Duration(seconds: 2),
        now: () => now,
      );

      // Client 20 was NOT prematurely evicted during the backlog and is retained when maxWait expires.
      expect(polls, greaterThan(6));
      expect(closed, isEmpty);
    });

    test('treats authorizationStateLoggingOut as closing and retains on maxWait timeout', () async {
      var now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      final queue = <String>[
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 12,
          'authorization_state': {'@type': 'authorizationStateLoggingOut'},
        }),
      ];

      final closed = await closeOrphanedTdClients(
        staleClientIds: [12],
        send: (_, __) {},
        receive: (_) {
          if (queue.isNotEmpty) return queue.removeAt(0);
          now = now.add(const Duration(milliseconds: 250));
          return null;
        },
        idleGrace: const Duration(milliseconds: 300),
        maxWait: const Duration(seconds: 1),
        now: () => now,
      );

      expect(closed, isEmpty);
    });

    test('retains acknowledged ID when maxWait expires before authorizationStateClosed', () async {
      var now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      final queue = <String>[
        jsonEncode({
          '@type': 'ok',
          '@client_id': 8,
          '@extra': '__televault_orphan_close_8',
        }),
      ];

      final closed = await closeOrphanedTdClients(
        staleClientIds: [8],
        send: (_, __) {},
        receive: (_) {
          if (queue.isNotEmpty) return queue.removeAt(0);
          now = now.add(const Duration(milliseconds: 250));
          return null;
        },
        idleGrace: const Duration(milliseconds: 400),
        maxWait: const Duration(seconds: 1),
        now: () => now,
      );

      expect(closed, isEmpty);
    });

    test('returns only completed ID on partial multi-orphan close', () async {
      var now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      final queue = <String>[
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 1,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        }),
        jsonEncode({
          '@type': 'ok',
          '@client_id': 2,
          '@extra': '__televault_orphan_close_2',
        }),
      ];

      final closed = await closeOrphanedTdClients(
        staleClientIds: [1, 2],
        send: (_, __) {},
        receive: (_) {
          if (queue.isNotEmpty) return queue.removeAt(0);
          now = now.add(const Duration(milliseconds: 250));
          return null;
        },
        idleGrace: const Duration(milliseconds: 300),
        maxWait: const Duration(seconds: 1),
        now: () => now,
      );

      expect(closed, {1});
    });

    test('safely ignores non-string @type, @extra, and authorization_state.@type fields', () async {
      final queue = <String>[
        jsonEncode({
          '@type': 123,
          '@client_id': 3,
          '@extra': {'nested': true},
        }),
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 3,
          'authorization_state': {'@type': ['unexpected']},
        }),
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 3,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        }),
      ];

      final closed = await closeOrphanedTdClients(
        staleClientIds: [3],
        send: (_, __) {},
        receive: (_) => queue.isEmpty ? null : queue.removeAt(0),
      );

      expect(closed, {3});
    });

    test('continues closing remaining clients without falsely marking throwing ID closed or stalling', () async {
      var now = DateTime.utc(2026, 12, 19, 10, 0, 0);
      var receiveCalls = 0;
      final queue = <String>[
        jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 2,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        }),
      ];

      final closed = await closeOrphanedTdClients(
        staleClientIds: [1, 2],
        send: (id, _) {
          if (id == 1) throw StateError('bad id');
        },
        receive: (_) {
          receiveCalls++;
          if (queue.isNotEmpty) return queue.removeAt(0);
          now = now.add(const Duration(milliseconds: 100));
          return null;
        },
        idleGrace: const Duration(seconds: 5),
        maxWait: const Duration(seconds: 10),
        now: () => now,
      );

      expect(closed, {2});
      expect(receiveCalls, 1);
    });

    test('yields to event loop periodically under continuous non-null receive stream', () async {
      var timerRanBeforeDone = false;
      var polls = 0;
      var closedDuringStream = false;

      Timer.run(() {
        if (!closedDuringStream) {
          timerRanBeforeDone = true;
        }
      });

      final closed = await closeOrphanedTdClients(
        staleClientIds: [4],
        send: (_, __) {},
        receive: (_) {
          polls++;
          if (polls < 100) {
            return jsonEncode({'@type': 'updateOption', '@client_id': 999});
          }
          closedDuringStream = true;
          return jsonEncode({
            '@type': 'updateAuthorizationState',
            '@client_id': 4,
            'authorization_state': {'@type': 'authorizationStateClosed'},
          });
        },
      );

      expect(closed, {4});
      expect(timerRanBeforeDone, isTrue);
    });
  });

  group('TDLib hot-restart helpers', () {
    test('isTdBinlogInProcessLockError matches only 400 in-process td.binlog lock errors', () {
      expect(
        isTdBinlogInProcessLockError(
          TdException(
            400,
            'Can\'t lock file "/data/data/com.televault.televault/files/accounts/default/td/td.binlog", because it is already in use by current program',
          ),
        ),
        isTrue,
      );
      expect(
        isTdBinlogInProcessLockError(
          TdException(401, 'Can\'t lock file "td.binlog", because it is already in use by current program'),
        ),
        isFalse,
      );
      expect(
        isTdBinlogInProcessLockError(TdException(400, 'Wrong parameter')),
        isFalse,
      );
      expect(isTdBinlogInProcessLockError(StateError('lock')), isFalse);
    });

    test('computePriorClientIdProbes returns bounded positive IDs below currentClientId', () {
      expect(computePriorClientIdProbes(0), isEmpty);
      expect(computePriorClientIdProbes(1), isEmpty);
      expect(computePriorClientIdProbes(5, maxProbeCount: 0), isEmpty);
      expect(computePriorClientIdProbes(5), [1, 2, 3, 4]);
      expect(
        computePriorClientIdProbes(25, maxProbeCount: 4),
        [21, 22, 23, 24],
      );
    });

    test('closedClientIdFromTdUpdate extracts positive client ID only for authorizationStateClosed', () {
      expect(
        closedClientIdFromTdUpdate(jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 7,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        })),
        7,
      );
      expect(
        closedClientIdFromTdUpdate(jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': '9',
          'authorization_state': {'@type': 'authorizationStateClosed'},
        })),
        9,
      );
      expect(
        closedClientIdFromTdUpdate(jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 0,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        })),
        isNull,
      );
      expect(
        closedClientIdFromTdUpdate(jsonEncode({
          '@type': 'updateAuthorizationState',
          '@client_id': 7,
          'authorization_state': {'@type': 'authorizationStateClosing'},
        })),
        isNull,
      );
      expect(
        closedClientIdFromTdUpdate(jsonEncode({
          '@type': 123,
          '@client_id': 7,
          'authorization_state': {'@type': 'authorizationStateClosed'},
        })),
        isNull,
      );
      expect(closedClientIdFromTdUpdate('not-json'), isNull);
    });
  });
}
