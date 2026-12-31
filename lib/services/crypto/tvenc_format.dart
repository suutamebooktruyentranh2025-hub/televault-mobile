import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Reads up to [count] bytes at an absolute offset.
typedef VideoRead = Future<Uint8List> Function(int offset, int count);

/// Thrown when a file does not conform to the `TVENC1` binary structure.
class TvencFormatException implements Exception {
  const TvencFormatException(this.message);

  final String message;

  @override
  String toString() => 'TvencFormatException: $message';
}

/// Thrown when `TVENC1` AEAD authentication or truncation checks fail.
class TvencAuthenticationException implements Exception {
  const TvencAuthenticationException([
    this.message = 'TVENC1 authentication failed',
  ]);

  final String message;

  @override
  String toString() => 'TvencAuthenticationException: $message';
}

/// Decrypted metadata stored in the authenticated `TVENC1` metadata block.
class TvencEmbeddedMeta {
  const TvencEmbeddedMeta({
    required this.originalName,
    required this.mimeType,
  });

  final String originalName;
  final String mimeType;
}

/// Parsed `TVENC1` fixed header (64 bytes) plus `metaCipherLen` (4 bytes).
class TvencHeader {
  const TvencHeader({
    required this.originChatId,
    required this.originalPlaintextSize,
    required this.chunkPlaintextSize,
    required this.fileSalt,
    required this.baseNonce,
    required this.keyVerificationTag,
    required this.metaCipherLen,
  });

  final int originChatId;
  final int originalPlaintextSize;
  final int chunkPlaintextSize;
  final Uint8List fileSalt;
  final Uint8List baseNonce;
  final Uint8List keyVerificationTag;
  final int metaCipherLen;

  int get dataStartOffset =>
      TvencCipher._headerWithMetaLenSize +
      metaCipherLen +
      TvencCipher._gcmTagLength;

  int get totalChunks => originalPlaintextSize == 0
      ? 0
      : ((originalPlaintextSize - 1) ~/ chunkPlaintextSize) + 1;
}

/// Shared HKDF-SHA256 derivation for `TVENC1` file key and verification tag.
Future<({Uint8List aesKeyBytes, Uint8List verificationTag})>
deriveTvencFileKey(
  Uint8List masterSecret,
  Uint8List fileSalt,
) async {
  if (masterSecret.length != TvencCipher._keyLength) {
    throw ArgumentError.value(
      masterSecret.length,
      'masterSecret.length',
      'Expected ${TvencCipher._keyLength} bytes',
    );
  }
  if (fileSalt.length != TvencCipher._saltLength) {
    throw ArgumentError.value(
      fileSalt.length,
      'fileSalt.length',
      'Expected ${TvencCipher._saltLength} bytes',
    );
  }

  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 64);
  final okm = await hkdf.deriveKey(
    secretKey: SecretKey(masterSecret),
    nonce: fileSalt,
    info: TvencCipher._fileKeyInfoBytes,
  );
  final bytes = await okm.extractBytes();
  try {
    final aesKeyBytes = Uint8List.fromList(bytes.sublist(0, 32));
    final verificationTag = Uint8List.fromList(bytes.sublist(32, 40));
    return (aesKeyBytes: aesKeyBytes, verificationTag: verificationTag);
  } finally {
    if (bytes is Uint8List) {
      bytes.fillRange(0, bytes.length, 0);
    }
  }
}

/// Streaming chunked AES-256-GCM codec implementing the `TVENC1` binary format.
class TvencCipher {
  TvencCipher._();

  static const int defaultChunkSize = 4 * 1024 * 1024;
  static const int maxMetaCipherLen = 65536;

  static const List<int> _magicBytes = <int>[
    0x54, // T
    0x56, // V
    0x45, // E
    0x4E, // N
    0x43, // C
    0x31, // 1
  ];
  static const int _formatVersion = 0x01;
  static const int _flagHasMetadata = 0x01;
  static const int _headerSize = 64;
  static const int _headerWithMetaLenSize = 68;
  static const int _keyLength = 32;
  static const int _saltLength = 16;
  static const int _nonceLength = 12;
  static const int _tagHintLength = 8;
  static const int _gcmTagLength = 16;
  // Two's complement bit pattern for uint64 0xFFFFFFFFFFFFFFFF.
  static const int _metadataNonceCounter = -1;
  static final List<int> _fileKeyInfoBytes = utf8.encode('TVENC1-FILE-KEY');

  static final AesGcm _aesGcm = AesGcm.with256bits();

  /// Derives a 12-byte GCM nonce by XORing bytes `4..11` with `uint64LE(counter)`.
  static Uint8List deriveNonce(Uint8List baseNonce, int counter) {
    if (baseNonce.length != _nonceLength) {
      throw ArgumentError.value(
        baseNonce.length,
        'baseNonce.length',
        'Expected $_nonceLength bytes',
      );
    }
    final out = Uint8List.fromList(baseNonce);
    final counterBytes = Uint8List(8);
    ByteData.sublistView(counterBytes).setUint64(0, counter, Endian.little);
    for (var i = 0; i < 8; i++) {
      out[4 + i] ^= counterBytes[i];
    }
    return out;
  }

  /// Reads and validates the 64-byte `TVENC1` header plus 4-byte `metaCipherLen`.
  static Future<TvencHeader> readHeader(RandomAccessFile raf) async {
    return readHeaderFrom(_fileReader(raf));
  }

  static VideoRead _fileReader(RandomAccessFile raf) => (offset, count) async {
    await raf.setPosition(offset);
    return _readExact(raf, count);
  };

  static Future<TvencHeader> readHeaderFrom(VideoRead read) async {
    final raw = await read(0, _headerWithMetaLenSize);
    if (raw.length < _headerWithMetaLenSize) {
      throw const TvencFormatException('Truncated TVENC1 header');
    }

    for (var i = 0; i < _magicBytes.length; i++) {
      if (raw[i] != _magicBytes[i]) {
        throw const TvencFormatException('Invalid TVENC1 magic bytes');
      }
    }

    final version = raw[6];
    if (version != _formatVersion) {
      throw TvencFormatException('Unsupported TVENC1 version: $version');
    }

    final flags = raw[7];
    if ((flags & _flagHasMetadata) == 0) {
      throw const TvencFormatException(
        'Missing required TVENC1 metadata block flag',
      );
    }

    final bd = ByteData.sublistView(raw);
    final originChatId = bd.getInt64(8, Endian.little);
    final originalPlaintextSize = bd.getUint64(16, Endian.little);
    if (originalPlaintextSize < 0) {
      throw const TvencFormatException('Invalid TVENC1 original plaintext size');
    }

    final chunkPlaintextSize = bd.getUint32(24, Endian.little);
    if (chunkPlaintextSize <= 0) {
      throw const TvencFormatException('Invalid TVENC1 chunk plaintext size');
    }

    final fileSalt = Uint8List.fromList(raw.sublist(28, 44));
    final baseNonce = Uint8List.fromList(raw.sublist(44, 56));
    final keyVerificationTag = Uint8List.fromList(raw.sublist(56, 64));

    final metaCipherLen = bd.getUint32(64, Endian.little);
    if (metaCipherLen == 0 || metaCipherLen > maxMetaCipherLen) {
      throw TvencFormatException(
        'Invalid TVENC1 metadata length: $metaCipherLen',
      );
    }

    return TvencHeader(
      originChatId: originChatId,
      originalPlaintextSize: originalPlaintextSize,
      chunkPlaintextSize: chunkPlaintextSize,
      fileSalt: fileSalt,
      baseNonce: baseNonce,
      keyVerificationTag: keyVerificationTag,
      metaCipherLen: metaCipherLen,
    );
  }

  /// Authenticates header bytes `0..67` and decrypts the metadata JSON block.
  static Future<TvencEmbeddedMeta> decryptMetadata(
    RandomAccessFile raf,
    TvencHeader header,
    Uint8List fileAesKey,
  ) async {
    return decryptMetadataFrom(_fileReader(raf), header, fileAesKey);
  }

  static Future<TvencEmbeddedMeta> decryptMetadataFrom(
    VideoRead read, TvencHeader header, Uint8List fileAesKey,
  ) async {
    _validateAesKey(fileAesKey);
    if (header.metaCipherLen == 0 || header.metaCipherLen > maxMetaCipherLen) {
      throw TvencFormatException(
        'Invalid TVENC1 metadata length: ${header.metaCipherLen}',
      );
    }

    // Read header AAD directly from the source so any mutation to bytes 0..67 fails GCM.
    final aad = await read(0, _headerWithMetaLenSize);
    if (aad.length < _headerWithMetaLenSize) {
      throw const TvencFormatException('Truncated TVENC1 header');
    }

    final cipherAndTagLen = header.metaCipherLen + _gcmTagLength;
    final rawMeta = await read(_headerWithMetaLenSize, cipherAndTagLen);
    if (rawMeta.length < cipherAndTagLen) {
      throw const TvencAuthenticationException(
        'Truncated TVENC1 metadata block',
      );
    }

    final secretBox = SecretBox(
      Uint8List.sublistView(rawMeta, 0, header.metaCipherLen),
      nonce: deriveNonce(header.baseNonce, _metadataNonceCounter),
      mac: Mac(
        Uint8List.sublistView(rawMeta, header.metaCipherLen, cipherAndTagLen),
      ),
    );

    final List<int> plainBytes;
    try {
      plainBytes = await _aesGcm.decrypt(
        secretBox,
        secretKey: SecretKey(fileAesKey),
        aad: aad,
      );
    } on SecretBoxAuthenticationError {
      throw const TvencAuthenticationException(
        'TVENC1 header/metadata authentication failed',
      );
    }

    try {
      final decoded = jsonDecode(utf8.decode(plainBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const TvencFormatException('TVENC1 metadata must be a JSON object');
      }
      final name = decoded['name'];
      final mime = decoded['mime'];
      if (name is! String || mime is! String) {
        throw const TvencFormatException(
          'TVENC1 metadata must contain string "name" and "mime" fields',
        );
      }
      return TvencEmbeddedMeta(originalName: name, mimeType: mime);
    } on FormatException catch (e) {
      throw TvencFormatException('Invalid TVENC1 metadata JSON: ${e.message}');
    }
  }

  /// Encrypts [source] into a self-describing `TVENC1` file at [dest].
  static Future<void> encryptFile({
    required File source,
    required File dest,
    required int originChatId,
    required Uint8List masterSecret,
    required TvencEmbeddedMeta meta,
    int chunkPlaintextSize = defaultChunkSize,
    void Function(int bytesProcessed, int totalBytes)? onProgress,
  }) async {
    if (chunkPlaintextSize <= 0 || chunkPlaintextSize > 0xFFFFFFFF) {
      throw ArgumentError.value(
        chunkPlaintextSize,
        'chunkPlaintextSize',
        'Must be between 1 and 0xFFFFFFFF',
      );
    }

    final metaPlainBytes = utf8.encode(
      jsonEncode(<String, String>{
        'name': meta.originalName,
        'mime': meta.mimeType,
      }),
    );
    if (metaPlainBytes.length > maxMetaCipherLen) {
      throw TvencFormatException(
        'TVENC1 metadata exceeds $maxMetaCipherLen bytes',
      );
    }

    final totalBytes = await source.length();
    final fileSalt = _randomBytes(_saltLength);
    final baseNonce = _randomBytes(_nonceLength);
    final derived = await deriveTvencFileKey(masterSecret, fileSalt);
    final fileSecretKey = SecretKey(derived.aesKeyBytes);

    RandomAccessFile? srcRaf;
    RandomAccessFile? dstRaf;
    var succeeded = false;
    try {
      final headerBytes = _encodeHeaderWithMetaLen(
        originChatId: originChatId,
        originalPlaintextSize: totalBytes,
        chunkPlaintextSize: chunkPlaintextSize,
        fileSalt: fileSalt,
        baseNonce: baseNonce,
        keyVerificationTag: derived.verificationTag,
        metaCipherLen: metaPlainBytes.length,
      );

      final metaBox = await _aesGcm.encrypt(
        metaPlainBytes,
        secretKey: fileSecretKey,
        nonce: deriveNonce(baseNonce, _metadataNonceCounter),
        aad: headerBytes,
      );

      if (!dest.parent.existsSync()) {
        await dest.parent.create(recursive: true);
      }
      srcRaf = await source.open(mode: FileMode.read);
      dstRaf = await dest.open(mode: FileMode.write);

      await dstRaf.writeFrom(headerBytes);
      await dstRaf.writeFrom(metaBox.cipherText);
      await dstRaf.writeFrom(metaBox.mac.bytes);

      var bytesProcessed = 0;
      var chunkIndex = 0;
      while (bytesProcessed < totalBytes) {
        final remaining = totalBytes - bytesProcessed;
        final toRead =
            remaining < chunkPlaintextSize ? remaining : chunkPlaintextSize;
        final plainChunk = await _readExact(srcRaf, toRead);
        if (plainChunk.isEmpty) {
          throw const TvencFormatException(
            'Source file shrank during TVENC1 encryption',
          );
        }
        final isFinal = (bytesProcessed + plainChunk.length) == totalBytes;
        final chunkBox = await _aesGcm.encrypt(
          plainChunk,
          secretKey: fileSecretKey,
          nonce: deriveNonce(baseNonce, chunkIndex),
          aad: _buildChunkAad(chunkIndex, isFinal),
        );
        await dstRaf.writeFrom(chunkBox.cipherText);
        await dstRaf.writeFrom(chunkBox.mac.bytes);

        bytesProcessed += plainChunk.length;
        chunkIndex++;
        onProgress?.call(bytesProcessed, totalBytes);
      }

      if (totalBytes == 0) {
        onProgress?.call(0, 0);
      }

      await dstRaf.flush();
      succeeded = true;
    } finally {
      derived.aesKeyBytes.fillRange(0, derived.aesKeyBytes.length, 0);
      await srcRaf?.close();
      await dstRaf?.close();
      if (!succeeded && dest.existsSync()) {
        try {
          await dest.delete();
        } catch (_) {}
      }
    }
  }

  /// Reads, authenticates, and decrypts a single chunk by index.
  static Future<Uint8List> decryptChunk(
    RandomAccessFile raf,
    TvencHeader header,
    Uint8List fileAesKey,
    int chunkIndex,
  ) async {
    return decryptChunkFrom(_fileReader(raf), await raf.length(), header, fileAesKey, chunkIndex);
  }

  static Future<Uint8List> decryptChunkFrom(
    VideoRead read, int fileLength, TvencHeader header, Uint8List fileAesKey, int chunkIndex,
  ) async {
    _validateAesKey(fileAesKey);
    final totalChunks = header.totalChunks;
    if (header.originalPlaintextSize == 0 || totalChunks == 0) {
      throw RangeError('No chunks available');
    }
    if (chunkIndex < 0 || chunkIndex >= totalChunks) {
      throw RangeError.range(
        chunkIndex,
        0,
        totalChunks - 1,
        'chunkIndex',
      );
    }

    final isFinal = chunkIndex == totalChunks - 1;
    final expectedPlainLen = isFinal
        ? header.originalPlaintextSize - chunkIndex * header.chunkPlaintextSize
        : header.chunkPlaintextSize;
    final physicalOffset = header.dataStartOffset +
        chunkIndex * (header.chunkPlaintextSize + _gcmTagLength);
    final cipherAndTagLen = expectedPlainLen + _gcmTagLength;

    if (physicalOffset < 0 ||
        cipherAndTagLen < 0 ||
        physicalOffset > fileLength - cipherAndTagLen) {
      throw TvencAuthenticationException(
        'Truncated TVENC1 chunk $chunkIndex',
      );
    }

    final raw = await read(physicalOffset, cipherAndTagLen);
    if (raw.length < cipherAndTagLen) {
      throw TvencAuthenticationException(
        'Truncated TVENC1 chunk $chunkIndex',
      );
    }

    final secretBox = SecretBox(
      Uint8List.sublistView(raw, 0, expectedPlainLen),
      nonce: deriveNonce(header.baseNonce, chunkIndex),
      mac: Mac(Uint8List.sublistView(raw, expectedPlainLen, cipherAndTagLen)),
    );

    try {
      final plain = await _aesGcm.decrypt(
        secretBox,
        secretKey: SecretKey(fileAesKey),
        aad: _buildChunkAad(chunkIndex, isFinal),
      );
      // Always copy into a fresh mutable Uint8List: platform crypto backends
      // (e.g. cryptography_flutter on Android) can return an unmodifiable view
      // that passes `is Uint8List` and throws on `fillRange`.
      return Uint8List.fromList(plain);
    } on SecretBoxAuthenticationError {
      throw TvencAuthenticationException(
        'TVENC1 chunk $chunkIndex authentication failed',
      );
    }
  }

  /// Authenticates and streams the decrypted plaintext of [encryptedSource] to [plainDest].
  static Future<void> decryptToFile({
    required File encryptedSource,
    required File plainDest,
    required Uint8List fileAesKey,
    void Function(int bytesWritten, int totalBytes)? onProgress,
  }) async {
    _validateAesKey(fileAesKey);

    final srcRaf = await encryptedSource.open(mode: FileMode.read);
    RandomAccessFile? dstRaf;
    var wroteDest = false;
    var succeeded = false;
    try {
      final header = await readHeader(srcRaf);
      await decryptMetadata(srcRaf, header, fileAesKey);

      final expectedEncryptedLength = header.dataStartOffset +
          header.originalPlaintextSize +
          header.totalChunks * _gcmTagLength;
      final actualEncryptedLength = await srcRaf.length();
      if (actualEncryptedLength != expectedEncryptedLength) {
        throw const TvencAuthenticationException(
          'TVENC1 file length does not match header',
        );
      }

      if (!plainDest.parent.existsSync()) {
        await plainDest.parent.create(recursive: true);
      }
      dstRaf = await plainDest.open(mode: FileMode.write);
      wroteDest = true;

      var bytesWritten = 0;
      for (var i = 0; i < header.totalChunks; i++) {
        final chunk = await decryptChunk(srcRaf, header, fileAesKey, i);
        await dstRaf.writeFrom(chunk);
        bytesWritten += chunk.length;
        onProgress?.call(bytesWritten, header.originalPlaintextSize);
      }

      if (header.originalPlaintextSize == 0) {
        onProgress?.call(0, 0);
      }

      await dstRaf.flush();
      succeeded = true;
    } finally {
      await srcRaf.close();
      await dstRaf?.close();
      if (wroteDest && !succeeded && plainDest.existsSync()) {
        try {
          await plainDest.delete();
        } catch (_) {}
      }
    }
  }

  static void _validateAesKey(Uint8List fileAesKey) {
    if (fileAesKey.length != _keyLength) {
      throw ArgumentError.value(
        fileAesKey.length,
        'fileAesKey.length',
        'Expected $_keyLength bytes',
      );
    }
  }

  static Uint8List _encodeHeaderWithMetaLen({
    required int originChatId,
    required int originalPlaintextSize,
    required int chunkPlaintextSize,
    required Uint8List fileSalt,
    required Uint8List baseNonce,
    required Uint8List keyVerificationTag,
    required int metaCipherLen,
  }) {
    final header = Uint8List(_headerWithMetaLenSize);
    header.setRange(0, _magicBytes.length, _magicBytes);
    header[6] = _formatVersion;
    header[7] = _flagHasMetadata;

    final bd = ByteData.sublistView(header);
    bd.setInt64(8, originChatId, Endian.little);
    bd.setUint64(16, originalPlaintextSize, Endian.little);
    bd.setUint32(24, chunkPlaintextSize, Endian.little);

    header.setRange(28, 44, fileSalt);
    header.setRange(44, 56, baseNonce);
    header.setRange(56, _headerSize, keyVerificationTag.sublist(0, _tagHintLength));
    bd.setUint32(64, metaCipherLen, Endian.little);
    return header;
  }

  static Uint8List _buildChunkAad(int chunkIndex, bool isFinal) {
    final aad = Uint8List(9);
    ByteData.sublistView(aad).setUint64(0, chunkIndex, Endian.little);
    aad[8] = isFinal ? 1 : 0;
    return aad;
  }

  static Future<Uint8List> _readExact(RandomAccessFile raf, int length) async {
    final buffer = Uint8List(length);
    var offset = 0;
    while (offset < length) {
      final read = await raf.readInto(buffer, offset, length);
      if (read == 0) {
        return Uint8List.sublistView(buffer, 0, offset);
      }
      offset += read;
    }
    return buffer;
  }

  static Uint8List _randomBytes(int length) {
    final rng = Random.secure();
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = rng.nextInt(256);
    }
    return out;
  }
}
