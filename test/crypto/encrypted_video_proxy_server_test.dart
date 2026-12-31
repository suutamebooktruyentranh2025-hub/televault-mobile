import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/crypto/encrypted_video_proxy_server.dart';
import 'package:televault/services/crypto/tvenc_format.dart';

Uint8List _patternBytes(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (i * 73 + 19) & 0xFF;
  }
  return out;
}

Future<Uint8List> _readResponseBytes(HttpClientResponse response) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in response) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

Future<({File encryptedFile, Uint8List fileAesKey, Uint8List plaintext})>
    _createEncryptedFixture(
  Directory tempDir, {
  required int payloadSize,
  int chunkSize = 2048,
  String originalName = 'clip_test.mp4',
  String mimeType = 'video/mp4',
}) async {
  final masterSecret = Uint8List.fromList(
    List<int>.generate(32, (i) => (i * 11 + 5) & 0xFF),
  );
  final plaintext = _patternBytes(payloadSize);
  final sourceFile = File(p.join(tempDir.path, 'source_$payloadSize.bin'));
  await sourceFile.writeAsBytes(plaintext, flush: true);

  final encryptedFile = File(p.join(tempDir.path, 'payload_$payloadSize.tvenc'));
  await TvencCipher.encryptFile(
    source: sourceFile,
    dest: encryptedFile,
    originChatId: -1009876543210,
    masterSecret: masterSecret,
    meta: TvencEmbeddedMeta(
      originalName: originalName,
      mimeType: mimeType,
    ),
    chunkPlaintextSize: chunkSize,
  );

  final raf = await encryptedFile.open(mode: FileMode.read);
  try {
    final header = await TvencCipher.readHeader(raf);
    final derived = await deriveTvencFileKey(masterSecret, header.fileSalt);
    return (
      encryptedFile: encryptedFile,
      fileAesKey: derived.aesKeyBytes,
      plaintext: plaintext,
    );
  } finally {
    await raf.close();
  }
}

void main() {
  late Directory tempDir;
  late HttpClient client;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('encrypted_video_proxy_test_');
    client = HttpClient()..autoUncompress = false;
  });

  tearDown(() {
    client.close(force: true);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('remote TVENC authenticates only requested chunks across a boundary', () async {
    final fixture = await _createEncryptedFixture(tempDir, payloadSize: 10001);
    final bytes = await fixture.encryptedFile.readAsBytes();
    final reads = <int>[];
    final session = await EncryptedVideoProxyServer.startStream(
      name: 'clip.tvenc', size: bytes.length, fileAesKey: fixture.fileAesKey,
      read: (offset, count, {cancelled}) async {
        reads.add(offset);
        return bytes.sublist(offset, offset + count);
      },
    );
    addTearDown(session.dispose);
    final request = await client.getUrl(session.streamUri);
    request.headers.set('Range', 'bytes=4094-4100');
    expect(await _readResponseBytes(await request.close()), fixture.plaintext.sublist(4094,4101));
    expect(reads.where((i) => i > 68), hasLength(2));
  });

  test('HEAD returns 200 with Accept-Ranges, Content-Length, and Content-Type',
      () async {
    final fixture = await _createEncryptedFixture(tempDir, payloadSize: 10000);
    final session = await EncryptedVideoProxyServer.startSession(
      encryptedFile: fixture.encryptedFile,
      fileAesKey: fixture.fileAesKey,
    );
    addTearDown(session.dispose);

    expect(session.streamUri.scheme, 'http');
    expect(session.streamUri.host, '127.0.0.1');
    expect(session.plaintextSize, 10000);
    expect(session.metadata.originalName, 'clip_test.mp4');
    expect(session.metadata.mimeType, 'video/mp4');
    expect(session.streamUri.pathSegments.length, 3);
    expect(session.streamUri.pathSegments[0], 'stream');
    expect(
      session.streamUri.pathSegments[1],
      matches(RegExp(r'^[0-9a-f]{64}$')),
    );
    expect(session.streamUri.pathSegments[2], 'clip_test.mp4');

    final req = await client.openUrl('HEAD', session.streamUri);
    final res = await req.close();
    final body = await _readResponseBytes(res);

    expect(res.statusCode, HttpStatus.ok);
    expect(res.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
    expect(res.headers.value(HttpHeaders.contentLengthHeader), '10000');
    expect(res.headers.value(HttpHeaders.contentTypeHeader), 'video/mp4');
    expect(body, isEmpty);
  });

  test('full GET returns 200 and matches original 10000-byte plaintext',
      () async {
    final fixture = await _createEncryptedFixture(tempDir, payloadSize: 10000);
    final session = await EncryptedVideoProxyServer.startSession(
      encryptedFile: fixture.encryptedFile,
      fileAesKey: fixture.fileAesKey,
    );
    addTearDown(session.dispose);

    final req = await client.getUrl(session.streamUri);
    final res = await req.close();
    final body = await _readResponseBytes(res);

    expect(res.statusCode, HttpStatus.ok);
    expect(res.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
    expect(res.headers.value(HttpHeaders.contentLengthHeader), '10000');
    expect(res.headers.value(HttpHeaders.contentTypeHeader), 'video/mp4');
    expect(body, fixture.plaintext);
  });

  test('serves cross-chunk, open-ended, suffix, clamped, and 416 Range requests',
      () async {
    final fixture = await _createEncryptedFixture(tempDir, payloadSize: 10000);
    final session = await EncryptedVideoProxyServer.startSession(
      encryptedFile: fixture.encryptedFile,
      fileAesKey: fixture.fileAesKey,
    );
    addTearDown(session.dispose);

    // Cross-chunk range spanning chunk 0, chunk 1, and chunk 2.
    {
      final req = await client.getUrl(session.streamUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=2040-4105');
      final res = await req.close();
      final body = await _readResponseBytes(res);

      expect(res.statusCode, HttpStatus.partialContent);
      expect(
        res.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 2040-4105/10000',
      );
      expect(res.headers.value(HttpHeaders.contentLengthHeader), '2066');
      expect(body, fixture.plaintext.sublist(2040, 4106));
    }

    // Open-ended tail probe (MP4 moov seek).
    {
      final req = await client.getUrl(session.streamUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=9500-');
      final res = await req.close();
      final body = await _readResponseBytes(res);

      expect(res.statusCode, HttpStatus.partialContent);
      expect(
        res.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 9500-9999/10000',
      );
      expect(res.headers.value(HttpHeaders.contentLengthHeader), '500');
      expect(body, fixture.plaintext.sublist(9500, 10000));
    }

    // Suffix range.
    {
      final req = await client.getUrl(session.streamUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=-300');
      final res = await req.close();
      final body = await _readResponseBytes(res);

      expect(res.statusCode, HttpStatus.partialContent);
      expect(
        res.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 9700-9999/10000',
      );
      expect(res.headers.value(HttpHeaders.contentLengthHeader), '300');
      expect(body, fixture.plaintext.sublist(9700, 10000));
    }

    // Suffix range larger than file returns entire representation as 206.
    {
      final req = await client.getUrl(session.streamUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=-99999');
      final res = await req.close();
      final body = await _readResponseBytes(res);

      expect(res.statusCode, HttpStatus.partialContent);
      expect(
        res.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 0-9999/10000',
      );
      expect(res.headers.value(HttpHeaders.contentLengthHeader), '10000');
      expect(body, fixture.plaintext);
    }

    // Bounded range whose end exceeds EOF clamps to EOF.
    {
      final req = await client.getUrl(session.streamUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=9900-20000');
      final res = await req.close();
      final body = await _readResponseBytes(res);

      expect(res.statusCode, HttpStatus.partialContent);
      expect(
        res.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 9900-9999/10000',
      );
      expect(res.headers.value(HttpHeaders.contentLengthHeader), '100');
      expect(body, fixture.plaintext.sublist(9900, 10000));
    }

    // Out-of-bounds range returns 416.
    {
      final req = await client.getUrl(session.streamUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=15000-16000');
      final res = await req.close();
      await _readResponseBytes(res);

      expect(res.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      expect(
        res.headers.value(HttpHeaders.contentRangeHeader),
        'bytes */10000',
      );
    }
  });

  test('rejects wrong token with 403 and closes server on dispose', () async {
    final fixture = await _createEncryptedFixture(tempDir, payloadSize: 10000);
    final session = await EncryptedVideoProxyServer.startSession(
      encryptedFile: fixture.encryptedFile,
      fileAesKey: fixture.fileAesKey,
    );

    final segments = List<String>.from(session.streamUri.pathSegments);
    segments[1] = '0' * 64;
    final wrongTokenUri = session.streamUri.replace(pathSegments: segments);

    final badReq = await client.getUrl(wrongTokenUri);
    final badRes = await badReq.close();
    await _readResponseBytes(badRes);
    expect(badRes.statusCode, HttpStatus.forbidden);

    final streamUri = session.streamUri;
    await session.dispose();
    // dispose must be idempotent.
    await session.dispose();

    final freshClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2);
    addTearDown(() => freshClient.close(force: true));

    await expectLater(
      () async {
        final req = await freshClient.getUrl(streamUri);
        await req.close();
      }(),
      throwsA(anyOf(isA<SocketException>(), isA<HttpException>())),
    );
  });

  test('handles parallel Range probes without seek race conditions', () async {
    final fixture = await _createEncryptedFixture(tempDir, payloadSize: 10000);
    final session = await EncryptedVideoProxyServer.startSession(
      encryptedFile: fixture.encryptedFile,
      fileAesKey: fixture.fileAesKey,
    );
    addTearDown(session.dispose);

    final ranges = <(int, int)>[
      (0, 1500),
      (8500, 9999),
      (2040, 4105),
      (6140, 9000),
      (100, 2200),
      (4095, 8192),
    ];

    final results = await Future.wait(
      ranges.map((range) async {
        final req = await client.getUrl(session.streamUri);
        req.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=${range.$1}-${range.$2}',
        );
        final res = await req.close();
        final body = await _readResponseBytes(res);
        return (status: res.statusCode, body: body, range: range);
      }),
    );

    for (final result in results) {
      expect(result.status, HttpStatus.partialContent);
      expect(
        result.body,
        fixture.plaintext.sublist(result.range.$1, result.range.$2 + 1),
      );
    }
  });

  test('sanitizes unsafe originalName in streamUri path segment', () async {
    final fixture = await _createEncryptedFixture(
      tempDir,
      payloadSize: 1024,
      originalName: '../../evil video?.mp4',
    );
    final session = await EncryptedVideoProxyServer.startSession(
      encryptedFile: fixture.encryptedFile,
      fileAesKey: fixture.fileAesKey,
    );
    addTearDown(session.dispose);

    final safeSegment = session.streamUri.pathSegments[2];
    expect(safeSegment, isNot(contains('/')));
    expect(safeSegment, isNot(contains('\\')));
    expect(safeSegment, isNot(contains('..')));
    expect(safeSegment, isNot(contains('?')));
    expect(safeSegment, matches(RegExp(r'^[A-Za-z0-9._-]+$')));

    final req = await client.getUrl(session.streamUri);
    final res = await req.close();
    final body = await _readResponseBytes(res);
    expect(res.statusCode, HttpStatus.ok);
    expect(body, fixture.plaintext);
  });

  test('handles empty encrypted file cleanly', () async {
    final fixture = await _createEncryptedFixture(tempDir, payloadSize: 0);
    final session = await EncryptedVideoProxyServer.startSession(
      encryptedFile: fixture.encryptedFile,
      fileAesKey: fixture.fileAesKey,
    );
    addTearDown(session.dispose);

    final getReq = await client.getUrl(session.streamUri);
    final getRes = await getReq.close();
    final body = await _readResponseBytes(getRes);
    expect(getRes.statusCode, HttpStatus.ok);
    expect(getRes.headers.value(HttpHeaders.contentLengthHeader), '0');
    expect(body, isEmpty);

    final rangeReq = await client.getUrl(session.streamUri);
    rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    final rangeRes = await rangeReq.close();
    await _readResponseBytes(rangeRes);
    expect(rangeRes.statusCode, HttpStatus.requestedRangeNotSatisfiable);
    expect(rangeRes.headers.value(HttpHeaders.contentRangeHeader), 'bytes */0');
  });

  test('fails startSession on wrong key and aborts stream on tampered chunk',
      () async {
    final fixture = await _createEncryptedFixture(tempDir, payloadSize: 10000);
    final wrongKey = Uint8List.fromList(
      fixture.fileAesKey.map((b) => b ^ 0xFF).toList(),
    );

    await expectLater(
      EncryptedVideoProxyServer.startSession(
        encryptedFile: fixture.encryptedFile,
        fileAesKey: wrongKey,
      ),
      throwsA(isA<TvencAuthenticationException>()),
    );

    // Flip a byte inside the final chunk ciphertext on disk.
    final tampered = await fixture.encryptedFile.readAsBytes();
    tampered[tampered.length - 1] ^= 0x01;
    await fixture.encryptedFile.writeAsBytes(tampered, flush: true);

    final session = await EncryptedVideoProxyServer.startSession(
      encryptedFile: fixture.encryptedFile,
      fileAesKey: fixture.fileAesKey,
    );
    addTearDown(session.dispose);

    // Requesting only the tampered chunk fails before headers with 500.
    {
      final req = await client.getUrl(session.streamUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=9500-9999');
      final res = await req.close();
      await _readResponseBytes(res);
      expect(res.statusCode, HttpStatus.internalServerError);
    }

    // Requesting across valid chunk 0 -> tampered final chunk aborts stream.
    await expectLater(
      () async {
        final req = await client.getUrl(session.streamUri);
        final res = await req.close();
        await _readResponseBytes(res);
      }(),
      throwsA(anyOf(isA<HttpException>(), isA<SocketException>())),
    );
  });
}
