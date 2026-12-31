import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:televault/services/crypto/tvenc_format.dart';

typedef StreamRead = Future<Uint8List> Function(
  int offset, int count, {bool Function()? cancelled}
);

/// Active loopback streaming session for plain or authenticated `TVENC1` video.
class EncryptedVideoSession {
  EncryptedVideoSession._({
    required this.streamUri,
    required this.metadata,
    required this.plaintextSize,
    required Future<void> Function() onDispose,
  }) : _onDispose = onDispose;

  final Uri streamUri;
  final TvencEmbeddedMeta metadata;
  final int plaintextSize;
  final Future<void> Function() _onDispose;
  Future<void>? _disposeFuture;

  /// Closes the loopback HTTP server and zeroizes cached chunks and key copy.
  Future<void> dispose() => _disposeFuture ??= _onDispose();
}

/// Loopback HTTP Range proxy with optional authenticated TVENC1 decryption.
class EncryptedVideoProxyServer {
  EncryptedVideoProxyServer._();

  static const int _aes256KeyLength = 32;
  static const int _gcmTagLength = 16;
  static const int _tokenByteLength = 32;
  static const String _fallbackFileName = 'video.mp4';
  static final RegExp _rangePattern = RegExp(r'^bytes=(\d*)-(\d*)$', caseSensitive: false);
  static final RegExp _unsafeFileNameChars = RegExp(r'[^A-Za-z0-9._-]');
  static final RegExp _repeatedDots = RegExp(r'\.{2,}');
  static final RegExp _leadingDots = RegExp(r'^\.+');

  /// Validates [encryptedFile] with [fileAesKey] and starts a session bound to `127.0.0.1`.
  static Future<EncryptedVideoSession> startSession({
    required File encryptedFile,
    required Uint8List fileAesKey,
    int maxCachedChunks = 2,
  }) async {
    return startStream(
      name: encryptedFile.path,
      size: await encryptedFile.length(),
      fileAesKey: fileAesKey,
      maxCachedChunks: maxCachedChunks,
      read: (offset, count, {cancelled}) async {
        final file = await encryptedFile.open();
        try {
          await file.setPosition(offset);
          return await file.read(count);
        } finally {
          await file.close();
        }
      },
    );
  }

  /// The reader returns an owned buffer which may be cleared after use.
  static Future<EncryptedVideoSession> startStream({
    required String name,
    required int size,
    required StreamRead read,
    Uint8List? fileAesKey,
    int maxCachedChunks = 2,
  }) async {
    if (fileAesKey != null && fileAesKey.length != _aes256KeyLength) {
      throw ArgumentError('Invalid key length');
    }
    if (maxCachedChunks < 0 || size < 0) {
      throw ArgumentError('Negative cache capacity or size');
    }
    final keyCopy = fileAesKey == null ? Uint8List(0) : Uint8List.fromList(fileAesKey);
    HttpServer? server;
    try {
      TvencHeader? header;
      final TvencEmbeddedMeta metadata;
      if (fileAesKey != null) {
        header = await TvencCipher.readHeaderFrom(read);
        metadata = await TvencCipher.decryptMetadataFrom(read, header, keyCopy);
        if (header.chunkPlaintextSize > 64 * 1024 * 1024 ||
            header.dataStartOffset + header.originalPlaintextSize +
                header.totalChunks * _gcmTagLength != size) {
          throw const TvencAuthenticationException('Invalid TVENC1 size');
        }
      } else {
        metadata = TvencEmbeddedMeta(originalName: name, mimeType: switch(name.split('.').last.toLowerCase()) {
          'mp4' || 'm4v' => 'video/mp4',
          'mkv' => 'video/x-matroska',
          'mov' => 'video/quicktime',
          'webm' => 'video/webm',
          'avi' => 'video/x-msvideo',
          _ => 'application/octet-stream',
        });
      }

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final token = _generateHexToken(_tokenByteLength);
      final safeOrigName = _sanitizeFileName(metadata.originalName);
      final streamUri = Uri(
        scheme: 'http',
        host: server.address.address,
        port: server.port,
        pathSegments: <String>['stream', token, safeOrigName],
      );

      final handler = _ProxySessionState(
        server: server,
        read: read,
        size: size,
        header: header,
        metadata: metadata,
        fileAesKey: keyCopy,
        token: token,
        safeOrigName: safeOrigName,
        maxCachedChunks: maxCachedChunks,
      );
      handler.start();

      return EncryptedVideoSession._(
        streamUri: streamUri,
        metadata: metadata,
        plaintextSize: header?.originalPlaintextSize ?? size,
        onDispose: handler.dispose,
      );
    } catch (_) {
      _ProxySessionState._zeroBytes(keyCopy);
      await server?.close(force: true);
      rethrow;
    }
  }

  static String _generateHexToken(int byteLength) {
    final rng = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < byteLength; i++) {
      buffer.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static String _sanitizeFileName(String rawName) {
    final lastSlash = rawName.lastIndexOf('/');
    final lastBackslash = rawName.lastIndexOf('\\');
    final sepIndex = lastSlash > lastBackslash ? lastSlash : lastBackslash;
    final baseName = sepIndex >= 0 ? rawName.substring(sepIndex + 1) : rawName;

    var cleaned = baseName
        .replaceAll(_unsafeFileNameChars, '_')
        .replaceAll(_repeatedDots, '.')
        .replaceFirst(_leadingDots, '');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      cleaned = _fallbackFileName;
    }
    return cleaned;
  }
}

sealed class _ParsedRange {
  const _ParsedRange();
}

class _FullRange extends _ParsedRange {
  const _FullRange();
}

class _PartialRange extends _ParsedRange {
  const _PartialRange(this.start, this.end);

  final int start;
  final int end;
}

class _UnsatisfiableRange extends _ParsedRange {
  const _UnsatisfiableRange();
}

class _ProxySessionState {
  static const _plainBlockSize = 256 * 1024;

  _ProxySessionState({
    required this.server,
    required this.read,
    required this.size,
    required this.header,
    required this.metadata,
    required this.fileAesKey,
    required this.token,
    required this.safeOrigName,
    required this.maxCachedChunks,
  }) : _contentType = _parseContentType(metadata.mimeType);

  final HttpServer server;
  final StreamRead read;
  final int size;
  final TvencHeader? header;
  final TvencEmbeddedMeta metadata;
  final Uint8List fileAesKey;
  final String token;
  final String safeOrigName;
  final int maxCachedChunks;
  final ContentType _contentType;

  final LinkedHashMap<int, Uint8List> _chunkCache =
      LinkedHashMap<int, Uint8List>();
  bool _disposed = false;
  int _playbackGeneration = 0;

  void start() {
    server.listen(
      (HttpRequest request) {
        unawaited(_handleRequest(request));
      },
      onError: (_) {
        // Ignore socket teardown errors; dispose() handles server shutdown.
      },
    );
  }

  static void _zeroBytes(Uint8List bytes) {
    try {
      bytes.fillRange(0, bytes.length, 0);
    } on UnsupportedError {
      // Unmodifiable typed-data view from platform crypto cannot be mutated.
    }
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    try {
      await server.close(force: true);
    } catch (_) {
      // Ignore close errors during teardown.
    }
    _clearCache();
    _zeroBytes(fileAesKey);
  }

  void _clearCache() {
    for (final chunk in _chunkCache.values) {
      _zeroBytes(chunk);
    }
    _chunkCache.clear();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    var headersSent = false;
    var disconnected = false;
    unawaited(response.done.then<void>((_) { disconnected = true; },
        onError: (Object _) { disconnected = true; }));

    try {
      if (_disposed) {
        await _sendEmpty(response, HttpStatus.serviceUnavailable);
        return;
      }

      final segments = request.uri.pathSegments;
      if (segments.isEmpty || segments[0] != 'stream') {
        await _sendEmpty(response, HttpStatus.notFound);
        return;
      }
      if (segments.length < 2 || !_constantTimeEquals(segments[1], token)) {
        await _sendEmpty(response, HttpStatus.forbidden);
        return;
      }
      if (segments.length != 3 || segments[2] != safeOrigName) {
        await _sendEmpty(response, HttpStatus.notFound);
        return;
      }

      final method = request.method.toUpperCase();
      if (method != 'GET' && method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        response.headers.contentLength = 0;
        await response.close();
        return;
      }

      final totalSize = header?.originalPlaintextSize ?? size;
      final rangeValues = request.headers[HttpHeaders.rangeHeader];
      final rawRangeHeader = (rangeValues != null && rangeValues.length == 1)
          ? rangeValues.first
          : null;
      final parsedRange = _parseRangeHeader(rawRangeHeader, totalSize);

      if (parsedRange is _UnsatisfiableRange) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalSize');
        response.headers.contentLength = 0;
        await response.close();
        return;
      }

      final isPartial = parsedRange is _PartialRange;
      final int start;
      final int end;
      if (parsedRange is _PartialRange) {
        start = parsedRange.start;
        end = parsedRange.end;
      } else {
        start = 0;
        end = totalSize - 1;
      }
      final contentLength = totalSize == 0 ? 0 : (end - start + 1);

      if (method == 'HEAD' || contentLength == 0) {
        _writeMediaHeaders(
          response,
          isPartial: isPartial,
          start: start,
          end: end,
          totalSize: totalSize,
          contentLength: contentLength,
        );
        await response.close();
        return;
      }

      // MPV may leave a read-to-EOF socket open after seeking. Supersede
      // that stream only. Explicit bounded ranges can still run concurrently.
      final playback = rawRangeHeader == null ||
          RegExp(r'^bytes=\d+-$', caseSensitive: false).hasMatch(rawRangeHeader.trim());
      final generation = playback ? ++_playbackGeneration : null;
      bool superseded() => generation != null && generation != _playbackGeneration;
      final chunkSize = header?.chunkPlaintextSize ?? _plainBlockSize;
      final firstChunk = start ~/ chunkSize;
      final lastChunk = end ~/ chunkSize;

      for (var chunkIndex = firstChunk; chunkIndex <= lastChunk; chunkIndex++) {
        final chunkStartOffset = chunkIndex * chunkSize;
        final sliceStart = chunkIndex == firstChunk ? start - chunkStartOffset : 0;
        final chunkEndOffset =
            min(chunkStartOffset + chunkSize, totalSize) - 1;
        final sliceEndExclusive =
            (chunkIndex == lastChunk ? end : chunkEndOffset) -
                chunkStartOffset +
                1;

        if (disconnected || _disposed) return;
        if (superseded()) throw const SocketException('Playback moved');
        final slice = await _readChunkSlice(
          () => disconnected || _disposed || superseded(),
          chunkIndex,
          sliceStart,
          sliceEndExclusive,
        );
        try {
          if (disconnected || _disposed) return;
          if (superseded()) throw const SocketException('Playback moved');
          if (!headersSent) {
            _writeMediaHeaders(
              response,
              isPartial: isPartial,
              start: start,
              end: end,
              totalSize: totalSize,
              contentLength: contentLength,
            );
            response.bufferOutput = false;
            headersSent = true;
          }
          response.add(slice);
          await response.flush();
        } finally {
          _zeroBytes(slice);
        }
      }

      await response.close();
    } catch (_) {
      if (!headersSent) {
        try {
          await _sendEmpty(
            response,
            _disposed
                ? HttpStatus.serviceUnavailable
                : HttpStatus.internalServerError,
          );
        } catch (_) {
          // Ignore errors when the client socket is already closed.
        }
      } else {
        try {
          response.addError(const SocketException('Stream aborted'));
          await response.close();
        } catch (_) {
          // Ignore errors when aborting a partially written response.
        }
      }
    }
  }

  /// Copies the requested slice synchronously on cache hits so concurrent LRU
  /// evictions or `dispose()` zeroization can never corrupt in-flight writes.
  Future<Uint8List> _readChunkSlice(
    bool Function() cancelled,
    int chunkIndex,
    int sliceStart,
    int sliceEndExclusive,
  ) async {
    if (_disposed) {
      throw StateError('EncryptedVideoSession has been disposed');
    }

    final header = this.header;
    if (header == null) {
      final length = sliceEndExclusive - sliceStart;
      final bytes = await read(chunkIndex * _plainBlockSize + sliceStart, length, cancelled: cancelled);
      if (bytes.length != length) throw const FormatException('Short read');
      return bytes;
    }
    final cached = _chunkCache.remove(chunkIndex);
    if (cached != null) {
      _chunkCache[chunkIndex] = cached;
      return cached.sublist(sliceStart, sliceEndExclusive);
    }

    final plain = await TvencCipher.decryptChunkFrom(
      (offset, count) => read(offset, count, cancelled: cancelled),
      size,
      header,
      fileAesKey,
      chunkIndex,
    );
    if (_disposed) {
      _zeroBytes(plain);
      throw StateError('EncryptedVideoSession has been disposed');
    }

    final slice = plain.sublist(sliceStart, sliceEndExclusive);
    if (maxCachedChunks == 0) {
      _zeroBytes(plain);
      return slice;
    }

    final existing = _chunkCache.remove(chunkIndex);
    if (existing != null) {
      _chunkCache[chunkIndex] = existing;
      _zeroBytes(plain);
      return slice;
    }

    while (_chunkCache.length >= maxCachedChunks) {
      final oldestKey = _chunkCache.keys.first;
      final evicted = _chunkCache.remove(oldestKey);
      if (evicted != null) {
        _zeroBytes(evicted);
      }
    }
    _chunkCache[chunkIndex] = plain;
    return slice;
  }

  void _writeMediaHeaders(
    HttpResponse response, {
    required bool isPartial,
    required int start,
    required int end,
    required int totalSize,
    required int contentLength,
  }) {
    response.statusCode =
        isPartial ? HttpStatus.partialContent : HttpStatus.ok;
    response.headers.contentType = _contentType;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.contentLength = contentLength;
    if (isPartial) {
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$totalSize',
      );
    }
  }

  static Future<void> _sendEmpty(HttpResponse response, int statusCode) async {
    response.statusCode = statusCode;
    response.headers.contentLength = 0;
    await response.close();
  }

  static ContentType _parseContentType(String mimeType) {
    final trimmed = mimeType.trim();
    if (trimmed.isEmpty) {
      return ContentType.binary;
    }
    try {
      return ContentType.parse(trimmed);
    } on FormatException {
      return ContentType.binary;
    }
  }

  static _ParsedRange _parseRangeHeader(String? rawHeader, int totalSize) {
    if (rawHeader == null) {
      return const _FullRange();
    }
    final trimmed = rawHeader.trim();
    if (trimmed.isEmpty || trimmed.contains(',')) {
      return const _FullRange();
    }
    if (!trimmed.toLowerCase().startsWith('bytes=')) {
      return const _FullRange();
    }

    final match = EncryptedVideoProxyServer._rangePattern.firstMatch(trimmed);
    if (match == null) {
      return const _UnsatisfiableRange();
    }

    final startStr = match.group(1)!;
    final endStr = match.group(2)!;
    if (startStr.isEmpty && endStr.isEmpty) {
      return const _UnsatisfiableRange();
    }
    if (totalSize == 0) {
      return const _UnsatisfiableRange();
    }

    if (startStr.isEmpty) {
      final suffixLength = int.tryParse(endStr);
      if (suffixLength == null || suffixLength <= 0) {
        return const _UnsatisfiableRange();
      }
      final start = suffixLength >= totalSize ? 0 : totalSize - suffixLength;
      return _PartialRange(start, totalSize - 1);
    }

    final start = int.tryParse(startStr);
    if (start == null || start < 0 || start >= totalSize) {
      return const _UnsatisfiableRange();
    }

    if (endStr.isEmpty) {
      return _PartialRange(start, totalSize - 1);
    }

    final rawEnd = int.tryParse(endStr);
    if (rawEnd == null || rawEnd < start) {
      return const _UnsatisfiableRange();
    }
    final end = rawEnd >= totalSize ? totalSize - 1 : rawEnd;
    return _PartialRange(start, end);
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }
}
