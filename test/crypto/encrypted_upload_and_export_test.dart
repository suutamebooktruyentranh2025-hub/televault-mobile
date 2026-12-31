import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/caption_codec.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/file_export.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/services/vault_service.dart';

import '../helpers/test_db.dart';

class _FakeTd implements TdSender {
  final _updateCtrl = StreamController<Map<String, dynamic>>.broadcast();
  Map<String, dynamic> Function(Map<String, dynamic> request)? onSend;

  @override
  Stream<Map<String, dynamic>> get updates => _updateCtrl.stream;

  void pushUpdate(Map<String, dynamic> update) {
    _updateCtrl.add(update);
  }

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) async {
    final handler = onSend;
    if (handler == null) return {'@type': 'ok'};
    return handler(request);
  }

  Future<void> dispose() => _updateCtrl.close();
}

Uint8List _testMasterSecret() =>
    Uint8List.fromList(List<int>.generate(32, (i) => (i * 7 + 13) & 0xff));

Uint8List _patternBytes(int length) {
  final rng = Random(42);
  return Uint8List.fromList(
    List<int>.generate(length, (_) => rng.nextInt(256)),
  );
}

void main() {
  late Directory tempDir;
  late _FakeTd td;
  late IndexDb db;
  late String dbPath;
  late VaultService vault;
  final neutralStagingPattern = RegExp(r'payload_[0-9a-f]{16}\.tvenc$');

  setUp(() async {
    sqfliteFfiInit();
    tempDir = await Directory.systemTemp.createTemp('televault_enc_up_test_');
    td = _FakeTd();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    vault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero),
      chatId: -100,
      legacyTdApi: false,
    );
  });

  tearDown(() async {
    await td.dispose();
    await db.close();
    await deleteTestDb(dbPath);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('failed encrypted preparation cannot retry as an ordinary upload', () async {
    final source = File(p.join(tempDir.path, 'missing.mp4'));
    final (task, done) = vault.enqueueEncryptedUpload(
      source, '/missing.mp4', masterSecret: _testMasterSecret(),
    );
    await done;
    expect(task.status, TransferStatus.failed);
    await source.writeAsBytes([1, 2]);
    vault.retryTransfer(task);
    vault.queue.retryFailedKind(TransferKind.upload);
    expect(vault.queue.tasks.single, same(task));
    expect(task.status, TransferStatus.failed);
  });

  test('long flood wait never resumes encryption with a wiped key', () async {
    addTearDown(vault.queue.dispose);
    final source = File(p.join(tempDir.path, 'wait.mp4'));
    await source.writeAsBytes(_patternBytes(4096));
    td.onSend = (_) => throw Exception('FLOOD_WAIT_120');
    final (task, done) = vault.enqueueEncryptedUpload(
      source, '/wait.mp4', masterSecret: _testMasterSecret(),
    );
    await done;
    expect(task.status, TransferStatus.failed);
    vault.queue.resumeKind(TransferKind.upload);
    expect(task.status, TransferStatus.failed);
    expect(await db.transfersPending(), isEmpty);
  });

  test('restore never re-enqueues plaintext from a pending encrypted upload', () async {
    final source = File(p.join(tempDir.path, 'restore.mp4'));
    await source.writeAsBytes([1, 2, 3]);
    await db.transferAdd(kind: TransferKind.upload, label: 'restore.mp4',
        localPath: source.path, destPath: '/restore.mp4.tvenc');
    await vault.restorePendingTransfers(autoStart: false);
    expect(vault.queue.tasks.where((t) => t.canCancel), isEmpty);
    expect(await db.transfersPending(), isEmpty);
    expect(source.existsSync(), isTrue);
  });

  test('cancelling a pending encrypted part prevents the remaining sends', () async {
    final source = File(p.join(tempDir.path, 'test.mp4'));
    await source.writeAsBytes(_patternBytes(4096));
    final started = Completer<void>();
    var sends = 0;
    var withdrawals = 0;
    td.onSend = (req) {
      if (req['@type'] == 'sendMessage') {
        sends++;
        if (!started.isCompleted) started.complete();
        return {'id': 17, 'sending_state': {'@type': 'messageSendingStatePending'}};
      }
      if (req['@type'] == 'deleteMessages') withdrawals++;
      return {'@type': 'ok'};
    };
    final (task, done) = vault.enqueueEncryptedUpload(
      source, '/test.mp4', masterSecret: _testMasterSecret(), maxSinglePartBytes: 2048,
    );
    await started.future.timeout(const Duration(seconds: 3));
    vault.queue.cancel(task.id);
    await done.timeout(const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);
    expect(task.status, TransferStatus.cancelled);
    expect(sends, 1);
    expect(withdrawals, 1);
    expect(await db.getAll(), isEmpty);
    expect(await source.exists(), isTrue);
  });

  test(
    'single-part encrypted upload uses neutral staging filename, sets v1 enc caption, and cleans up',
    () async {
      final source = File(p.join(tempDir.path, 'Trip.mp4'));
      final plainBytes = _patternBytes(4096);
      await source.writeAsBytes(plainBytes);

      final masterSecret = _testMasterSecret();
      final masterSnapshot = Uint8List.fromList(masterSecret);
      final uploadedFiles = <String>[];
      String? capturedCaption;
      int nextRealId = 100;
      int nextTempId = 10;
      int nextFileId = 500;
      final storedMessages = <int, Map<String, dynamic>>{};

      td.onSend = (req) {
        switch (req['@type']) {
          case 'sendMessage':
            final content = req['input_message_content'] as Map<String, dynamic>;
            final docWrapper = content['document'] as Map<String, dynamic>;
            final localFile = docWrapper['document'] as Map<String, dynamic>;
            final path = localFile['path'] as String;
            uploadedFiles.add(path);
            expect(File(path).existsSync(), isTrue);
            expect(p.basename(path), matches(neutralStagingPattern));
            expect(docWrapper['disable_content_type_detection'], isTrue);
            expect(content.containsKey('thumbnail'), isFalse);
            expect(docWrapper.containsKey('thumbnail'), isFalse);
            capturedCaption = (content['caption'] as Map<String, dynamic>)['text']
                as String;

            final tempId = nextTempId++;
            final realId = nextRealId++;
            final fileId = nextFileId++;
            final size = File(path).lengthSync();
            final msg = <String, dynamic>{
              '@type': 'message',
              'id': realId,
              'chat_id': -100,
              'content': {
                '@type': 'messageDocument',
                'document': {
                  '@type': 'document',
                  'file_name': p.basename(path),
                  'document': {'@type': 'file', 'id': fileId, 'size': size},
                },
                'caption': {'@type': 'formattedText', 'text': capturedCaption},
              },
            };
            storedMessages[realId] = msg;

            Timer(const Duration(milliseconds: 5), () {
              td.pushUpdate({
                '@type': 'updateFile',
                'file': {
                  'id': fileId,
                  'size': size,
                  'remote': {
                    'uploaded_size': size,
                    'is_uploading_completed': true,
                  },
                },
              });
              td.pushUpdate({
                '@type': 'updateMessageSendSucceeded',
                'old_message_id': tempId,
                'message': msg,
              });
            });

            return {
              ...msg,
              'id': tempId,
              'sending_state': {'@type': 'messageSendingStatePending'},
            };
          case 'getMessage':
            final id = req['message_id'] as int;
            return Map<String, dynamic>.from(storedMessages[id]!);
          default:
            return {'@type': 'ok'};
        }
      };

      final (_, done) = vault.enqueueEncryptedUpload(
        source,
        '/Videos/Trip.mp4',
        masterSecret: masterSecret,
      );
      await done;

      expect(uploadedFiles, hasLength(1));
      expect(File(uploadedFiles.single).existsSync(), isFalse);
      expect(masterSecret, equals(masterSnapshot));

      final decoded = jsonDecode(capturedCaption!) as Map<String, dynamic>;
      expect(decoded['v'], 1);
      expect(decoded['path'], '/Videos/Trip.mp4.tvenc');
      final enc = decoded['enc'] as Map<String, dynamic>;
      expect(enc['v'], 1);
      expect(enc['origExt'], 'mp4');

      final indexed = await db.getAll();
      expect(indexed, hasLength(1));
      expect(indexed.single.path, '/Videos/Trip.mp4.tvenc');
      expect(indexed.single.isEncrypted, isTrue);
      expect(indexed.single.displayName, 'Trip.mp4');
    },
  );

  test(
    'encrypted upload deletes neutral staging .tvenc file when td.send throws',
    () async {
      final source = File(p.join(tempDir.path, 'Fail.mp4'));
      await source.writeAsBytes(_patternBytes(2048));
      final masterSecret = _testMasterSecret();
      String? capturedPath;

      td.onSend = (req) {
        if (req['@type'] == 'sendMessage') {
          final content = req['input_message_content'] as Map<String, dynamic>;
          final docWrapper = content['document'] as Map<String, dynamic>;
          final localFile = docWrapper['document'] as Map<String, dynamic>;
          capturedPath = localFile['path'] as String;
          expect(p.basename(capturedPath!), matches(neutralStagingPattern));
          throw StateError('simulated upload failure');
        }
        return {'@type': 'ok'};
      };

      final (task, done) = vault.enqueueEncryptedUpload(
        source,
        '/Videos/Fail.mp4',
        masterSecret: masterSecret,
      );
      await done;

      expect(task.status, TransferStatus.failed);
      expect(task.error, isA<StateError>());
      expect(capturedPath, isNotNull);
      expect(File(capturedPath!).existsSync(), isFalse);
    },
  );

  test(
    'retry after transient td.send failure still encrypts with real masterSecret',
    () async {
      final retryQueue = TransferQueue(
        maxConcurrent: 1,
        maxAttempts: 2,
        baseBackoff: Duration.zero,
      );
      final retryVault = VaultService(
        td: td,
        db: db,
        channel: ChannelService(td, db),
        queue: retryQueue,
        chatId: -100,
        legacyTdApi: false,
      );

      final source = File(p.join(tempDir.path, 'Retry.mp4'));
      final plainBytes = _patternBytes(3072);
      await source.writeAsBytes(plainBytes);

      final masterSecret = _testMasterSecret();
      final masterSnapshot = Uint8List.fromList(masterSecret);
      var attempts = 0;
      Uint8List? uploadedEncryptedBytes;
      final storedMessages = <int, Map<String, dynamic>>{};

      td.onSend = (req) {
        switch (req['@type']) {
          case 'sendMessage':
            attempts++;
            final content = req['input_message_content'] as Map<String, dynamic>;
            final docWrapper = content['document'] as Map<String, dynamic>;
            final localFile = docWrapper['document'] as Map<String, dynamic>;
            final path = localFile['path'] as String;
            if (attempts == 1) {
              throw StateError('transient network error');
            }
            uploadedEncryptedBytes = File(path).readAsBytesSync();
            final caption = (content['caption'] as Map<String, dynamic>)['text']
                as String;
            final size = uploadedEncryptedBytes!.length;
            const tempId = 55;
            const realId = 555;
            const fileId = 955;
            final msg = <String, dynamic>{
              '@type': 'message',
              'id': realId,
              'chat_id': -100,
              'content': {
                '@type': 'messageDocument',
                'document': {
                  '@type': 'document',
                  'file_name': p.basename(path),
                  'document': {'@type': 'file', 'id': fileId, 'size': size},
                },
                'caption': {'@type': 'formattedText', 'text': caption},
              },
            };
            storedMessages[realId] = msg;
            Timer(const Duration(milliseconds: 5), () {
              td.pushUpdate({
                '@type': 'updateFile',
                'file': {
                  'id': fileId,
                  'size': size,
                  'remote': {
                    'uploaded_size': size,
                    'is_uploading_completed': true,
                  },
                },
              });
              td.pushUpdate({
                '@type': 'updateMessageSendSucceeded',
                'old_message_id': tempId,
                'message': msg,
              });
            });
            return {
              ...msg,
              'id': tempId,
              'sending_state': {'@type': 'messageSendingStatePending'},
            };
          case 'getMessage':
            final id = req['message_id'] as int;
            return Map<String, dynamic>.from(storedMessages[id]!);
          default:
            return {'@type': 'ok'};
        }
      };

      final (task, done) = retryVault.enqueueEncryptedUpload(
        source,
        '/Videos/Retry.mp4',
        masterSecret: masterSecret,
        chunkPlaintextSize: 1024,
      );
      await done;

      expect(attempts, 2);
      expect(task.status, TransferStatus.done);
      expect(masterSecret, equals(masterSnapshot));
      expect(uploadedEncryptedBytes, isNotNull);

      final encFile = File(p.join(tempDir.path, 'retry_uploaded.tvenc'));
      await encFile.writeAsBytes(uploadedEncryptedBytes!);
      final raf = await encFile.open(mode: FileMode.read);
      final header = await TvencCipher.readHeader(raf);
      await raf.close();
      final derived = await deriveTvencFileKey(masterSecret, header.fileSalt);
      final outPlain = File(p.join(tempDir.path, 'retry_decrypted.mp4'));
      await TvencCipher.decryptToFile(
        encryptedSource: encFile,
        plainDest: outPlain,
        fileAesKey: derived.aesKeyBytes,
      );
      expect(await outPlain.readAsBytes(), equals(plainBytes));
    },
  );

  test(
    'multi-part encrypted upload splits shards, writes v2 manifest, cleans up, and reassembles cleanly',
    () async {
      final source = File(p.join(tempDir.path, 'Big.mp4'));
      final plainBytes = _patternBytes(5800);
      await source.writeAsBytes(plainBytes);

      final masterSecret = _testMasterSecret();
      final remoteShardBytes = <int, Uint8List>{};
      final uploadedPaths = <String>[];
      final uploadedCaptions = <String>[];
      final storedMessages = <int, Map<String, dynamic>>{};
      final fileIdToMsgId = <int, int>{};

      int nextTempId = 10;
      int nextRealId = 200;
      int nextFileId = 700;

      td.onSend = (req) {
        switch (req['@type']) {
          case 'sendMessage':
            final content = req['input_message_content'] as Map<String, dynamic>;
            final docWrapper = content['document'] as Map<String, dynamic>;
            final localFile = docWrapper['document'] as Map<String, dynamic>;
            final path = localFile['path'] as String;
            final caption = (content['caption'] as Map<String, dynamic>)['text']
                as String;
            expect(docWrapper['disable_content_type_detection'], isTrue);
            expect(content.containsKey('thumbnail'), isFalse);
            expect(docWrapper.containsKey('thumbnail'), isFalse);
            uploadedPaths.add(path);
            uploadedCaptions.add(caption);

            final bytes = File(path).readAsBytesSync();
            final tempId = nextTempId++;
            final realId = nextRealId++;
            final fileId = nextFileId++;
            remoteShardBytes[realId] = Uint8List.fromList(bytes);
            fileIdToMsgId[fileId] = realId;

            final msg = <String, dynamic>{
              '@type': 'message',
              'id': realId,
              'chat_id': -100,
              'content': {
                '@type': 'messageDocument',
                'document': {
                  '@type': 'document',
                  'file_name': p.basename(path),
                  'document': {
                    '@type': 'file',
                    'id': fileId,
                    'size': bytes.length,
                  },
                },
                'caption': {'@type': 'formattedText', 'text': caption},
              },
            };
            storedMessages[realId] = msg;

            Timer(const Duration(milliseconds: 5), () {
              td.pushUpdate({
                '@type': 'updateFile',
                'file': {
                  'id': fileId,
                  'size': bytes.length,
                  'remote': {
                    'uploaded_size': bytes.length,
                    'is_uploading_completed': true,
                  },
                },
              });
              td.pushUpdate({
                '@type': 'updateMessageSendSucceeded',
                'old_message_id': tempId,
                'message': msg,
              });
            });

            return {
              ...msg,
              'id': tempId,
              'sending_state': {'@type': 'messageSendingStatePending'},
            };
          case 'getMessage':
            final id = req['message_id'] as int;
            return Map<String, dynamic>.from(storedMessages[id]!);
          case 'getFile':
            final fileId = req['file_id'] as int;
            final msgId = fileIdToMsgId[fileId]!;
            final bytes = remoteShardBytes[msgId]!;
            return {
              '@type': 'file',
              'id': fileId,
              'size': bytes.length,
              'local': {'is_downloading_completed': false, 'path': ''},
            };
          case 'downloadFile':
            final fileId = req['file_id'] as int;
            final msgId = fileIdToMsgId[fileId]!;
            final bytes = remoteShardBytes[msgId]!;
            final dlDir = Directory(p.join(tempDir.path, 'td_dl'))
              ..createSync(recursive: true);
            final dlFile = File(p.join(dlDir.path, 'shard_$msgId.bin'));
            dlFile.writeAsBytesSync(bytes);
            Timer(const Duration(milliseconds: 5), () {
              td.pushUpdate({
                '@type': 'updateFile',
                'file': {
                  'id': fileId,
                  'size': bytes.length,
                  'local': {
                    'downloaded_size': bytes.length,
                    'is_downloading_completed': true,
                    'path': dlFile.path,
                  },
                },
              });
            });
            return {'@type': 'ok'};
          default:
            return {'@type': 'ok'};
        }
      };

      final (_, done) = vault.enqueueEncryptedUpload(
        source,
        '/Videos/Big.mp4',
        masterSecret: masterSecret,
        maxSinglePartBytes: 2500,
        chunkPlaintextSize: 1024,
      );
      await done;

      // Expect 3 shards (5800 + header/meta/tags ~= 6000 bytes / 2500) + 1 manifest message.
      expect(uploadedPaths.length, greaterThanOrEqualTo(4));
      for (final path in uploadedPaths) {
        expect(File(path).existsSync(), isFalse);
      }

      // Shards carry encodePartCaption (v:2, partOf, index).
      for (var i = 0; i < uploadedCaptions.length - 1; i++) {
        final decoded = jsonDecode(uploadedCaptions[i]) as Map<String, dynamic>;
        expect(decoded['v'], captionVersionV2);
        expect(decoded.containsKey('partOf'), isTrue);
        expect(decoded['index'], i);
      }

      // Final manifest carries v:2 with parts list and enc metadata.
      final manifestJson =
          jsonDecode(uploadedCaptions.last) as Map<String, dynamic>;
      expect(manifestJson['v'], captionVersionV2);
      expect(manifestJson['path'], '/Videos/Big.mp4.tvenc');
      final parts = manifestJson['parts'] as List<dynamic>;
      expect(parts.length, uploadedCaptions.length - 1);

      final indexed = await db.getAll();
      expect(indexed, hasLength(1));
      final entry = indexed.single;
      expect(entry.isEncrypted, isTrue);
      expect(entry.parts, hasLength(parts.length));

      // Reassemble via VaultService download & verify SHA-256 + full decryption.
      final (_, dlDone) = vault.enqueueDownload(entry);
      await dlDone;

      final assembledPath = await vault.readLocalPath(entry.messageId);
      expect(assembledPath, isNotNull);
      final assembledFile = File(assembledPath!);
      expect(assembledFile.existsSync(), isTrue);
      final actualSha =
          (await sha256.bind(assembledFile.openRead()).first).toString();
      expect(actualSha, entry.sha256);

      final raf = await assembledFile.open(mode: FileMode.read);
      final header = await TvencCipher.readHeader(raf);
      await raf.close();
      final derived = await deriveTvencFileKey(masterSecret, header.fileSalt);
      final decryptedOut = File(p.join(tempDir.path, 'reassembled_Big.mp4'));
      await TvencCipher.decryptToFile(
        encryptedSource: assembledFile,
        plainDest: decryptedOut,
        fileAesKey: derived.aesKeyBytes,
      );
      expect(await decryptedOut.readAsBytes(), equals(plainBytes));
    },
  );

  test(
    'exportEncryptedVaultEntry exports decrypted original and raw .tvenc backup',
    () async {
      final saveAsDir = Directory(p.join(tempDir.path, 'save_as'))
        ..createSync(recursive: true);
      await db.setSaveAsDirectory(saveAsDir.path);

      final source = File(p.join(tempDir.path, 'Trip.mp4'));
      final plainBytes = _patternBytes(3500);
      await source.writeAsBytes(plainBytes);

      final masterSecret = _testMasterSecret();
      final encryptedFile = File(p.join(tempDir.path, 'payload_deadbeef.tvenc'));
      await TvencCipher.encryptFile(
        source: source,
        dest: encryptedFile,
        originChatId: -100,
        masterSecret: masterSecret,
        meta: const TvencEmbeddedMeta(
          originalName: 'Trip.mp4',
          mimeType: 'video/mp4',
        ),
        chunkPlaintextSize: 1024,
      );

      final encSha =
          (await sha256.bind(encryptedFile.openRead()).first).toString();
      final entry = VaultEntry(
        messageId: 42,
        path: '/Videos/Trip.mp4.tvenc',
        size: encryptedFile.lengthSync(),
        sha256: encSha,
        mtime: DateTime.utc(2026, 12, 29),
        localPath: encryptedFile.path,
        enc: const VaultEncryptionMeta(origExt: 'mp4'),
      );
      await db.upsert(entry);

      final raf = await encryptedFile.open(mode: FileMode.read);
      final header = await TvencCipher.readHeader(raf);
      await raf.close();
      final derived = await deriveTvencFileKey(masterSecret, header.fileSalt);

      final decryptedDest = await exportEncryptedVaultEntry(
        db: db,
        vault: vault,
        entry: entry,
        mode: EncryptedExportMode.decryptedOriginal,
        fileAesKey: derived.aesKeyBytes,
      );
      expect(decryptedDest, isNotNull);
      expect(p.basename(decryptedDest!), 'Trip.mp4');
      expect(await File(decryptedDest).readAsBytes(), equals(plainBytes));

      final rawDest = await exportEncryptedVaultEntry(
        db: db,
        vault: vault,
        entry: entry,
        mode: EncryptedExportMode.rawEncryptedBackup,
      );
      expect(rawDest, isNotNull);
      expect(p.basename(rawDest!), 'Trip.mp4.tvenc');
      expect(
        await File(rawDest).readAsBytes(),
        equals(await encryptedFile.readAsBytes()),
      );
    },
  );
}
