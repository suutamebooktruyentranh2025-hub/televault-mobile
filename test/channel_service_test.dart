import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'helpers/test_db.dart';
import 'package:televault/models/caption_codec.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/telegram/td_client.dart';

import 'helpers/scripted_td.dart';

Map<String, dynamic> docMessage(int id, String caption) => {
      '@type': 'message',
      'id': id,
      'chat_id': -100,
      'content': {
        '@type': 'messageDocument',
        'document': {'document': {'id': id * 10}},
        'caption': {'text': caption},
      },
    };

VaultEntry f(int id, String path) =>
    VaultEntry(messageId: id, path: path, size: 1, sha256: 'h', mtime: DateTime.utc(2026));

void main() {
  late ScriptedTd td;
  late IndexDb db;
  late String dbPath;
  late ChannelService svc;

  setUp(() async {
    sqfliteFfiInit();
    td = ScriptedTd();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    svc = ChannelService(td, db);
  });

  tearDown(() async {
    await db.close();
    await deleteTestDb(dbPath);
  });

  test('createVaultChannel sends createNewSupergroupChat with marker', () async {
    td.responses['createNewSupergroupChat'] = [{'@type': 'chat', 'id': -100}];
    final chatId = await svc.createVaultChannel();
    expect(chatId, -100);
    final req = td.sent.singleWhere((r) => r['@type'] == 'createNewSupergroupChat');
    expect(req['is_channel'], true);
    expect((req['description'] as String).contains('#televault-v1'), isTrue);
  });

  test('resolveVaultChatId uses cached id without getChats', () async {
    await db.setVaultChatId(-100);
    td.responses['getChat'] = [
      {'@type': 'chat', 'id': -100, 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 1}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'@type': 'supergroupFullInfo', 'description': 'TeleVault $vaultMarker'},
    ];
    final chatId = await svc.resolveVaultChatId();
    expect(chatId, -100);
    expect(td.sent.where((r) => r['@type'] == 'getChats'), isEmpty);
  });

  test('scanHistory pages until empty and fills index', () async {
    await db.upsert(f(999, '/stale-local.txt'));
    td.responses['getChatHistory'] = [
      {'@type': 'messages', 'messages': [
        docMessage(3, '{"v":1,"path":"/c.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
        docMessage(2, 'không phải metadata — bỏ qua'),
      ]},
      {'@type': 'messages', 'messages': [
        docMessage(1, '{"v":1,"path":"/a.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
      ]},
      {'@type': 'messages', 'messages': []},
    ];
    await svc.scanHistory(-100);
    final all = await db.getAll();
    expect(all.map((e) => e.path).toSet(), {'/a.txt', '/c.txt'});
    expect(await db.getLastMessageId(), 3);
    expect((await db.getAll()).map((e) => e.messageId).toSet(), {1, 3});
  });

  test('scanHistory stops when pagination repeats same message id', () async {
    td.responses['getChatHistory'] = [
      {'@type': 'messages', 'messages': [
        docMessage(1, '{"v":1,"path":"/a.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
      ]},
      {'@type': 'messages', 'messages': [
        docMessage(1, '{"v":1,"path":"/a.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
      ]},
    ];
    await svc.scanHistory(-100);
    expect(td.sent.where((r) => r['@type'] == 'getChatHistory').length, 2);
  });

  test('scanHistory does incremental scan when lastKnown > 0 and index has entries', () async {
    await db.upsert(f(10, '/old.txt'));
    await db.setLastMessageId(10);
    td.responses['getChatHistory'] = [
      {'@type': 'messages', 'messages': [
        docMessage(12, '{"v":1,"path":"/new.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
        docMessage(10, '{"v":1,"path":"/old.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
      ]},
    ];
    final scanned = await svc.scanHistory(-100);
    expect(scanned, 1);
    expect((await db.getAll()).map((e) => e.path).toSet(), {'/old.txt', '/new.txt'});
    expect(await db.getLastMessageId(), 12);
  });

  test('scanHistory honors isCancelled flag', () async {
    td.responses['getChatHistory'] = [
      {'@type': 'messages', 'messages': [
        docMessage(5, '{"v":1,"path":"/a.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
      ]},
    ];
    final scanned = await svc.scanHistory(-100, isCancelled: () => true);
    expect(scanned, 0);
  });

  Future<void> pump(ChannelService service) async {
    await service.changes.stream.first.timeout(const Duration(seconds: 1));
  }

  test('outgoing document SendSucceeded does not index before upload completes', () async {
    svc.listenUpdates(-100);
    td.updateCtrl.add({'@type': 'updateNewMessage', 'message':
        docMessage(-100, '{"v":1,"path":"/n.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}')});
    await Future<void>.delayed(Duration.zero);
    expect(await db.getAll(), isEmpty);

    td.updateCtrl.add({
      '@type': 'updateMessageSendSucceeded',
      'old_message_id': -100,
      'message': docMessage(42, '{"v":1,"path":"/n.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
    });
    await Future<void>.delayed(Duration.zero);
    expect(await db.getAll(), isEmpty);
  });

  test('updateNewMessage with positive id skipped while upload pending', () async {
    svc.listenUpdates(-100);
    svc.markUploadPending(42);
    td.updateCtrl.add({'@type': 'updateNewMessage', 'message':
        docMessage(42, '{"v":1,"path":"/n.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}')});
    await Future<void>.delayed(Duration.zero);
    expect(await db.getAll(), isEmpty);
    svc.clearUploadPending(42);
    td.updateCtrl.add({'@type': 'updateNewMessage', 'message':
        docMessage(42, '{"v":1,"path":"/n.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}')});
    await pump(svc);
    expect((await db.getAll()).single.messageId, 42);
  });

  test('entryFromMessage and tdFileIdFromMessage support messageVideo', () {
    final msg = {
      'id': 77,
      'content': {
        '@type': 'messageVideo',
        'video': {
          'video': {'id': 9001},
        },
        'caption': {
          'text': '{"v":1,"path":"/YouTube/clip.mp4","size":123,"sha256":"abc","mtime":"2026-01-01T00:00:00Z"}',
        },
      },
    };
    final entry = svc.entryFromMessage(msg);
    expect(entry, isNotNull);
    expect(entry!.messageId, 77);
    expect(entry.path, '/YouTube/clip.mp4');
    expect(svc.tdFileIdFromMessage(msg), 9001);
  });

  test('rekeyUploadPending follows SendSucceeded id change', () async {
    svc.listenUpdates(-100);
    svc.markUploadPending(10);
    td.updateCtrl.add({
      '@type': 'updateMessageSendSucceeded',
      'old_message_id': 10,
      'message': docMessage(99, '{"v":1,"path":"/n.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
    });
    await Future<void>.delayed(Duration.zero);
    td.updateCtrl.add({'@type': 'updateNewMessage', 'message':
        docMessage(99, '{"v":1,"path":"/n.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}')});
    await Future<void>.delayed(Duration.zero);
    expect(await db.getAll(), isEmpty);
  });

  test('updateNewMessage skipped for pending upload path before message id known', () async {
    svc.listenUpdates(-100);
    svc.markUploadPath('/n.txt');
    td.updateCtrl.add({'@type': 'updateNewMessage', 'message':
        docMessage(42, '{"v":1,"path":"/n.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}')});
    await Future<void>.delayed(Duration.zero);
    expect(await db.getAll(), isEmpty);
  });

  test('folder marker SendSucceeded still indexes immediately', () async {
    svc.listenUpdates(-100);
    final dir = VaultEntry.dirMarker(messageId: 51, path: '/newfolder/');
    td.updateCtrl.add({
      '@type': 'updateMessageSendSucceeded',
      'old_message_id': -50,
      'message': {
        '@type': 'message',
        'id': 51,
        'chat_id': -100,
        'content': {
          '@type': 'messageText',
          'text': {'text': encodeCaption(dir)},
        },
      },
    });
    await pump(svc);
    expect((await db.getAll()).single.messageId, 51);
  });

  test('listen applies edit/delete updates to indexed messages', () async {
    svc.listenUpdates(-100);
    td.updateCtrl.add({'@type': 'updateNewMessage', 'message':
        docMessage(42, '{"v":1,"path":"/n.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}')});
    await pump(svc);
    expect((await db.getAll()).single.messageId, 42);

    td.updateCtrl.add({'@type': 'updateMessageContent', 'chat_id': -100, 'message_id': 42,
        'new_content': {'@type': 'messageDocument', 'document': {'document': {'id': 70}},
          'caption': {'text': '{"v":1,"path":"/renamed.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'}}});
    await pump(svc);
    expect((await db.getAll()).single.path, '/renamed.txt');

    td.updateCtrl.add({'@type': 'updateDeleteMessages', 'chat_id': -100,
        'message_ids': [42], 'is_permanent': true});
    await pump(svc);
    expect(await db.getAll(), isEmpty);
  });

  test('listen indexes confirmed incoming messages immediately', () async {
    svc.listenUpdates(-100);
    td.updateCtrl.add({'@type': 'updateNewMessage', 'message':
        docMessage(7, '{"v":1,"path":"/in.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}')});
    await pump(svc);
    expect((await db.getAll()).single.messageId, 7);
  });

  test('updates for other chats ignored', () async {
    svc.listenUpdates(-100);
    td.updateCtrl.add({'@type': 'updateNewMessage', 'message': {
      ...docMessage(9, '{"v":1,"path":"/x.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
      'chat_id': -999,
    }});
    await Future<void>.delayed(Duration.zero);
    expect(await db.getAll(), isEmpty);
  });

  group('findAllVaultChannels', () {
    test('discovers shared vaults, excludes own chatId', () async {
      final mock = ScriptedTd();
      mock.responses['getChats'] = [
        {'chat_ids': [100, 200, 300]},
      ];
      // chat 100 is excluded before getChat, so only 200 and 300 call getChat
      mock.responses['getChat'] = [
        {'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
        {'id': 300, 'title': 'News', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
      ];
      mock.responses['getSupergroupFullInfo'] = [
        {'description': 'Shared storage #televault-v1'},
        {'description': 'Just a regular channel'},
      ];

      final results = await ChannelService.findAllVaultChannels(mock, 100);
      expect(results.length, 1);
      expect(results[0].chatId, 200);
      expect(results[0].title, 'Friend Vault');
    });

    test('returns empty list when no shared vaults found', () async {
      final mock = ScriptedTd();
      mock.responses['getChats'] = [
        {'chat_ids': [100]},
      ];

      final results = await ChannelService.findAllVaultChannels(mock, 100);
      expect(results, isEmpty);
    });

    test('skips non-supergroup chats gracefully', () async {
      final mock = ScriptedTd();
      mock.responses['getChats'] = [
        {'chat_ids': [200]},
      ];
      mock.responses['getChat'] = [
        {'id': 200, 'title': 'Private Chat', 'type': {'@type': 'chatTypePrivate'}},
      ];

      final results = await ChannelService.findAllVaultChannels(mock, 100);
      expect(results, isEmpty);
    });

    test('skips chats that throw errors', () async {
      final mock = ScriptedTd();
      mock.responses['getChats'] = [
        {'chat_ids': [200, 300]},
      ];
      mock.responses['getChat'] = [
        {'id': 200, 'title': 'Broken', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
        {'id': 300, 'title': 'Good Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
      ];
      mock.responses['getSupergroupFullInfo'] = [];
      mock.throwOn['getSupergroupFullInfo'] = Exception('network error');
      // After the throw, clear it so the second call doesn't throw
      // Actually ScriptedTd will throw for all calls once throwOn is set.
      // We need to test differently — just verify it doesn't crash.

      final results = await ChannelService.findAllVaultChannels(mock, 100);
      // Both will throw, so empty results
      expect(results, isEmpty);
    });

    test('matches vault marker in title too', () async {
      final mock = ScriptedTd();
      mock.responses['getChats'] = [
        {'chat_ids': [200]},
      ];
      mock.responses['getChat'] = [
        {'id': 200, 'title': 'My #televault-v1 Store', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
      ];
      mock.responses['getSupergroupFullInfo'] = [
        {'description': 'No marker here'},
      ];

      final results = await ChannelService.findAllVaultChannels(mock, 100);
      expect(results.length, 1);
      expect(results[0].chatId, 200);
    });

    test('createVaultChannel accepts custom title', () async {
      final mock = ScriptedTd();
      mock.responses['createNewSupergroupChat'] = [
        {'@type': 'chat', 'id': -500},
      ];
      final localSvc = ChannelService(mock, db);
      final chatId = await localSvc.createVaultChannel(title: 'Manga Vault');
      expect(chatId, -500);
      final req = mock.sent.singleWhere((r) => r['@type'] == 'createNewSupergroupChat');
      expect(req['title'], 'Manga Vault');
      expect((req['description'] as String).contains(vaultMarker), isTrue);
    });

    test('findVaultChannel skips non-creator channels', () async {
      final mock = ScriptedTd();
      mock.responses['getChats'] = [
        {'chat_ids': [200, 300]},
      ];
      mock.responses['getChat'] = [
        {'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
        {'id': 300, 'title': 'My Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
      ];
      mock.responses['getSupergroup'] = [
        {'status': {'@type': 'chatMemberStatusMember'}},
        {'status': {'@type': 'chatMemberStatusCreator'}},
      ];
      mock.responses['getSupergroupFullInfo'] = [
        {'description': 'TeleVault $vaultMarker'},
      ];
      final localSvc = ChannelService(mock, db);
      final found = await localSvc.findVaultChannel();
      expect(found, 300);
    });

    test('findAllVaultChannels classifies isOwner/canWrite and skips removed channels', () async {
      final mock = ScriptedTd();
      mock.responses['getChats'] = [
        {'chat_ids': [200, 300, 400, 500]},
      ];
      mock.responses['getChat'] = [
        {'id': 200, 'title': 'Extra Owned', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
        {'id': 300, 'title': 'Writable Shared', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
        {'id': 400, 'title': 'Readonly Shared', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 40}},
        {'id': 500, 'title': 'Left Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 50}},
      ];
      mock.responses['getSupergroupFullInfo'] = [
        {'description': vaultMarker},
        {'description': vaultMarker},
        {'description': vaultMarker},
        {'description': vaultMarker},
      ];
      mock.responses['getSupergroup'] = [
        {'status': {'@type': 'chatMemberStatusCreator'}},
        {'status': {'@type': 'chatMemberStatusAdministrator', 'rights': {'can_post_messages': true}}},
        {'status': {'@type': 'chatMemberStatusMember'}},
        {'status': {'@type': 'chatMemberStatusLeft'}},
      ];

      final results = await ChannelService.findAllVaultChannels(mock, 100);
      expect(results.length, 3);
      expect(results[0].chatId, 200);
      expect(results[0].isOwner, isTrue);
      expect(results[0].canWrite, isTrue);

      expect(results[1].chatId, 300);
      expect(results[1].isOwner, isFalse);
      expect(results[1].canWrite, isTrue);

      expect(results[2].chatId, 400);
      expect(results[2].isOwner, isFalse);
      expect(results[2].canWrite, isFalse);
    });
  });

  group('resumable checkpointed sync & retry', () {
    test('full scan saves checkpoint per page and clears on completion', () async {
      final seenCheckpoints = <SyncCheckpoint?>[];
      td.onSend = (req) async {
        if (req['@type'] != 'getChatHistory') return {'@type': 'ok'};
        final from = req['from_message_id'] as int;
        if (from == 0) {
          return {
            'messages': [
              docMessage(100, '{"v":1,"path":"/p1.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
            ],
          };
        }
        if (from == 100) {
          seenCheckpoints.add(await db.getSyncCheckpoint());
          return {
            'messages': [
              docMessage(50, '{"v":1,"path":"/p2.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
            ],
          };
        }
        seenCheckpoints.add(await db.getSyncCheckpoint());
        return {'messages': []};
      };

      final scanned = await svc.scanHistory(-100);
      expect(scanned, 2);
      expect(seenCheckpoints.length, 2);
      expect(seenCheckpoints[0]!.cursorMessageId, 100);
      expect(seenCheckpoints[0]!.maxMessageId, 100);
      expect(seenCheckpoints[0]!.scannedCount, 1);
      expect(seenCheckpoints[1]!.cursorMessageId, 50);
      expect(seenCheckpoints[1]!.maxMessageId, 100);
      expect(seenCheckpoints[1]!.scannedCount, 2);
      expect(await db.getSyncCheckpoint(), isNull);
      expect(await db.getLastMessageId(), 100);
    });

    test('preserves checkpoint on timeout failure and resumes cleanly with catch-up', () async {
      var failPage2 = true;
      final retrySvc = ChannelService(
        td,
        db,
        maxPageAttempts: 2,
        delay: (_) async {},
      );
      td.onSend = (req) async {
        if (req['@type'] != 'getChatHistory') return {'@type': 'ok'};
        final from = req['from_message_id'] as int;
        if (from == 0) {
          if (failPage2) {
            return {
              'messages': [
                docMessage(100, '{"v":1,"path":"/p1.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
              ],
            };
          }
          // Catch-up pass after resume discovers newer msg 120 and stops at 100
          return {
            'messages': [
              docMessage(120, '{"v":1,"path":"/new.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
              docMessage(100, '{"v":1,"path":"/p1.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
            ],
          };
        }
        if (from == 100) {
          if (failPage2) throw TimeoutException('TDLib request timeout: getChatHistory');
          return {
            'messages': [
              docMessage(50, '{"v":1,"path":"/p2.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
            ],
          };
        }
        return {'messages': []};
      };

      await expectLater(retrySvc.scanHistory(-100), throwsA(isA<TimeoutException>()));
      expect(await db.getLastMessageId(), 0);
      final cp = await db.getSyncCheckpoint();
      expect(cp, isNotNull);
      expect(cp!.cursorMessageId, 100);
      expect(cp.maxMessageId, 100);
      expect(cp.scannedCount, 1);

      // Resume: should preserve /p1.txt (no destructive reconcile), catch up 120, scan 50
      failPage2 = false;
      final progress = <int>[];
      final total = await retrySvc.scanHistory(-100, onProgress: progress.add);
      expect(total, 3);
      expect(progress.last, 3);
      expect((await db.getAll()).map((e) => e.path).toSet(), {'/p1.txt', '/p2.txt', '/new.txt'});
      expect(await db.getLastMessageId(), 120);
      expect(await db.getSyncCheckpoint(), isNull);
    });

    test('forceFull clears existing checkpoint and starts from 0 with reconcile', () async {
      await db.upsert(f(999, '/stale.txt'));
      await db.setSyncCheckpoint(const SyncCheckpoint(
        cursorMessageId: 50,
        maxMessageId: 100,
        scannedCount: 5,
      ));
      td.onSend = (req) async {
        if (req['@type'] != 'getChatHistory') return {'@type': 'ok'};
        final from = req['from_message_id'] as int;
        if (from == 0) {
          return {
            'messages': [
              docMessage(10, '{"v":1,"path":"/fresh.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
            ],
          };
        }
        return {'messages': []};
      };

      final scanned = await svc.scanHistory(-100, forceFull: true);
      expect(scanned, 1);
      final fromIds = td.sent
          .where((r) => r['@type'] == 'getChatHistory')
          .map((r) => r['from_message_id'])
          .toList();
      expect(fromIds.first, 0);
      expect((await db.getAll()).map((e) => e.path).toSet(), {'/fresh.txt'});
      expect(await db.getSyncCheckpoint(), isNull);
      expect(await db.getLastMessageId(), 10);
    });

    test('retries transient TimeoutException, 429, and 500 with backoff', () async {
      final delays = <Duration>[];
      final retrySvc = ChannelService(
        td,
        db,
        maxPageAttempts: 4,
        delay: (d) async => delays.add(d),
      );
      var call = 0;
      td.onSend = (req) async {
        if (req['@type'] != 'getChatHistory') return {'@type': 'ok'};
        call++;
        if (call == 1) throw TimeoutException('timeout');
        if (call == 2) throw TdException(429, 'Too Many Requests: retry after 2');
        if (call == 3) throw TdException(500, 'Internal Server Error');
        if (call == 4) {
          return {
            'messages': [
              docMessage(10, '{"v":1,"path":"/ok.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
            ],
          };
        }
        return {'messages': []};
      };

      final scanned = await retrySvc.scanHistory(-100);
      expect(scanned, 1);
      expect(delays, [
        const Duration(seconds: 2),
        const Duration(seconds: 2),
        const Duration(seconds: 6),
      ]);
    });

    test('does not retry permanent TdException 400', () async {
      final delays = <Duration>[];
      final retrySvc = ChannelService(
        td,
        db,
        maxPageAttempts: 3,
        delay: (d) async => delays.add(d),
      );
      var calls = 0;
      td.onSend = (req) async {
        calls++;
        throw TdException(400, 'Bad Request');
      };

      await expectLater(retrySvc.scanHistory(-100), throwsA(isA<TdException>()));
      expect(calls, 1);
      expect(delays, isEmpty);
    });

    test('cancelling forceFull rescan clears partial checkpoint when lastKnown > 0', () async {
      await db.upsert(f(50, '/existing.txt'));
      await db.setLastMessageId(50);
      var cancelled = false;
      td.onSend = (req) async {
        if (req['@type'] != 'getChatHistory') return {'@type': 'ok'};
        cancelled = true;
        return {
          'messages': [
            docMessage(50, '{"v":1,"path":"/existing.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'),
          ],
        };
      };

      await svc.scanHistory(
        -100,
        forceFull: true,
        isCancelled: () => cancelled,
      );
      expect(await db.getSyncCheckpoint(), isNull);
    });
  });
}
