import 'dart:typed_data';
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/crypto/encrypted_video_proxy_server.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/services/telegram/video_source.dart';

class FakeTd implements TdSender {
  final Map<int, File> files;
  FakeTd(this.files);
  bool hidden = false;
  bool complete = false;
  bool stall = false;
  bool stallUntilCancel = false;
  bool stallUntilNetworkReset = false;
  bool activeWhileStalled = false;
  int? overrideSize;
  int? overrideExpectedSize;
  final requests = <Map<String, dynamic>>[];
  final ready = <int, (int, int)>{};
  final events = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get updates => events.stream;
  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) async {
    requests.add(request);
    final type = request['@type'];
    if (type == 'setNetworkType') {
      if (stallUntilNetworkReset) {
        stallUntilNetworkReset = false;
        stall = false;
      }
      return {'@type': 'ok'};
    }
    final id = request['file_id'] as int;
    final offset = request['offset'] as int? ?? 0;
    if (type == 'readFilePart') {
      return {
        'data': base64Encode(
          files[id]!.readAsBytesSync().sublist(
            offset,
            offset + (request['count'] as int),
          ),
        ),
      };
    }
    if (type == 'cancelDownloadFile') {
      if (stallUntilCancel) {
        stallUntilCancel = false;
        stall = false;
      }
    }
    if (type == 'deleteFile') ready.remove(id);
    if (type == 'downloadFile' && !stall && !stallUntilCancel && !stallUntilNetworkReset) {
      ready[id] = (offset, offset + (request['limit'] as int));
    }
    final span = ready[id];
    if (type == 'getFileDownloadedPrefixSize') {
      return {
        'size': span != null && offset >= span.$1 && offset < span.$2
            ? span.$2 - offset
            : 0,
      };
    }
    final isStalled = stall || stallUntilCancel || stallUntilNetworkReset;
    return {
      'size': overrideSize ?? files[id]!.lengthSync(),
      if (overrideExpectedSize != null) 'expected_size': overrideExpectedSize,
      'local': {
        'path': hidden ? '' : files[id]!.path,
        'can_be_downloaded': true,
        'is_downloading_completed': complete,
        'is_downloading_active': isStalled && activeWhileStalled,
        'downloaded_size': span == null ? 0 : span.$2 - span.$1,
      },
    };
  }
}

void main() {
  late FakeTd td;
  late TelegramVideoSource source;
  setUp(() async {
    final dir = Directory.systemTemp.createTempSync();
    td = FakeTd({
      1: await File('${dir.path}/1').writeAsBytes([0, 1, 2, 3]),
      2: await File('${dir.path}/2').writeAsBytes([4, 5, 6, 7]),
    });
    source = TelegramVideoSource(
      td: td,
      resolve: (id) async => id,
      size: 8,
      parts: const [
        VaultFilePart(messageId: 2, offset: 4, size: 4),
        VaultFilePart(messageId: 1, offset: 0, size: 4),
      ],
    );
    addTearDown(() async {
      await source.dispose();
      await td.events.close();
      dir.deleteSync(recursive: true);
    });
  });
  test(
    'HTTP HEAD fetches nothing, range crosses parts, suffix reuses cache',
    () async {
      final session = await EncryptedVideoProxyServer.startStream(
        name: 'a.mp4',
        size: 8,
        read: source.read,
      );
      addTearDown(session.dispose);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      await (await (await client.headUrl(
        session.streamUri,
      )).close()).drain<void>();
      expect(td.requests, isEmpty);
      for (final range in ['2-5', '-2']) {
        final request = await client.getUrl(session.streamUri);
        request.headers.set('Range', 'bytes=$range');
        final response = await request.close();
        expect(response.statusCode, 206);
        expect(
          await response.expand((b) => b).toList(),
          range == '2-5' ? [2, 3, 4, 5] : [6, 7],
        );
      }
      final downloads = td.requests.where((r) => r['@type'] == 'downloadFile');
      expect(downloads.map((r) => r['offset']), [2, 0]);
      expect(downloads.map((r) => r['limit']), [2, 4]);
    },
  );
  test(
    'large sparse video seeks without fetching the middle and respects the budget',
    () async {
      const size = 16 * 1024 * 1024;
      final file = await td.files[1]!.open(mode: FileMode.append);
      await file.setPosition(size - 1);
      await file.writeByte(99);
      await file.close();
      final video = TelegramVideoSource(
        td: td,
        resolve: (id) async => id,
        size: size,
        cacheBudget: 0,
        parts: const [VaultFilePart(messageId: 1, offset: 0, size: size)],
      );
      addTearDown(video.dispose);
      final session = await EncryptedVideoProxyServer.startStream(
        name: 'probe.mp4',
        size: size,
        read: video.read,
      );
      addTearDown(session.dispose);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      for (final range in ['0-1', '-1']) {
        final request = await client.getUrl(session.streamUri);
        request.headers.set('Range', 'bytes=$range');
        final response = await request.close();
        expect(response.statusCode, 206);
        expect(
          await response.expand((b) => b).toList(),
          range == '-1' ? [99] : [0, 1],
        );
        expect(td.ready, isEmpty);
      }
      final downloads = td.requests.where((r) => r['@type'] == 'downloadFile');
      expect(downloads.map((r) => r['offset']), [0, size - 1]);
      expect(downloads.map((r) => r['limit']), [256 * 1024, 1]);
    },
  );
  test('completed native files are read without takeover or removal', () async {
    td.complete = true;
    expect(await source.read(0, 2), [0, 1]);
    await source.dispose();
    expect(td.requests.map((r) => r['@type']), ['getFile']);
  });
  test(
    'seek supersedes an open-ended GET even before socket teardown',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      var obsolete = false;
      final session = await EncryptedVideoProxyServer.startStream(
        name: 'seek.mp4',
        size: 512 * 1024,
        read: (offset, count, {cancelled}) async {
          if (offset == 0) {
            started.complete();
            await release.future;
            obsolete = cancelled!();
          }
          return Uint8List(count);
        },
      );
      addTearDown(session.dispose);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final first = await client.getUrl(session.streamUri);
      first.headers.set('Range', 'bytes=0-');
      final pending = first.close().then((res) => res.drain<void>());
      await started.future;
      final seek = await client.getUrl(session.streamUri);
      seek.headers.set('Range', 'bytes=524280-');
      final response = await seek.close();
      expect(response.statusCode, 206);
      await response.drain<void>();
      release.complete();
      await pending;
      expect(obsolete, isTrue);
    },
  );
  test(
    'background thumbnails limit total requests across multipart seeks',
    () async {
      final preview = TelegramVideoSource(
        td: td,
        resolve: (id) async => id,
        size: 8,
        previewBudget: 5,
        parts: const [
          VaultFilePart(messageId: 1, offset: 0, size: 4),
          VaultFilePart(messageId: 2, offset: 4, size: 4),
        ],
      );
      addTearDown(preview.dispose);
      expect(await preview.read(0, 5), [0, 1, 2, 3, 4]);
      await expectLater(preview.read(5, 1), throwsStateError);
      final downloads = td.requests.where((r) => r['@type'] == 'downloadFile');
      expect(downloads.map((r) => r['limit']), [4, 1]);
      expect(downloads.map((r) => r['priority']), [1, 1]);
    },
  );

  test(
    'background preview never redirects an active player to another offset',
    () async {
      expect(await source.read(3, 1), [3]);
      final preview = TelegramVideoSource(
        td: td,
        resolve: (id) async => id,
        size: 4,
        previewBudget: 4,
        parts: const [VaultFilePart(messageId: 1, offset: 0, size: 4)],
      );
      addTearDown(preview.dispose);
      await expectLater(preview.read(0, 1), throwsStateError);
      expect(
        td.requests.where((r) => r['@type'] == 'downloadFile'),
        hasLength(1),
      );
    },
  );

  test('full download owns offset and survives stream close', () async {
    td.acquireDownload(1);
    final read = source.read(1, 2);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    td.ready[1] = (0, 4);
    td.events.add({
      '@type': 'updateFile',
      'file': {'id': 1},
    });
    expect(await read, [1, 2]);
    await source.dispose();
    expect(
      td.requests.where(
        (r) => [
          'downloadFile',
          'cancelDownloadFile',
          'deleteFile',
        ].contains(r['@type']),
      ),
      isEmpty,
    );
    expect(td.releaseDownload(1), isTrue);
  });
  test('uses TDLib bytes when the native cache path is unavailable', () async {
    td.hidden = true;
    expect(await source.read(1, 2).timeout(const Duration(seconds: 1)), [1, 2]);
    expect(
      td.requests.singleWhere((r) => r['@type'] == 'readFilePart')['count'],
      2,
    );
  });
  test('a cancelled read releases the offset for a new seek', () async {
    td.stall = true;
    var aborted = false;
    final first = source.read(0, 1, cancelled: () => aborted);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    aborted = true;
    td.stall = false;
    await expectLater(
      first.timeout(const Duration(seconds: 1)),
      throwsStateError,
    );
    expect(await source.read(3, 1), [3]);
  });
  test(
    'clean up partial data after interruption, preserve existing complete files',
    () async {
      td.ready[1] = (1, 3);
      expect(await source.read(0, 1), [0]);
      await source.dispose();
      expect(td.ready.containsKey(1), isFalse);
    },
  );
  test('close after handoff never deletes the full transfer', () async {
    expect(await source.read(0, 1), [0]);
    td.acquireDownload(1);
    td.releaseDownload(1);
    await source.dispose();
    expect(td.ready.containsKey(1), isTrue);
  });
  test('rejects missing bytes and use after close', () async {
    expect(
      () => TelegramVideoSource(
        td: td,
        resolve: (id) async => id,
        size: 5,
        parts: const [VaultFilePart(messageId: 1, offset: 1, size: 4)],
      ),
      throwsFormatException,
    );
    await source.dispose();
    await expectLater(source.read(0, 1), throwsStateError);
  });

  test('accepts size=0 with matching expected_size and rejects non-zero mismatch', () async {
    td.overrideSize = 0;
    td.overrideExpectedSize = 4;
    expect(await source.read(0, 2), [0, 1]);

    td.overrideSize = 9;
    td.overrideExpectedSize = null;
    await expectLater(source.read(2, 2), throwsFormatException);
  });

  test('clears failed resolve future so subsequent read retries cleanly', () async {
    var attempts = 0;
    final retrying = TelegramVideoSource(
      td: td,
      resolve: (id) async {
        attempts++;
        if (attempts == 1) throw TdException(500, 'Transient cold start error');
        return id;
      },
      size: 4,
      parts: const [VaultFilePart(messageId: 1, offset: 0, size: 4)],
    );
    addTearDown(retrying.dispose);

    await expectLater(retrying.read(0, 2), throwsA(isA<TdException>()));
    expect(await retrying.read(0, 2), [0, 1]);
    expect(attempts, 2);
  });

  test('stall kick cancels stuck download and refreshes resolve before retry', () async {
    var resolveCount = 0;
    td.stallUntilCancel = true;
    td.activeWhileStalled = true;
    final video = TelegramVideoSource(
      td: td,
      resolve: (id) async {
        resolveCount++;
        return id;
      },
      size: 4,
      parts: const [VaultFilePart(messageId: 1, offset: 0, size: 4)],
      stallKickInterval: const Duration(milliseconds: 40),
      stallTimeout: const Duration(milliseconds: 500),
    );
    addTearDown(video.dispose);

    expect(await video.read(0, 2), [0, 1]);
    expect(resolveCount, greaterThanOrEqualTo(2));
    final types = td.requests.map((r) => r['@type']).toList();
    final firstDownload = types.indexOf('downloadFile');
    final cancelIdx = types.indexOf('cancelDownloadFile', firstDownload + 1);
    final retryDownload = types.indexOf('downloadFile', cancelIdx + 1);
    expect(firstDownload, greaterThanOrEqualTo(0));
    expect(cancelIdx, greaterThan(firstDownload));
    expect(retryDownload, greaterThan(cancelIdx));
  });

  test('persistent stall triggers setNetworkType reset and recovers', () async {
    td.stallUntilNetworkReset = true;
    td.activeWhileStalled = true;
    final video = TelegramVideoSource(
      td: td,
      resolve: (id) async => id,
      size: 4,
      parts: const [VaultFilePart(messageId: 1, offset: 0, size: 4)],
      stallKickInterval: const Duration(milliseconds: 40),
      stallTimeout: const Duration(milliseconds: 800),
    );
    addTearDown(video.dispose);

    expect(await video.read(0, 2), [0, 1]);
    final resets = td.requests.where((r) => r['@type'] == 'setNetworkType');
    expect(resets, isNotEmpty);
    expect(resets.first['type'], {'@type': 'networkTypeOther'});
  });

  test('stall refresh is bounded by remaining stallTimeout', () async {
    td.stall = true;
    td.activeWhileStalled = true;
    var resolveCalls = 0;
    final video = TelegramVideoSource(
      td: td,
      resolve: (id) async {
        resolveCalls++;
        if (resolveCalls >= 2) {
          await Future<void>.delayed(const Duration(seconds: 2));
        }
        return id;
      },
      size: 4,
      parts: const [VaultFilePart(messageId: 1, offset: 0, size: 4)],
      stallKickInterval: const Duration(milliseconds: 40),
      stallTimeout: const Duration(milliseconds: 160),
    );
    addTearDown(video.dispose);

    final sw = Stopwatch()..start();
    await expectLater(video.read(0, 2), throwsA(isA<TimeoutException>()));
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(600));
  });

  test('cancellation aborts a hanging stall refresh promptly', () async {
    td.stall = true;
    td.activeWhileStalled = true;
    var resolveCalls = 0;
    var cancelled = false;
    final refreshStarted = Completer<void>();
    final video = TelegramVideoSource(
      td: td,
      resolve: (id) async {
        resolveCalls++;
        if (resolveCalls >= 2) {
          if (!refreshStarted.isCompleted) refreshStarted.complete();
          await Future<void>.delayed(const Duration(seconds: 2));
        }
        return id;
      },
      size: 4,
      parts: const [VaultFilePart(messageId: 1, offset: 0, size: 4)],
      stallKickInterval: const Duration(milliseconds: 30),
      stallTimeout: const Duration(seconds: 5),
    );
    addTearDown(video.dispose);

    final sw = Stopwatch()..start();
    final readFuture = video.read(0, 2, cancelled: () => cancelled);
    await refreshStarted.future;
    cancelled = true;
    await expectLater(readFuture, throwsStateError);
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('stall refresh switches to new file_id returned by resolve', () async {
    td.stallUntilCancel = true;
    td.activeWhileStalled = true;
    var resolveCalls = 0;
    final video = TelegramVideoSource(
      td: td,
      resolve: (id) async {
        resolveCalls++;
        return resolveCalls == 1 ? 1 : 2;
      },
      size: 4,
      parts: const [VaultFilePart(messageId: 1, offset: 0, size: 4)],
      stallKickInterval: const Duration(milliseconds: 40),
      stallTimeout: const Duration(milliseconds: 600),
    );
    addTearDown(video.dispose);

    // File 2 contains [4, 5, 6, 7].
    expect(await video.read(0, 2), [4, 5]);
    expect(resolveCalls, greaterThanOrEqualTo(2));
  });
}
