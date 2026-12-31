import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/cover_cache_service.dart';
import 'package:televault/utils/cover_picker.dart';

import 'helpers/scripted_td.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cover_cache_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('returns existingLocalPath immediately without calling TDLib', () async {
    final existing = File(p.join(tempDir.path, 'local.jpg'))..writeAsBytesSync([1, 2, 3]);
    final td = ScriptedTd();
    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));

    final result = await svc.getCoverPath(
      chatId: -100,
      messageId: 10,
      existingLocalPath: existing.path,
    );
    expect(result, existing.path);
    expect(td.sent, isEmpty);
    svc.dispose();
  });

  test('prefers document.thumbnail fast path and deduplicates concurrent requests', () async {
    final thumbSrc = File(p.join(tempDir.path, 'thumb.jpg'))..writeAsBytesSync([9, 8, 7]);
    final td = ScriptedTd();
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 42,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'cover.png',
            'thumbnail': {
              'file': {'id': 999},
            },
            'document': {'id': 111, 'size': 500000},
          },
        },
      },
    ];
    td.responses['downloadFile'] = [
      {
        '@type': 'file',
        'id': 999,
        'local': {'is_downloading_completed': true, 'path': thumbSrc.path},
      },
    ];

    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));
    final results = await Future.wait([
      svc.getCoverPath(chatId: -100, messageId: 42),
      svc.getCoverPath(chatId: -100, messageId: 42),
    ]);

    expect(results[0], isNotNull);
    expect(results[0], results[1]);
    expect(File(results[0]!).existsSync(), isTrue);
    expect(td.sent.where((r) => r['@type'] == 'getMessage').length, 1);
    final dlReq = td.sent.singleWhere((r) => r['@type'] == 'downloadFile');
    expect(dlReq['file_id'], 999);
    expect(dlReq['synchronous'], isTrue);

    svc.dispose();
  });

  test('records negative cooldown on failure and skips immediate retry', () async {
    final td = ScriptedTd();
    td.throwOn['getMessage'] = Exception('timeout');
    final svc = CoverCacheService(
      td: td,
      cacheRootPath: p.join(tempDir.path, 'covers'),
      failureCooldown: const Duration(minutes: 1),
    );

    expect(await svc.getCoverPath(chatId: -100, messageId: 55), isNull);
    expect(await svc.getCoverPath(chatId: -100, messageId: 55), isNull);
    expect(td.sent.where((r) => r['@type'] == 'getMessage').length, 1);

    svc.dispose();
  });

  test('prefetchCovers skips cached, downloads uncached, emits progress and onCoverCached', () async {
    final existing = File(p.join(tempDir.path, 'existing.jpg'))..writeAsBytesSync([1, 2, 3]);
    final thumbSrc = File(p.join(tempDir.path, 'thumb2.jpg'))..writeAsBytesSync([4, 5, 6]);
    final td = ScriptedTd();
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 20,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'cover.jpg',
            'thumbnail': {
              'file': {'id': 200},
            },
            'document': {'id': 201, 'size': 1000},
          },
        },
      },
    ];
    td.responses['downloadFile'] = [
      {
        '@type': 'file',
        'id': 200,
        'local': {'is_downloading_completed': true, 'path': thumbSrc.path},
      },
    ];

    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));
    final events = <CoverPrefetchProgress>[];
    final cachedEvents = <int>[];
    final sub1 = svc.prefetchProgress.stream.listen(events.add);
    final sub2 = svc.onCoverCached.stream.listen((e) => cachedEvents.add(e.messageId));

    final summary = await svc.prefetchCovers(
      chatId: -100,
      targets: [
        CoverPrefetchTarget(
          folderPath: '/A/',
          folderName: 'A',
          messageId: 10,
          localPath: existing.path,
        ),
        const CoverPrefetchTarget(
          folderPath: '/B/',
          folderName: 'B',
          messageId: 20,
        ),
      ],
      concurrency: 2,
    );

    expect(summary.running, isFalse);
    expect(summary.cancelled, isFalse);
    expect(summary.total, 2);
    expect(summary.processed, 2);
    expect(summary.cached, 1);
    expect(summary.downloaded, 1);
    expect(summary.failed, 0);
    await Future<void>.delayed(Duration.zero);
    expect(cachedEvents, [20]);
    expect(events.any((e) => e.running), isTrue);
    expect(events.last.running, isFalse);

    await sub1.cancel();
    await sub2.cancel();
    svc.dispose();
  });

  test('prefetchCovers handles empty targets and supports cancelPrefetch', () async {
    final td = ScriptedTd();
    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));
    final empty = await svc.prefetchCovers(chatId: -100, targets: const []);
    expect(empty.total, 0);
    expect(empty.running, isFalse);

    svc.cancelPrefetch();
    final cancelled = await svc.prefetchCovers(
      chatId: -100,
      targets: const [
        CoverPrefetchTarget(folderPath: '/A/', folderName: 'A', messageId: 1),
      ],
    );
    // Calling cancel before starting is reset by prefetchCovers; cancel during run stops workers.
    expect(cancelled.total, 1);
    svc.dispose();
  });

  test('getMemoryCachedPath returns null before fetch and cached path after fetch', () async {
    final thumbSrc = File(p.join(tempDir.path, 'mem_thumb.jpg'))..writeAsBytesSync([1, 2, 3]);
    final td = ScriptedTd();
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 77,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'cover.jpg',
            'thumbnail': {
              'file': {'id': 770},
            },
            'document': {'id': 771, 'size': 1000},
          },
        },
      },
    ];
    td.responses['downloadFile'] = [
      {
        '@type': 'file',
        'id': 770,
        'local': {'is_downloading_completed': true, 'path': thumbSrc.path},
      },
    ];

    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));
    expect(svc.getMemoryCachedPath(-100, 77), isNull);

    final resolved = await svc.getCoverPath(chatId: -100, messageId: 77);
    expect(resolved, isNotNull);
    expect(svc.getMemoryCachedPath(-100, 77), resolved);
    svc.dispose();
  });

  test('isCancelled while waiting skips TDLib and does not poison failure cooldown', () async {
    final thumb1 = File(p.join(tempDir.path, 't1.jpg'))..writeAsBytesSync([1, 1, 1]);
    final thumb2 = File(p.join(tempDir.path, 't2.jpg'))..writeAsBytesSync([2, 2, 2]);
    final td = ScriptedTd();
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 1,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'c1.jpg',
            'thumbnail': {'file': {'id': 101}},
            'document': {'id': 102, 'size': 100},
          },
        },
      },
      {
        '@type': 'message',
        'id': 2,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'c2.jpg',
            'thumbnail': {'file': {'id': 201}},
            'document': {'id': 202, 'size': 100},
          },
        },
      },
    ];
    td.responses['downloadFile'] = [
      {
        '@type': 'file',
        'id': 101,
        'local': {'is_downloading_completed': true, 'path': thumb1.path},
      },
      {
        '@type': 'file',
        'id': 201,
        'local': {'is_downloading_completed': true, 'path': thumb2.path},
      },
    ];

    final svc = CoverCacheService(
      td: td,
      cacheRootPath: p.join(tempDir.path, 'covers'),
      maxConcurrent: 1,
    );

    var cancelled = false;
    final f1 = svc.getCoverPath(chatId: -100, messageId: 1);
    final f2 = svc.getCoverPath(
      chatId: -100,
      messageId: 2,
      isCancelled: () => cancelled,
    );
    cancelled = true;

    final r1 = await f1;
    final r2 = await f2;
    expect(r1, isNotNull);
    expect(r2, isNull);
    expect(td.sent.where((r) => r['@type'] == 'getMessage').length, 1);

    // Retry without cancellation should succeed (not blocked by _failedUntil).
    final r2Retry = await svc.getCoverPath(chatId: -100, messageId: 2);
    expect(r2Retry, isNotNull);
    expect(File(r2Retry!).existsSync(), isTrue);
    expect(td.sent.where((r) => r['@type'] == 'getMessage').length, 2);
    svc.dispose();
  });

  test('shared in-flight download proceeds if one caller cancels and another stays active', () async {
    final thumb1 = File(p.join(tempDir.path, 's1.jpg'))..writeAsBytesSync([3, 3, 3]);
    final thumb2 = File(p.join(tempDir.path, 's2.jpg'))..writeAsBytesSync([4, 4, 4]);
    final td = ScriptedTd();
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 1,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'c1.jpg',
            'thumbnail': {'file': {'id': 301}},
            'document': {'id': 302, 'size': 100},
          },
        },
      },
      {
        '@type': 'message',
        'id': 2,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'c2.jpg',
            'thumbnail': {'file': {'id': 401}},
            'document': {'id': 402, 'size': 100},
          },
        },
      },
    ];
    td.responses['downloadFile'] = [
      {
        '@type': 'file',
        'id': 301,
        'local': {'is_downloading_completed': true, 'path': thumb1.path},
      },
      {
        '@type': 'file',
        'id': 401,
        'local': {'is_downloading_completed': true, 'path': thumb2.path},
      },
    ];

    final svc = CoverCacheService(
      td: td,
      cacheRootPath: p.join(tempDir.path, 'covers'),
      maxConcurrent: 1,
    );

    var callerACancelled = false;
    final f1 = svc.getCoverPath(chatId: -100, messageId: 1);
    final fA = svc.getCoverPath(
      chatId: -100,
      messageId: 2,
      isCancelled: () => callerACancelled,
    );
    final fB = svc.getCoverPath(
      chatId: -100,
      messageId: 2,
      // Guarantees fB is registered alongside fA before fA flips to cancelled.
      isCancelled: () {
        callerACancelled = true;
        return false;
      },
    );

    final results = await Future.wait([f1, fA, fB]);
    expect(callerACancelled, isTrue);
    expect(results[0], isNotNull);
    expect(results[1], isNotNull);
    expect(results[2], isNotNull);
    expect(results[1], results[2]);
    expect(td.sent.where((r) => r['@type'] == 'getMessage').length, 2);
    svc.dispose();
  });

  test('cancels TDLib download when cover request times out', () async {
    final td = ScriptedTd();
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 88,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'slow.jpg',
            'thumbnail': {'file': {'id': 880}},
            'document': {'id': 881, 'size': 1000},
          },
        },
      },
    ];
    td.responses['downloadFile'] = [
      {
        '@type': 'file',
        'id': 880,
        'local': {'is_downloading_completed': false},
      },
    ];

    final svc = CoverCacheService(
      td: td,
      cacheRootPath: p.join(tempDir.path, 'covers'),
      requestTimeout: const Duration(milliseconds: 40),
    );
    final result = await svc.getCoverPath(chatId: -100, messageId: 88);
    expect(result, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final cancelReq = td.sent.where((r) => r['@type'] == 'cancelDownloadFile').toList();
    expect(cancelReq, hasLength(1));
    expect(cancelReq.first['file_id'], 880);
    expect(cancelReq.first['only_if_pending'], false);
    svc.dispose();
  });
}
