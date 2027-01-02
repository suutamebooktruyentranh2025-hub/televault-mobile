import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/models/offline_file_record.dart';
import 'package:televault/models/vault_entry.dart';
import 'helpers/scripted_td.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/encrypted_video_proxy_server.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';
import 'package:televault/services/offline_thumbnail_service.dart';
import 'package:televault/utils/file_viewer_kind.dart';

// Android's SecretKeySpec rejects empty HMAC keys. The default test backend
// accepts them, masking failures in HKDF before frame extraction starts.
class _AndroidCryptography extends DartCryptography {
  @override
  Hmac hmac(HashAlgorithm hashAlgorithm) => _AndroidHmac(hashAlgorithm);
}

class _AndroidHmac extends DartHmac {
  const _AndroidHmac(super.hashAlgorithm);

  @override
  Future<Mac> calculateMac(
    List<int> bytes, {
    required SecretKey secretKey,
    List<int> nonce = const [],
    List<int> aad = const [],
  }) async {
    if ((await secretKey.extractBytes()).isEmpty) {
      throw PlatformException(code: 'error', message: 'Empty key');
    }
    return super.calculateMac(
      bytes,
      secretKey: secretKey,
      nonce: nonce,
      aad: aad,
    );
  }
}

// Minimal valid 1x1 PNG bytes for Image.memory / cache assertions.
final Uint8List _kSamplePng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, // IDAT
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, // IEND
  0x42, 0x60, 0x82,
]);

// A decodable 1x1 grayscale JPEG.
final _kSampleJpeg = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRof'
  'Hh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAAB'
  'AAAAAAAAAAAAAAAAAAAAB//EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8Af3//2Q==',
);

void main() {
  late Directory tempDir;
  late Directory thumbDir;
  late AppSecureStorage storage;
  late TvencKeyService keyService;

  const int chatId = -100555666;
  const String passphrase = 'thumb-secret-passphrase';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('offline_thumb_test_');
    thumbDir = Directory(p.join(tempDir.path, 'thumbs'));
    storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
      useFileStore: true,
    );
    keyService = TvencKeyService(
      storage: storage,
      accountKeyScope: 'thumb_test',
      pbkdf2Iterations: 2000,
      defaultPolicy: TvencAutoLockPolicy.after5Min,
    );
  });

  tearDown(() async {
    keyService.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<OfflineFileRecord> createEncryptedVideoRecord(int messageId) async {
    final src = File(p.join(tempDir.path, 'src_$messageId.mp4'));
    final dst = File(p.join(tempDir.path, 'enc_$messageId.mp4.tvenc'));
    await src.writeAsBytes(Uint8List.fromList(List<int>.generate(256, (i) => i)));
    final master = await keyService.deriveMasterSecret(
      passphrase,
      originChatId: chatId,
    );
    await TvencCipher.encryptFile(
      source: src,
      dest: dst,
      originChatId: chatId,
      masterSecret: master,
      meta: const TvencEmbeddedMeta(
        originalName: 'secret.mp4',
        mimeType: 'video/mp4',
      ),
      chunkPlaintextSize: 1024,
    );
    return OfflineFileRecord(
      chatId: chatId,
      messageId: messageId,
      vaultTitle: 'My Vault',
      vaultPath: '/Videos/secret.mp4.tvenc',
      displayName: 'secret.mp4',
      offlinePath: dst.path,
      size: await dst.length(),
      sha256: 'abc',
      kind: ViewerKind.video,
      isEncrypted: true,
      downloadedAt: DateTime.utc(2026, 12, 29),
    );
  }

  test(
    'remote plain video prefers Telegram thumbnail and reuses disk cache',
    () async {
      final td = ScriptedTd();
      final thumb = await File(
        '${tempDir.path}/remote.jpg',
      ).writeAsBytes(_kSampleJpeg);
      td.responses['getMessage'] = [
        {
          'content': {
            '@type': 'messageDocument',
            'document': {
              'document': {'id': 10},
              'thumbnail': {
                'file': {'id': 99},
              },
            },
          },
        },
      ];
      td.responses['downloadFile'] = [
        {
          'local': {'is_downloading_completed': true, 'path': thumb.path},
        },
      ];
      final entry = VaultEntry(
        messageId: 10,
        path: '/movie.mp4',
        size: 1000000,
        sha256: '',
        mtime: DateTime.utc(2026),
      );
      var captures = 0;
      for (var i = 0; i < 2; i++) {
        final service = OfflineThumbnailService(
          thumbRootDir: thumbDir.path,
          keyService: keyService,
          td: td,
          frameCapturer: (_) async {
            captures++;
            return null;
          },
        );
        expect(
          await service.requestVaultThumbnail(chatId, entry),
          _kSampleJpeg,
        );
        service.dispose();
      }
      expect(captures, 0);
      expect(
        td.sent.where((m) => m['@type'] == 'downloadFile').single['file_id'],
        99,
      );
      expect(td.sent.where((m) => m['@type'] == 'getMessage'), hasLength(1));
    },
  );

  test(
    'legacy plain video uses a loopback range instead of a full download',
    () async {
      final td = ScriptedTd();
      final file = await File(
        '${tempDir.path}/legacy.mp4',
      ).writeAsBytes([1, 2, 3, 4]);
      td.onSend = (r) async => switch (r['@type']) {
        'getMessage' => {
          'content': {
            '@type': 'messageDocument',
            'document': {
              'document': {'id': 10},
            },
          },
        },
        'getFile' => {
          'size': 4,
          'local': {'path': file.path, 'is_downloading_completed': true},
        },
        _ => {},
      };
      final entry = VaultEntry(
        messageId: 10,
        path: '/old.mp4',
        size: 4,
        sha256: '',
        mtime: DateTime.utc(2026),
      );
      final service = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        td: td,
        frameCapturer: (url) async {
          final client = HttpClient();
          try {
            final req = await client.getUrl(Uri.parse(url));
            req.headers.set('Range', 'bytes=1-2');
            final res = await req.close();
            expect(await res.expand((e) => e).toList(), [2, 3]);
            return _kSampleJpeg;
          } finally {
            client.close(force: true);
          }
        },
      );
      addTearDown(service.dispose);
      expect(await service.requestVaultThumbnail(chatId, entry), _kSampleJpeg);
      expect(td.sent.where((m) => m['@type'] == 'downloadFile'), isEmpty);
    },
  );

  test(
    'remote TVENC ignores Telegram image and rejects a frame arriving after lock',
    () async {
      final record = await createEncryptedVideoRecord(91);
      final entry = VaultEntry(
        messageId: 91,
        path: record.vaultPath,
        size: record.size,
        sha256: '',
        mtime: DateTime.utc(2026),
      );
      final td = ScriptedTd();
      td.onSend = (r) async => switch (r['@type']) {
        'getMessage' => {
          'content': {
            '@type': 'messageDocument',
            'document': {
              'document': {'id': 11},
              'thumbnail': {
                'file': {'id': 99},
              },
            },
          },
        },
        'getFile' => {
          'size': record.size,
          'local': {
            'path': record.offlinePath,
            'is_downloading_completed': true,
          },
        },
        _ => {},
      };
      final started = Completer<void>();
      final frame = Completer<Uint8List>();
      final service = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        td: td,
        frameCapturer: (_) async {
          if (!started.isCompleted) started.complete();
          return frame.future;
        },
      );
      addTearDown(service.dispose);
      expect(await service.requestVaultThumbnail(chatId, entry), isNull);
      expect(td.sent, isEmpty);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      await Future<void>.delayed(Duration.zero);
      final pending = service.requestVaultThumbnail(chatId, entry);
      await started.future.timeout(const Duration(seconds: 3));
      await keyService.lockDevice();
      frame.complete(_kSampleJpeg);
      expect(await pending, isNull);
      expect(service.getCachedBytes(record, isVaultUnlocked: true), isNull);
      expect(td.sent.where((m) => m['file_id'] == 99), isEmpty);
      expect(File('${thumbDir.path}/${chatId}_91.jpg').existsSync(), isFalse);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      await Future<void>.delayed(Duration.zero);
      expect(await service.requestVaultThumbnail(chatId, entry), _kSampleJpeg);
      expect(
        File('${thumbDir.path}/${chatId}_91.tvthumb').existsSync(),
        isTrue,
      );
      await keyService.lockDevice();
      expect(service.getCachedBytes(record, isVaultUnlocked: true), isNull);
    },
  );

  test('list to grid handoff keeps the queued thumbnail alive', () async {
    final local = await File('${tempDir.path}/movie.mp4').writeAsBytes([1]);
    final entry = VaultEntry(
      messageId: 92,
      path: '/movie.mp4',
      size: 1,
      sha256: '',
      localPath: local.path,
      mtime: DateTime.utc(2026),
    );
    var calls = 0;
    final service = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
      frameCapturer: (_) async {
        calls++;
        return _kSampleJpeg;
      },
    );
    addTearDown(service.dispose);
    var list = true;
    final first = service.requestVaultThumbnail(
      chatId,
      entry,
      visible: () => list,
    );
    final second = service.requestVaultThumbnail(
      chatId,
      entry,
      visible: () => true,
    );
    list = false;
    await first;
    expect(await second, _kSampleJpeg);
    expect(calls, 1);
  });

  test(
    'locking shuts down the local encrypted thumbnail proxy before capture finishes',
    () async {
      final record = await createEncryptedVideoRecord(93);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      final url = Completer<Uri>();
      final release = Completer<Uint8List>();
      final service = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        frameCapturer: (uri) async {
          url.complete(Uri.parse(uri));
          return release.future;
        },
      );
      addTearDown(service.dispose);
      final pending = service.requestThumbnail(record);
      final uri = await url.future.timeout(const Duration(seconds: 3));
      await keyService.lockDevice();
      final client = HttpClient();
      var readable = false;
      try {
        final response = await (await client.getUrl(uri)).close();
        readable = response.statusCode == 200;
        await response.drain<void>();
      } on IOException {
        // Closed port or socket.
      } finally {
        client.close(force: true);
        release.complete(_kSampleJpeg);
      }
      expect(await pending, isNull);
      expect(readable, isFalse);
    },
  );

  test('a scrolled away cell stops before extracting a remote frame', () async {
    var visible = true;
    var calls = 0;
    final td = ScriptedTd()
      ..onSend = (request) async {
        visible = false;
        return {
          'content': {
            '@type': 'messageDocument',
            'document': {
              'document': {'id': 10},
            },
          },
        };
      };
    final service = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
      td: td,
      frameCapturer: (_) async {
        calls++;
        return _kSampleJpeg;
      },
    );
    addTearDown(service.dispose);
    final entry = VaultEntry(
      messageId: 94,
      path: '/old.mp4',
      size: 4,
      sha256: '',
      mtime: DateTime.utc(2026),
    );
    final result = await service.requestVaultThumbnail(
      chatId,
      entry,
      visible: () => visible,
    );
    expect(calls, 0);
    expect(result, isNull);
  });

  test('manual lock prevents remembered keys reloading during storage cleanup', () async {
    final started = Completer<void>();
    final resume = Completer<void>();
    var delayNext = false;
    final keys = TvencKeyService(
      storage: AppSecureStorage(supportDirectory: () async {
        if (delayNext) {
          delayNext = false;
          started.complete();
          await resume.future;
        }
        return tempDir;
      }),
      accountKeyScope: 'delayed-lock',
      defaultPolicy: TvencAutoLockPolicy.never,
      pbkdf2Iterations: 2000,
    );
    addTearDown(keys.dispose);
    final record = await createEncryptedVideoRecord(90);
    final thumbs = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keys,
      frameCapturer: (_) async => _kSampleJpeg,
    );
    addTearDown(thumbs.dispose);
    await keys.savePassphrase(passphrase, primaryChatId: chatId);
    expect(await thumbs.requestThumbnail(record), isNotNull);
    final file = await File(record.offlinePath).open();
    final TvencHeader header;
    try {
      header = await TvencCipher.readHeader(file);
    } finally {
      await file.close();
    }
    delayNext = true;
    final locking = keys.lockDevice();
    await started.future;
    try {
      expect(await keys.tryResolveFileKeyForHeader(header) != null, isFalse);
      expect(await keys.tryResolveMasterSecretForChat(chatId) != null, isFalse);
      expect(await keys.isUnlocked(), isFalse);
      expect(thumbs.isVaultUnlocked, isFalse);
      expect(thumbs.getCachedBytes(record, isVaultUnlocked: true), isNull);
    } finally {
      resume.complete();
      await locking;
    }
    expect(await keys.isUnlocked(), isFalse);
    expect(await thumbs.requestThumbnail(record), isNull);
    await keys.savePassphrase(passphrase, primaryChatId: chatId);
    expect(await keys.isUnlocked(), isTrue);
  });

  test(
    'encrypted video thumbnail requires unlock, writes encrypted .tvthumb (no raw JPEG), wipes RAM on lock, and re-decrypts without recapturing',
    () async {
      final record = await createEncryptedVideoRecord(10);
      var captureCount = 0;
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        frameCapturer: (uri) async {
          captureCount++;
          expect(uri, startsWith('http://127.0.0.1:'));
          return _kSampleJpeg;
        },
      );
      addTearDown(svc.dispose);

      // While locked: must NOT capture or return bytes.
      expect(await svc.requestThumbnail(record), isNull);
      expect(captureCount, 0);
      expect(svc.getCachedBytes(record, isVaultUnlocked: false), isNull);

      // Unlock session.
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      final first = await svc.requestThumbnail(record);
      expect(first, equals(_kSampleJpeg));
      expect(captureCount, 1);

      // Verify disk file is encrypted (.tvthumb) with no raw JPEG header.
      final tvthumbFile = File(p.join(thumbDir.path, '${chatId}_10.tvthumb'));
      expect(tvthumbFile.existsSync(), isTrue);
      final rawDisk = await tvthumbFile.readAsBytes();
      expect(rawDisk.sublist(0, 2), isNot(equals([0xFF, 0xD8])));
      expect(File(p.join(thumbDir.path, '${chatId}_10.jpg')).existsSync(), isFalse);

      // Lock session -> RAM cache immediately cleared & hidden.
      keyService.lockSession();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(svc.isVaultUnlocked, isFalse);
      expect(svc.getCachedBytes(record, isVaultUnlocked: false), isNull);
      expect(svc.getCachedBytes(record, isVaultUnlocked: true), isNull);

      // Re-unlock -> decrypts from .tvthumb WITHOUT calling frameCapturer again!
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      final second = await svc.requestThumbnail(record);
      expect(second, equals(_kSampleJpeg));
      expect(captureCount, 1);
    },
  );

  test(
    'Android can generate an encrypted thumbnail after password unlock',
    () async {
      final record = await createEncryptedVideoRecord(11);
      final raf = await File(record.offlinePath).open();
      final header = await TvencCipher.readHeader(raf).whenComplete(raf.close);
      final original = Cryptography.instance;
      addTearDown(() => Cryptography.instance = original);
      Cryptography.instance = _AndroidCryptography();
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        frameCapturer: (_) async => _kSampleJpeg,
      );
      addTearDown(svc.dispose);
      await keyService.unlockHeaderWithPassphrase(
        header,
        passphrase,
        rememberInKeychain: true,
      );

      expect(await svc.requestThumbnail(record), equals(_kSampleJpeg));
      expect(
        File(p.join(thumbDir.path, '${chatId}_11.tvthumb')).existsSync(),
        isTrue,
      );
    },
  );

  test('plain video caches .jpg and cbz caches page 0', () async {
    final plainVideo = File(p.join(tempDir.path, 'plain.mp4'));
    await plainVideo.writeAsBytes([1, 2, 3, 4]);
    final videoRec = OfflineFileRecord(
      chatId: chatId,
      messageId: 20,
      vaultTitle: 'My Vault',
      vaultPath: '/Videos/plain.mp4',
      displayName: 'plain.mp4',
      offlinePath: plainVideo.path,
      size: 4,
      sha256: 'v',
      kind: ViewerKind.video,
      isEncrypted: false,
      downloadedAt: DateTime.utc(2026, 12, 29),
    );

    final archive = Archive()
      ..addFile(ArchiveFile('01.png', _kSamplePng.length, _kSamplePng));
    final cbzFile = File(p.join(tempDir.path, 'comic.cbz'));
    await cbzFile.writeAsBytes(ZipEncoder().encode(archive));
    final cbzRec = OfflineFileRecord(
      chatId: chatId,
      messageId: 21,
      vaultTitle: 'My Vault',
      vaultPath: '/Comics/comic.cbz',
      displayName: 'comic.cbz',
      offlinePath: cbzFile.path,
      size: await cbzFile.length(),
      sha256: 'c',
      kind: ViewerKind.comic,
      isEncrypted: false,
      downloadedAt: DateTime.utc(2026, 12, 29),
    );

    var captureCount = 0;
    final svc = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
      frameCapturer: (uri) async {
        captureCount++;
        expect(uri, startsWith('file://'));
        return _kSampleJpeg;
      },
    );
    addTearDown(svc.dispose);

    expect(await svc.requestThumbnail(videoRec), equals(_kSampleJpeg));
    expect(captureCount, 1);
    expect(File(p.join(thumbDir.path, '${chatId}_20.jpg')).existsSync(), isTrue);

    expect(await svc.requestThumbnail(cbzRec), equals(_kSamplePng));
    expect(
      File(p.join(thumbDir.path, '${chatId}_21.cbz.thumb')).existsSync(),
      isTrue,
    );

    await svc.removeThumbnail(chatId, 20);
    expect(File(p.join(thumbDir.path, '${chatId}_20.jpg')).existsSync(), isFalse);
  });

  test(
    'replaying an encrypted video preserves the original thumbnail',
    () async {
      final record = await createEncryptedVideoRecord(32);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
      );
      addTearDown(svc.dispose);
      var captures = 0;
      Future<void> play() => svc.ensurePlaybackThumbnail(
        chatId: chatId,
        messageId: 32,
        offlinePath: record.offlinePath,
        isEncrypted: true,
        capture: () async {
          captures++;
          return _kSamplePng;
        },
      );
      await play();
      final cache = File(p.join(thumbDir.path, '${chatId}_32.tvthumb'));
      final original = await cache.readAsBytes();
      await play();
      keyService.lockSession();
      await play();
      expect(svc.getCachedBytes(record, isVaultUnlocked: true), isNull);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      await play();
      expect(captures, 1);
      expect(svc.getCachedBytes(record, isVaultUnlocked: true), _kSamplePng);
      expect(await cache.readAsBytes(), original);
      await svc.removeThumbnail(chatId, 32);
      await play();
      expect(captures, 2);

      keyService.lockSession();
      await play();
      await cache.writeAsBytes(List<int>.filled(64, 0));
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      await play();
      expect(captures, 3);
      expect(svc.getCachedBytes(record, isVaultUnlocked: true), _kSamplePng);
    },
  );

  Future<OfflineFileRecord> plainVideo() async {
    final video = File(p.join(tempDir.path, 'video.mp4'));
    await video.writeAsBytes([1, 2, 3]);
    return OfflineFileRecord(
      chatId: chatId,
      messageId: 33,
      vaultTitle: 'Vault',
      vaultPath: '/video.mp4',
      displayName: 'video.mp4',
      offlinePath: video.path,
      size: 3,
      sha256: '',
      kind: ViewerKind.video,
      downloadedAt: DateTime.utc(2026, 12, 30),
    );
  }

  test('regenerates a nonempty but undecodable plain thumbnail', () async {
    final record = await plainVideo();
    await thumbDir.create();
    final cache = File(p.join(thumbDir.path, '${chatId}_33.jpg'));
    await cache.writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);
    final svc = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
      frameCapturer: (_) async => _kSamplePng,
    );
    addTearDown(svc.dispose);
    expect(await svc.requestThumbnail(record), _kSamplePng);
    expect(await cache.readAsBytes(), _kSamplePng);
  });

  test('playback reuses the plain thumbnail across service restarts', () async {
    final record = await plainVideo();
    var captures = 0;
    for (var i = 0; i < 2; i++) {
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
      );
      addTearDown(svc.dispose);
      await svc.ensurePlaybackThumbnail(
        chatId: chatId,
        messageId: record.messageId,
        offlinePath: record.offlinePath,
        isEncrypted: false,
        capture: () async {
          captures++;
          return _kSamplePng;
        },
      );
      expect(svc.getCachedBytes(record, isVaultUnlocked: false), _kSamplePng);
    }
    expect(captures, 1);
  });

  for (final succeeds in [true, false]) {
    test(
      succeeds
          ? 'playback reuses a concurrent Downloads capture'
          : 'playback retries a failed Downloads capture',
      () async {
        final record = await plainVideo();
        final pending = Completer<Uint8List?>();
        final started = Completer<void>();
        var captures = 0;
        final svc = OfflineThumbnailService(
          thumbRootDir: thumbDir.path,
          keyService: keyService,
          frameCapturer: (_) {
            started.complete();
            return pending.future;
          },
        );
        addTearDown(svc.dispose);
        final download = svc.requestThumbnail(record);
        await started.future;
        final playback = svc.ensurePlaybackThumbnail(
          chatId: chatId,
          messageId: record.messageId,
          offlinePath: record.offlinePath,
          isEncrypted: false,
          capture: () async {
            captures++;
            return _kSamplePng;
          },
        );
        pending.complete(succeeds ? _kSamplePng : null);
        await download;
        await playback;
        expect(captures, succeeds ? 0 : 1);
        expect(svc.getCachedBytes(record, isVaultUnlocked: false), _kSamplePng);
      },
    );
  }

  test('a reopened player can replace a cancelled capture', () async {
    final record = await plainVideo();
    final svc = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
    );
    addTearDown(svc.dispose);
    final pending = Completer<Uint8List?>();
    final started = Completer<void>();
    Future<void> play(PlaybackFrameCapturer capture) =>
        svc.ensurePlaybackThumbnail(
          chatId: chatId,
          messageId: record.messageId,
          offlinePath: record.offlinePath,
          isEncrypted: false,
          capture: capture,
        );
    final closing = play(() {
      started.complete();
      return pending.future;
    });
    await started.future;
    final reopened = play(() async => _kSampleJpeg);
    pending.complete(null);
    await Future.wait([closing, reopened]);
    expect(svc.getCachedBytes(record, isVaultUnlocked: false), _kSampleJpeg);
  });

  test('pending playback does not block other downloads', () async {
    final record = await plainVideo();
    final pending = Completer<Uint8List?>();
    final started = Completer<void>();
    final svc = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
      frameCapturer: (_) async => _kSampleJpeg,
    );
    addTearDown(svc.dispose);
    final playback = svc.ensurePlaybackThumbnail(
      chatId: chatId,
      messageId: record.messageId,
      offlinePath: record.offlinePath,
      isEncrypted: false,
      capture: () {
        started.complete();
        return pending.future;
      },
    );
    await started.future;
    try {
      final other = record.copyWith(messageId: 35);
      final result = await svc
          .requestThumbnail(other)
          .timeout(const Duration(seconds: 2));
      expect(result, _kSampleJpeg);
    } finally {
      pending.complete(null);
      await playback;
    }
  });

  test('Downloads retries after a lock and unlock during capture', () async {
    final record = await createEncryptedVideoRecord(36);
    await keyService.savePassphrase(passphrase, primaryChatId: chatId);
    final pending = Completer<Uint8List?>();
    final started = Completer<void>();
    final svc = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
      frameCapturer: (_) async {
        if (started.isCompleted) return _kSampleJpeg;
        started.complete();
        return pending.future;
      },
    );
    addTearDown(svc.dispose);
    final previous = svc.requestThumbnail(record);
    await started.future;
    keyService.lockSession();
    await keyService.savePassphrase(passphrase, primaryChatId: chatId);
    final current = svc.requestThumbnail(record);
    pending.complete(_kSamplePng);
    expect(await previous, isNull);
    expect(await current, _kSampleJpeg);
  });

  test('locking during playback capture discards the pending image', () async {
    final record = await createEncryptedVideoRecord(34);
    await keyService.savePassphrase(passphrase, primaryChatId: chatId);
    final svc = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
    );
    addTearDown(svc.dispose);
    await svc.ensurePlaybackThumbnail(
      chatId: chatId,
      messageId: record.messageId,
      offlinePath: record.offlinePath,
      isEncrypted: true,
      capture: () async {
        keyService.lockSession();
        return _kSamplePng;
      },
    );
    expect(svc.getCachedBytes(record, isVaultUnlocked: true), isNull);
    expect(thumbDir.existsSync(), isFalse);
  });

  test(
    'ensurePlaybackThumbnail persists plain .jpg and encrypted .tvthumb cleanly',
    () async {
      final encRecord = await createEncryptedVideoRecord(30);
      final plainVideo = File(p.join(tempDir.path, 'live_plain.mp4'));
      await plainVideo.writeAsBytes([1, 2, 3]);
      final plainRecord = OfflineFileRecord(
        chatId: chatId,
        messageId: 31,
        vaultTitle: 'My Vault',
        vaultPath: '/Videos/live_plain.mp4',
        displayName: 'live_plain.mp4',
        offlinePath: plainVideo.path,
        size: 3,
        sha256: 'lp',
        kind: ViewerKind.video,
        isEncrypted: false,
        downloadedAt: DateTime.utc(2026, 12, 29),
      );

      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
      );
      addTearDown(svc.dispose);

      // Plain save works regardless of lock state.
      await svc.ensurePlaybackThumbnail(
        chatId: chatId,
        messageId: 31,
        offlinePath: plainVideo.path,
        isEncrypted: false,
        capture: () async => _kSampleJpeg,
      );
      expect(File(p.join(thumbDir.path, '${chatId}_31.jpg')).existsSync(), isTrue);
      expect(
        svc.getCachedBytes(plainRecord, isVaultUnlocked: false),
        equals(_kSampleJpeg),
      );

      // Encrypted save while locked must be a no-op (no plaintext leak).
      await svc.ensurePlaybackThumbnail(
        chatId: chatId,
        messageId: 30,
        offlinePath: encRecord.offlinePath,
        isEncrypted: true,
        capture: () async => _kSampleJpeg,
      );
      expect(
        File(p.join(thumbDir.path, '${chatId}_30.tvthumb')).existsSync(),
        isFalse,
      );

      // Unlock and save encrypted thumbnail -> writes .tvthumb, no .jpg.
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      await svc.ensurePlaybackThumbnail(
        chatId: chatId,
        messageId: 30,
        offlinePath: encRecord.offlinePath,
        isEncrypted: true,
        capture: () async => _kSampleJpeg,
      );
      final tvthumb = File(p.join(thumbDir.path, '${chatId}_30.tvthumb'));
      expect(tvthumb.existsSync(), isTrue);
      expect(
        (await tvthumb.readAsBytes()).sublist(0, 2),
        isNot(equals([0xFF, 0xD8])),
      );
      expect(File(p.join(thumbDir.path, '${chatId}_30.jpg')).existsSync(), isFalse);
      expect(
        svc.getCachedBytes(encRecord, isVaultUnlocked: true),
        equals(_kSampleJpeg),
      );
    },
  );

  test(
    'requestThumbnail retries encrypted video after initial empty capture and notifies listeners',
    () async {
      final encRecord = await createEncryptedVideoRecord(40);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);

      var attempts = 0;
      var notifications = 0;
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        frameCapturer: (uri) async {
          attempts++;
          expect(uri, startsWith('http://127.0.0.1:'));
          if (attempts == 1) return null;
          return _kSampleJpeg;
        },
      );
      svc.addListener(() => notifications++);
      addTearDown(svc.dispose);

      // First attempt returns null (e.g. contention with live VideoPlayerScreen).
      expect(await svc.requestThumbnail(encRecord), isNull);
      expect(attempts, 1);
      expect(
        File(p.join(thumbDir.path, '${chatId}_40.tvthumb')).existsSync(),
        isFalse,
      );

      // Subsequent retry succeeds, writes .tvthumb, caches in RAM, and notifies.
      final notificationsBefore = notifications;
      final retried = await svc.requestThumbnail(encRecord);
      expect(retried, equals(_kSampleJpeg));
      expect(attempts, 2);
      expect(
        File(p.join(thumbDir.path, '${chatId}_40.tvthumb')).existsSync(),
        isTrue,
      );
      expect(
        svc.getCachedBytes(encRecord, isVaultUnlocked: true),
        equals(_kSampleJpeg),
      );
      expect(notifications, greaterThan(notificationsBefore));
    },
  );

  test(
    'decryptChunk returns mutable Uint8List and proxy dispose succeeds after serving chunk 0',
    () async {
      final encRecord = await createEncryptedVideoRecord(50);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);

      final encFile = File(encRecord.offlinePath);
      final raf = await encFile.open(mode: FileMode.read);
      final TvencHeader header;
      try {
        header = await TvencCipher.readHeader(raf);
      } finally {
        await raf.close();
      }

      final derived = await keyService.tryResolveFileKeyForHeader(header);
      expect(derived, isNotNull);

      final raf2 = await encFile.open(mode: FileMode.read);
      try {
        final plain = await TvencCipher.decryptChunk(
          raf2,
          header,
          derived!.aesKeyBytes,
          0,
        );
        expect(plain, isNotEmpty);
        // Must NOT throw UnsupportedError (regression for _UnmodifiableUint8ArrayView on Android).
        expect(() => plain.fillRange(0, plain.length, 0), returnsNormally);
      } finally {
        await raf2.close();
      }

      final session = await EncryptedVideoProxyServer.startSession(
        encryptedFile: encFile,
        fileAesKey: derived.aesKeyBytes,
      );
      final client = HttpClient();
      try {
        final req = await client.getUrl(session.streamUri);
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-63');
        final res = await req.close();
        expect(res.statusCode, HttpStatus.partialContent);
        final body = await res.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        expect(body.length, 64);
      } finally {
        client.close(force: true);
      }

      // Disposing after caching chunk 0 must not throw UnsupportedError.
      await expectLater(session.dispose(), completes);
    },
  );

  test(
    'tryExtractNativeVideoThumbnail invokes com.televault.televault/video_thumbnail MethodChannel',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('com.televault.televault/video_thumbnail');
      String? capturedUri;
      int? capturedMaxSide;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'extractThumbnail') {
          final args = call.arguments as Map<Object?, Object?>;
          capturedUri = args['uri'] as String?;
          capturedMaxSide = args['maxSide'] as int?;
          return _kSampleJpeg;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final res = await OfflineThumbnailService.tryExtractNativeVideoThumbnail(
        'http://127.0.0.1:45678/stream/token/secret.mp4',
        maxSide: 384,
      );
      expect(res, equals(_kSampleJpeg));
      expect(capturedUri, 'http://127.0.0.1:45678/stream/token/secret.mp4');
      expect(capturedMaxSide, 384);
    },
  );

  test(
    'fails closed without unhandled error when key storage throws during initial sync',
    () async {
      final failingStorage = AppSecureStorage(
        supportDirectory: () async =>
            throw PlatformException(code: 'read_error', message: 'unavailable'),
        useFileStore: false,
      );
      final ks = TvencKeyService(
        storage: failingStorage,
        accountKeyScope: 'fail_sync',
      );
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: ks,
      );
      addTearDown(svc.dispose);
      addTearDown(ks.dispose);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(svc.isVaultUnlocked, isFalse);
    },
  );

  test(
    'isMostlyBlackImage detects opaque black frames and regenerates stale black cache once',
    () async {
      // 1x1 opaque black PNG
      final blackPng = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSuQmCC',
      );
      // 1x1 opaque white PNG
      final whitePng = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4//8/AAX+Av4N70a4AAAAAElFTkSuQmCC',
      );

      expect(await OfflineThumbnailService.isMostlyBlackImage(blackPng), isTrue);
      expect(await OfflineThumbnailService.isMostlyBlackImage(whitePng), isFalse);
      expect(
        await OfflineThumbnailService.isMostlyBlackImage(_kSamplePng),
        isFalse,
      );

      final plainVideo = File(p.join(tempDir.path, 'stale_black.mp4'));
      await plainVideo.writeAsBytes(Uint8List.fromList(List<int>.filled(64, 1)));
      final record = OfflineFileRecord(
        chatId: -100,
        messageId: 505,
        vaultTitle: 'My Vault',
        vaultPath: '/stale_black.mp4',
        displayName: 'stale_black.mp4',
        offlinePath: plainVideo.path,
        size: 64,
        sha256: 'sha505',
        kind: ViewerKind.video,
        isEncrypted: false,
        downloadedAt: DateTime.utc(2026, 6, 1),
      );
      final cachedJpg = File(p.join(thumbDir.path, '-100_505.jpg'));
      await cachedJpg.parent.create(recursive: true);
      await cachedJpg.writeAsBytes(blackPng);

      final ks = TvencKeyService(
        storage: storage,
        accountKeyScope: 'black_retry_test',
      );
      var captureCalls = 0;
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: ks,
        frameCapturer: (_) async {
          captureCalls++;
          return whitePng;
        },
      );
      addTearDown(svc.dispose);
      addTearDown(ks.dispose);

      final refreshed = await svc.requestThumbnail(record);
      expect(captureCalls, 1);
      expect(refreshed, equals(whitePng));
      expect(await cachedJpg.readAsBytes(), equals(whitePng));

      // If a capturer genuinely returns black, a fresh session only retries once.
      await cachedJpg.writeAsBytes(blackPng);
      var blackCalls = 0;
      final svc2 = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: ks,
        frameCapturer: (_) async {
          blackCalls++;
          return blackPng;
        },
      );
      addTearDown(svc2.dispose);

      final first = await svc2.requestThumbnail(record);
      expect(first, equals(blackPng));
      expect(blackCalls, 1);
      final second = await svc2.requestThumbnail(record);
      expect(second, equals(blackPng));
      expect(blackCalls, 1);
    },
  );

  test(
    'cached disk thumbnail resolves immediately without waiting behind slow uncached decode',
    () async {
      final ks = TvencKeyService(
        storage: storage,
        accountKeyScope: 'fast_disk_cache_test',
      );
      addTearDown(ks.dispose);
      final slowStarted = Completer<void>();
      final releaseSlow = Completer<void>();

      final slowVideo = File(p.join(tempDir.path, 'slow.mp4'));
      await slowVideo.writeAsBytes([1, 2, 3]);
      final cachedVideo = File(p.join(tempDir.path, 'cached.mp4'));
      await cachedVideo.writeAsBytes([4, 5, 6]);

      // Pre-populate disk cache for video 2 (bright JPEG).
      final cachedThumb = File(p.join(thumbDir.path, '1_2.jpg'));
      await cachedThumb.parent.create(recursive: true);
      await cachedThumb.writeAsBytes(_kSampleJpeg);

      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: ks,
        frameCapturer: (uri) async {
          if (uri.contains('slow.mp4')) {
            slowStarted.complete();
            await releaseSlow.future;
          }
          return _kSampleJpeg;
        },
      );
      addTearDown(svc.dispose);

      final slowRecord = OfflineFileRecord(
        chatId: 1,
        messageId: 1,
        vaultTitle: 'V',
        vaultPath: '/slow.mp4',
        displayName: 'slow.mp4',
        offlinePath: slowVideo.path,
        size: 3,
        sha256: '',
        kind: ViewerKind.video,
        downloadedAt: DateTime.utc(2027, 1, 1),
      );
      final cachedRecord = OfflineFileRecord(
        chatId: 1,
        messageId: 2,
        vaultTitle: 'V',
        vaultPath: '/cached.mp4',
        displayName: 'cached.mp4',
        offlinePath: cachedVideo.path,
        size: 3,
        sha256: '',
        kind: ViewerKind.video,
        downloadedAt: DateTime.utc(2027, 1, 1),
      );

      final slowFuture = svc.requestThumbnail(slowRecord);
      await slowStarted.future;

      // Video 2 must resolve immediately from disk cache while video 1 is still blocked!
      final fastBytes = await svc.requestThumbnail(cachedRecord);
      expect(fastBytes, equals(_kSampleJpeg));
      expect(
        svc.getCachedBytes(cachedRecord, isVaultUnlocked: false),
        equals(_kSampleJpeg),
      );

      releaseSlow.complete();
      expect(await slowFuture, equals(_kSampleJpeg));
    },
  );

  test(
    'remoteFailureCooldown skips repeated failing remote thumbnail requests',
    () async {
      final td = ScriptedTd();
      var getMessageCalls = 0;
      td.onSend = (r) async {
        if (r['@type'] == 'getMessage') {
          getMessageCalls++;
          return {'@type': 'error', 'code': 500, 'message': 'unavailable'};
        }
        return {'@type': 'ok'};
      };
      final svc = OfflineThumbnailService(
        td: td,
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        frameCapturer: (_) async => null,
        remoteFailureCooldown: const Duration(minutes: 5),
      );
      addTearDown(svc.dispose);

      final entry = VaultEntry(
        messageId: 77,
        path: '/Movies/large_fail.mp4',
        size: 1024,
        sha256: 'h',
        mtime: DateTime.utc(2027, 1, 2),
      );

      expect(await svc.requestVaultThumbnail(chatId, entry), isNull);
      final callsAfterFirst = getMessageCalls;
      expect(callsAfterFirst, greaterThan(0));

      // Second call within cooldown must return null immediately without hitting TDLib.
      expect(await svc.requestVaultThumbnail(chatId, entry), isNull);
      expect(getMessageCalls, equals(callsAfterFirst));
    },
  );
}
