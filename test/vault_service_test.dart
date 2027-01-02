import 'dart:async';
import 'dart:io';

import 'helpers/test_db.dart';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/cover_cache_service.dart';
import 'package:televault/services/file_export.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/telegram/bot_pool_store.dart';
import 'package:televault/services/telegram/bot_upload_pool.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/services/vault_service.dart';
import 'package:televault/services/telegram/td_client.dart';
import 'package:televault/utils/trash.dart';

import 'helpers/scripted_td.dart';

VaultEntry f(int id, String path, {List<String> tags = const [], String sha256 = 'h'}) =>
    VaultEntry(messageId: id, path: path, size: 1, sha256: sha256, mtime: DateTime.utc(2026), tags: tags);

void main() {
  late ScriptedTd td;
  late IndexDb db;
  late String dbPath;
  late VaultService vault;

  setUp(() async {
    sqfliteFfiInit();
    td = ScriptedTd();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    vault = VaultService(
      td: td, db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero),
      chatId: -100,
    );
  });

  tearDown(() async {
    await db.close();
    await deleteTestDb(dbPath);
  });

  for (final legacy in [true, false]) {
    test(
      'plain video attaches a small JPEG and removes temporary file legacy=$legacy',
      () async {
        final dir = Directory.systemTemp.createTempSync();
        addTearDown(() => dir.deleteSync(recursive: true));
        final video = await File(
          '${dir.path}/demo.mp4',
        ).writeAsBytes([1, 2, 3]);
        final service = VaultService(
          td: td,
          db: db,
          channel: vault.channel,
          queue: vault.queue,
          chatId: -100,
          legacyTdApi: legacy,
          captureUploadFrame: (_) async =>
              img.encodePng(img.Image(width: 640, height: 360)),
        );
        File? thumbnail;
        td.onSend = (r) async {
          if (r['@type'] != 'sendMessage') return {};
          final content = r['input_message_content'];
          final input = (legacy ? content : content['document'])['thumbnail'];
          expect(input['@type'], 'inputThumbnail');
          thumbnail = File(input['thumbnail']['path']);
          final bytes = await thumbnail!.readAsBytes();
          expect(bytes.length, lessThan(200000));
          expect(img.decodeJpg(bytes)!.width, 320);
          expect(input['height'], 180);
          return {'id': 109};
        };
        final (_, done) = service.enqueueUpload(video, '/demo.mp4');
        await done;
        expect(thumbnail, isNotNull);
        expect(thumbnail!.existsSync(), isFalse);
        expect((await db.getAll()).single.messageId, 109);
      },
    );
  }

  test('missing video decoder does not block a plain upload', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final video = await File('${dir.path}/movie.mp4').writeAsBytes([1, 2, 3]);
    var calls = 0;
    final service = VaultService(
      td: td,
      db: db,
      channel: vault.channel,
      queue: vault.queue,
      chatId: -100,
      captureUploadFrame: (_) async {
        calls++;
        throw StateError('no decoder');
      },
    );
    td.responses['sendMessage'] = [
      {'id': 111},
    ];
    final (_, done) = service.enqueueUpload(video, '/movie.mp4');
    await done;
    expect(calls, 1);
    expect((await db.getAll()).single.messageId, 111);
    final request = td.sent.singleWhere((r) => r['@type'] == 'sendMessage');
    expect(request['input_message_content']['thumbnail'], isNull);
  });

  test('renameFile edits caption with new path', () async {
    await db.upsert(f(1, '/old.txt'));
    await vault.renameFile(1, '/new.txt');
    final req = td.sent.singleWhere((r) => r['@type'] == 'editMessageCaption');
    expect(req['chat_id'], -100);
    expect(req['message_id'], 1);
    expect((req['caption'] as Map)['text'], contains('"/new.txt"'));
  });

  test('deleteEntries sends deleteMessages with revoke', () async {
    await db.upsert(f(1, '/a.txt'));
    await vault.deleteEntries([1]);
    final req = td.sent.singleWhere((r) => r['@type'] == 'deleteMessages');
    expect(req['message_ids'], [1]);
    expect(req['revoke'], true);
  });

  test('trashEntries moves file into Rác via editCaption', () async {
    await db.upsert(f(1, '/a.txt'));
    await db.upsert(VaultEntry.dirMarker(messageId: 9, path: kTrashFolder));
    await vault.trashEntries([1]);
    final edits = td.sent.where((r) => r['@type'] == 'editMessageCaption').toList();
    expect(edits, hasLength(1));
    expect((edits.first['caption'] as Map)['text'], contains('"/Rác/a.txt"'));
    expect((await db.getAll()).singleWhere((e) => e.messageId == 1).path, '/Rác/a.txt');
  });

  test('deleteFolder outside trash moves folder into Rác', () async {
    await db.upsert(f(1, '/x/a.txt'));
    await db.upsert(VaultEntry.dirMarker(messageId: 9, path: kTrashFolder));
    await vault.deleteFolder('/x/');
    final edits = td.sent.where((r) => r['@type'] == 'editMessageCaption').toList();
    expect(edits.length, 1);
    expect((edits.first['caption'] as Map)['text'], contains('"/Rác/x/a.txt"'));
  });

  test('deleteFolder inside trash permanently deletes', () async {
    await db.upsert(f(1, '/Rác/a.txt'));
    await vault.deleteFolder('/Rác/');
    final req = td.sent.singleWhere((r) => r['@type'] == 'deleteMessages');
    expect(req['message_ids'], [1]);
  });

  test('restoreEntries moves file back from Rác', () async {
    await db.upsert(f(1, '/Rác/docs/a.txt'));
    await vault.restoreEntries([1]);
    final edit = td.sent.singleWhere((r) => r['@type'] == 'editMessageCaption');
    expect((edit['caption'] as Map)['text'], contains('"/docs/a.txt"'));
    expect((await db.getAll()).single.path, '/docs/a.txt');
  });

  test('renameFolder edits caption of every descendant and journals', () async {
    await db.upsert(f(1, '/x/a.txt'));
    await db.upsert(f(2, '/x/b/c.txt'));
    await db.upsert(VaultEntry.dirMarker(messageId: 4, path: '/x/sub2/'));
    await db.upsert(f(3, '/y/d.txt'));
    await vault.renameFolder('/x/', '/z/');
    expect(td.sent.where((r) => r['@type'] == 'editMessageCaption').length, 2);
    expect(td.sent.where((r) => r['@type'] == 'editMessageText').length, 1);
    expect(await db.journalPending(), isEmpty);
  });

  test('moveFolder relocates folder under dest parent', () async {
    await db.upsert(f(1, '/src/a.txt'));
    await db.upsert(VaultEntry.dirMarker(messageId: 2, path: '/src/'));
    await db.setFolderTags('/src/', ['t1']);
    await vault.moveFolder('/src/', '/dest/');
    expect((await db.getAll()).singleWhere((e) => e.messageId == 1).path, '/dest/src/a.txt');
    expect((await db.folderTagsIndex())['/dest/src/'], ['t1']);
  });

  test('moveFolder throws when dest is inside source tree', () async {
    await db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/src/'));
    expect(
      () => vault.moveFolder('/src/', '/src/sub/'),
      throwsA(isA<FolderMoveException>()),
    );
  });

  test('moveFolder can move nested folder to vault root', () async {
    await db.upsert(f(1, '/archive/manga/a.txt'));
    await vault.moveFolder('/archive/manga/', '/');
    expect((await db.getAll()).singleWhere((e) => e.messageId == 1).path, '/manga/a.txt');
  });

  test('setFolderTags edits marker caption preserving path', () async {
    await db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/manga/'));
    await vault.setFolderTags('/manga/', ['manga']);
    final req = td.sent.singleWhere((r) => r['@type'] == 'editMessageText');
    final text = ((req['input_message_content'] as Map)['text'] as Map)['text'] as String;
    expect(text, contains('"manga"'));
    expect(text, contains('"/manga/"'));
    expect((await db.folderTagsIndex())['/manga/'], ['manga']);
  });

  test('setFolderTags without marker sends marker with tags', () async {
    await db.upsert(f(1, '/manga/a.txt'));
    await vault.setFolderTags('/manga/', ['series', 'cbz']);
    final req = td.sent.singleWhere((r) => r['@type'] == 'sendMessage');
    final text = ((req['input_message_content'] as Map)['text'] as Map)['text'] as String;
    expect(text, contains('"tags"'));
    expect(text, contains('series'));
    expect(text, contains('cbz'));
    expect((await db.folderTagsIndex())['/manga/'], ['cbz', 'series']);
  });

  test('renameTag renames tag on folder marker caption', () async {
    await db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/manga/', tags: ['old']));
    await db.setFolderTags('/manga/', ['old']);
    await vault.renameTag('old', 'Kiếm Hiệp');
    expect((await db.folderTagsIndex())['/manga/'], ['Kiếm Hiệp']);
    final edit = td.sent.singleWhere((r) => r['@type'] == 'editMessageText');
    final text = ((edit['input_message_content'] as Map)['text'] as Map)['text'] as String;
    expect(text, contains('Kiếm Hiệp'));
  });

  test('createFolder sends marker text message', () async {
    await vault.createFolder('/mới/');
    final req = td.sent.singleWhere((r) => r['@type'] == 'sendMessage');
    final content = req['input_message_content'] as Map;
    expect(content['@type'], 'inputMessageText');
    expect(((content['text'] as Map)['text'] as String), contains('"/mới/"'));
  });

  test('checkDuplicate returns existing entry by sha', () async {
    await db.upsert(VaultEntry(messageId: 1, path: '/a.pdf', size: 9,
        sha256: 'dup', mtime: DateTime.utc(2026)));
    final hit = await vault.checkDuplicate('dup');
    expect(hit!.path, '/a.pdf');
  });

  test('resumePendingJournal replays remaining steps', () async {
    await db.journalAdd('editCaption', {'messageId': 5, 'caption': '{"v":1,"path":"/j.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'});
    await vault.resumePendingJournal();
    expect(td.sent.single['@type'], 'editMessageCaption');
    expect(await db.journalPending(), isEmpty);
  });

  test('resumePendingJournal drops stale journal on 404', () async {
    td.throwOn['editMessageCaption'] = TdException(404, 'Not Found');
    await db.journalAdd('editCaption', {'messageId': 5, 'caption': '{"v":1,"path":"/j.txt","size":1,"sha256":"h","mtime":"2026-01-01T00:00:00Z"}'});
    await vault.resumePendingJournal();
    expect(await db.journalPending(), isEmpty);
  });

  test('resolveConflictsNow drops stale index entry on message not found', () async {
    await db.upsert(f(1, '/dup.pdf'));
    await db.upsert(f(2, '/dup.pdf'));
    td.throwOn['editMessageCaption'] = TdException(400, 'Message not found');
    await vault.resolveConflictsNow();
    final ids = (await db.getAll()).map((e) => e.messageId).toList();
    expect(ids, isNot(contains(1)));
    expect(ids, contains(2));
  });

  Future<void> waitForRequest(String type, {int count = 1}) async {
    for (var i = 0; i < 200; i++) {
      if (td.sent.where((r) => r['@type'] == type).length >= count) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('Missing request $type');
  }

  test('folder export cancellation leaves unrelated downloads alone', () async {
    final dir = await Directory.systemTemp.createTemp('folder_cancel');
    addTearDown(() => dir.delete(recursive: true));
    await db.setSaveAsDirectory(dir.path);
    await db.upsert(f(5, '/folder/a.bin'));
    await db.upsert(f(6, '/folder/b.bin'));
    vault.queue.pauseKind(TransferKind.download);
    final (other, done) = vault.enqueueDownload(f(7, '/other.bin'));
    final controller = FolderExportController(vault.queue);
    final result = await exportVaultFolder(
      db: db, vault: vault, folderPrefix: '/folder/',
      controller: controller, onDownloading: (_, _) => controller.cancel(),
    );
    expect(result!.cancelled, 2);
    expect(result.failed, 0);
    expect(result.saved, 0);
    expect(other.canCancel, isTrue);
    vault.queue.cancel(other.id);
    await done;
    expect(td.sent, isEmpty);
    expect(dir.listSync(), isEmpty);
  });

  test('cancel during export does not try to save an incomplete file', () async {
    final dir = await Directory.systemTemp.createTemp('export_cancel');
    addTearDown(() => dir.delete(recursive: true));
    await db.setSaveAsDirectory(dir.path);
    await expectLater(
      exportVaultEntry(
        db: db, vault: vault, entry: f(5, '/test.bin'),
        onDownloading: (task, _) => vault.queue.cancel(task.id),
      ),
      throwsA(isA<TransferCancelledException>()),
    );
    expect(dir.listSync(), isEmpty);
  });

  test('immediate cancel before SQLite insert prevents a download', () async {
    final (task, done) = vault.enqueueDownload(f(5, '/a.bin'));
    vault.queue.cancel(task.id);
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.cancelled);
    expect(td.sent, isEmpty);
    expect(await db.transfersPending(), isEmpty);
  });

  test('a shared cover download survives file cancellation', () async {
    final dir = await Directory.systemTemp.createTemp('cover_cancel');
    addTearDown(() => dir.delete(recursive: true));
    final cache = CoverCacheService(td: td, cacheRootPath: dir.path);
    addTearDown(cache.dispose);
    final entry = f(5, '/a.jpg');
    await db.upsert(entry);
    td.responses['getMessage'] = List.generate(2, (_) => {
      'id': 5,
      'content': {
        '@type': 'messageDocument',
        'document': {'document': {'id': 50, 'size': 2}, 'file_name': 'a.jpg'},
      },
    });
    final cover = cache.getCoverPath(chatId: -100, messageId: 5);
    final (task, done) = vault.enqueueDownload(entry);
    await waitForRequest('downloadFile', count: 2);
    vault.queue.cancel(task.id);
    await done;
    final source = await File('${dir.path}/source.jpg').writeAsBytes([1, 2]);
    td.updateCtrl.add({
      '@type': 'updateFile',
      'file': {'id': 50, 'local': {'is_downloading_completed': true, 'path': source.path}},
    });
    expect(await cover, isNotNull);
    expect(td.sent.where((r) => r['@type'] == 'cancelDownloadFile'), isEmpty);
  });

  test('a confirmed send remains indexed if cancel races the last file update', () async {
    final dir = await Directory.systemTemp.createTemp('confirmed');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2]);
    td.responses['sendMessage'] = [
      {'id': 31, 'sending_state': {'@type': 'messageSendingStatePending'}},
    ];
    final (task, done) = vault.enqueueUpload(file, '/test.bin');
    await waitForRequest('sendMessage');
    td.updateCtrl.add({
      '@type': 'updateMessageSendSucceeded',
      'old_message_id': 31,
      'message': {'id': 44, 'chat_id': -100},
    });
    await Future<void>.delayed(Duration.zero);
    vault.queue.cancel(task.id);
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.done);
    expect((await db.getAll()).single.messageId, 44);
    expect(td.sent.where((r) => r['@type'] == 'deleteMessages'), isEmpty);
  });

  test('only the last user of a shared TDLib file stops its download', () async {
    vault.queue.maxConcurrent = 2;
    final entry = f(5, '/a.bin');
    await db.upsert(entry);
    td.responses['getMessage'] = List.generate(2, (_) => {
      'id': 5,
      'content': {
        '@type': 'messageDocument',
        'document': {'document': {'id': 50}},
      },
    });
    final (a, first) = vault.enqueueDownload(entry);
    final (b, second) = vault.enqueueDownload(entry);
    await waitForRequest('downloadFile', count: 2);
    vault.queue.cancel(a.id);
    await first;
    expect(b.status, TransferStatus.running);
    expect(td.sent.where((r) => r['@type'] == 'cancelDownloadFile'), isEmpty);
    vault.queue.cancel(b.id);
    await second;
    await waitForRequest('cancelDownloadFile');
    expect(td.sent.where((r) => r['@type'] == 'cancelDownloadFile'), hasLength(1));
  });

  test('cancel download stops TDLib and discards pending record', () async {
    final entry = f(5, '/a.bin');
    await db.upsert(entry);
    td.responses['getMessage'] = [
      {
        'id': 5,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 50}},
        },
      },
    ];
    final (task, done) = vault.enqueueDownload(entry);
    await waitForRequest('downloadFile');
    vault.queue.cancel(task.id);
    expect(task.status, TransferStatus.cancelled);
    await done.timeout(const Duration(seconds: 1));
    await waitForRequest('cancelDownloadFile');
    final req = td.sent.singleWhere((r) => r['@type'] == 'cancelDownloadFile');
    expect(req['file_id'], 50);
    expect(req['only_if_pending'], false);
    expect(td.updateCtrl.hasListener, isFalse);
    expect(await db.transfersPending(), isEmpty);
    expect(await vault.readLocalPath(5), isNull);
  });

  test('cancel upload withdraws only the pending send and preserves the source', () async {
    final dir = await Directory.systemTemp.createTemp('transfer_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2]);
    td.responses['sendMessage'] = [
      {'id': 31, 'sending_state': {'@type': 'messageSendingStatePending'}},
    ];
    final (task, done) = vault.enqueueUpload(file, '/test.bin');
    await waitForRequest('sendMessage');
    vault.queue.cancelKind(TransferKind.upload);
    expect(task.status, TransferStatus.cancelled);
    await done.timeout(const Duration(seconds: 1));
    await waitForRequest('deleteMessages');
    final req = td.sent.singleWhere((r) => r['@type'] == 'deleteMessages');
    expect(req['message_ids'], [31]);
    expect(req['chat_id'], -100);
    expect(td.updateCtrl.hasListener, isFalse);
    expect(await file.readAsBytes(), [1, 2]);
    expect(await db.transfersPending(), isEmpty);
  });

  test('legacy cancelled downloads never restore', () async {
    await db.upsert(f(5, '/a.bin'));
    final id = await db.transferAdd(kind: TransferKind.download, label: 'a', messageId: 5);
    await db.transferUpdate(id, status: 'cancelled');
    await vault.restorePendingTransfers(autoStart: false);
    expect(vault.queue.tasks, isEmpty);
    expect(await db.transfersPending(), isEmpty);
  });

  test('enqueueDownload skips downloadFile when getFile already complete', () async {
    final tmp = File('${Directory.systemTemp.path}/televault_cached_${DateTime.now().microsecondsSinceEpoch}.bin');
    await tmp.writeAsBytes([0x42]);
    final digest = sha256.convert([0x42]).toString();
    await db.upsert(f(5, '/cached.txt', sha256: digest));
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 5,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 50}},
        },
      },
    ];
    td.responses['getFile'] = [
      {
        '@type': 'file',
        'id': 50,
        'local': {'is_downloading_completed': true, 'path': tmp.path},
      },
    ];
    var handedOff = false;
    td.watchFullDownload(50, () => handedOff = true);
    final (_, done) = vault.enqueueDownload((await db.getAll()).single);
    await done;
    expect(handedOff, isTrue);
    expect(td.hasFullDownload(50), isFalse);
    expect(td.sent.where((r) => r['@type'] == 'downloadFile'), isEmpty);
    expect(await vault.readLocalPath(5), tmp.path);
    await tmp.delete();
  });

  test('restorePendingTransfers skips upload already on vault', () async {
    final tmp = File('${Directory.systemTemp.path}/televault_skip_${DateTime.now().microsecondsSinceEpoch}.bin');
    await tmp.writeAsBytes([1, 2, 3]);
    final digest = sha256.convert([1, 2, 3]).toString();
    await db.upsert(VaultEntry(messageId: 10, path: '/a.bin', size: 3, sha256: digest, mtime: DateTime.utc(2026)));
    await db.transferAdd(
      kind: TransferKind.upload,
      label: 'a.bin',
      localPath: tmp.path,
      destPath: '/a.bin',
      size: 3,
    );
    await vault.restorePendingTransfers(autoStart: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(vault.queue.tasks.where((t) => t.kind == TransferKind.upload), isEmpty);
    expect(await db.transfersPending(), isEmpty);
    await tmp.delete();
  });

  test('restorePendingTransfers re-enqueues queued upload when autoStart', () async {
    final tmp = File('${Directory.systemTemp.path}/televault_up_${DateTime.now().microsecondsSinceEpoch}.bin');
    await tmp.writeAsBytes([1, 2, 3]);
    await db.transferAdd(
      kind: TransferKind.upload,
      label: 'a.bin',
      localPath: tmp.path,
      destPath: '/a.bin',
      size: 3,
    );
    await vault.restorePendingTransfers(autoStart: true);
    expect(vault.queue.tasks.where((t) => t.kind == TransferKind.upload), isNotEmpty);
    await tmp.delete();
  });

  test('restorePendingTransfers skips download already cached locally', () async {
    final tmp = File('${Directory.systemTemp.path}/televault_dl_${DateTime.now().microsecondsSinceEpoch}.bin');
    await tmp.writeAsBytes([0x42]);
    final digest = sha256.convert([0x42]).toString();
    await db.upsert(VaultEntry(
      messageId: 11,
      path: '/cached.bin',
      size: 1,
      sha256: digest,
      mtime: DateTime.utc(2026),
      localPath: tmp.path,
    ));
    await db.transferAdd(
      kind: TransferKind.download,
      label: 'cached.bin',
      messageId: 11,
      size: 1,
    );
    await vault.restorePendingTransfers(autoStart: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(vault.queue.tasks.where((t) => t.kind == TransferKind.download), isEmpty);
    expect(await db.transfersPending(), isEmpty);
    await tmp.delete();
  });

  test('restorePendingTransfers leaves missing file as failed', () async {
    await db.transferAdd(
      kind: TransferKind.upload,
      label: 'gone.bin',
      localPath: '${Directory.systemTemp.path}/televault_missing_${DateTime.now().microsecondsSinceEpoch}.bin',
      destPath: '/gone.bin',
      size: 1,
    );
    await vault.restorePendingTransfers(autoStart: false);
    final t = vault.queue.tasks.single;
    expect(t.status, TransferStatus.failed);
  });

  test('trashFolder appends counter before trailing slash when destination already in trash', () async {
    await db.upsert(VaultEntry.dirMarker(messageId: 99, path: kTrashFolder));
    await db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/Rác/docs/'));
    await db.upsert(f(2, '/docs/a.txt'));

    await vault.trashFolder('/docs/');
    final moved = (await db.getAll()).singleWhere((e) => e.messageId == 2);
    expect(moved.path, '/Rác/docs (1)/a.txt');
  });

  test('moveFolder avoids implicit collision with nested files in destination', () async {
    await db.upsert(f(1, '/src/a.txt'));
    await db.upsert(f(2, '/dest/src/existing.txt'));

    await vault.moveFolder('/src/', '/dest/');
    final moved = (await db.getAll()).singleWhere((e) => e.messageId == 1);
    expect(moved.path, '/dest/src (1)/a.txt');
  });

  test('deleteFolderPermanently revokes shard messageIds for multi-part entries', () async {
    await db.upsert(VaultEntry(
      messageId: 10,
      path: '/Rác/movies/big.mkv',
      size: 300,
      sha256: 'abc',
      mtime: DateTime.utc(2026),
      parts: const [
        VaultFilePart(messageId: 10, offset: 0, size: 150),
        VaultFilePart(messageId: 11, offset: 150, size: 150),
      ],
    ));

    await vault.deleteFolderPermanently('/Rác/movies/');
    final deleteReqs = td.sent.where((r) => r['@type'] == 'deleteMessages').toList();
    expect(deleteReqs, hasLength(1));
    expect((deleteReqs.first['message_ids'] as List).toSet(), {10, 11});
    expect(await db.getAll(), isEmpty);
  });

  test('enqueueDownload reassembles Caption v2 multi-part files in offset order and verifies sha256', () async {
    final tmpDir = Directory.systemTemp.createTempSync('televault_parts_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final part0File = File('${tmpDir.path}/part0.bin')..writeAsBytesSync([1, 2, 3]);
    final part1File = File('${tmpDir.path}/part1.bin')..writeAsBytesSync([4, 5, 6]);
    final fullSha = sha256.convert([1, 2, 3, 4, 5, 6]).toString();

    await db.upsert(VaultEntry(
      messageId: 200,
      path: '/Videos/joined.bin',
      size: 6,
      sha256: fullSha,
      mtime: DateTime.utc(2026),
      parts: const [
        // Intentionally out of order to test sorting by offset
        VaultFilePart(messageId: 201, offset: 3, size: 3),
        VaultFilePart(messageId: 200, offset: 0, size: 3),
      ],
    ));

    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 200,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 500}},
        },
      },
      {
        '@type': 'message',
        'id': 201,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 501}},
        },
      },
    ];
    td.responses['getFile'] = [
      {
        '@type': 'file',
        'id': 500,
        'size': 3,
        'local': {'is_downloading_completed': true, 'path': part0File.path},
      },
      {
        '@type': 'file',
        'id': 501,
        'size': 3,
        'local': {'is_downloading_completed': true, 'path': part1File.path},
      },
    ];

    final (task, done) = vault.enqueueDownload((await db.getAll()).single);
    await done;

    expect(task.status, TransferStatus.done);
    final savedPath = await vault.readLocalPath(200);
    expect(savedPath, isNotNull);
    expect(savedPath, contains('televault_assembled_-100_200_joined.bin'));
    expect(File(savedPath!).readAsBytesSync(), [1, 2, 3, 4, 5, 6]);
  });

  test('multi-part download removes corrupt assembled file on sha256 mismatch', () async {
    final tmpDir = Directory.systemTemp.createTempSync('televault_parts_bad_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final part0File = File('${tmpDir.path}/part0.bin')..writeAsBytesSync([1, 2, 3]);
    final part1File = File('${tmpDir.path}/part1.bin')..writeAsBytesSync([4, 5, 6]);

    final singleTryVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero, maxAttempts: 1),
      chatId: -100,
    );

    await db.upsert(VaultEntry(
      messageId: 300,
      path: '/Videos/corrupt.bin',
      size: 6,
      sha256: 'wrong_sha_digest',
      mtime: DateTime.utc(2026),
      parts: const [
        VaultFilePart(messageId: 300, offset: 0, size: 3),
        VaultFilePart(messageId: 301, offset: 3, size: 3),
      ],
    ));

    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 300,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 600}},
        },
      },
      {
        '@type': 'message',
        'id': 301,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 601}},
        },
      },
    ];
    td.responses['getFile'] = [
      {
        '@type': 'file',
        'id': 600,
        'size': 3,
        'local': {'is_downloading_completed': true, 'path': part0File.path},
      },
      {
        '@type': 'file',
        'id': 601,
        'size': 3,
        'local': {'is_downloading_completed': true, 'path': part1File.path},
      },
    ];

    final published = File('${tmpDir.path}/televault_assembled_-100_300_corrupt.bin');
    await published.writeAsBytes([9, 8, 7]);
    final (task, done) = singleTryVault.enqueueDownload((await db.getAll()).single);
    await done;

    expect(task.status, TransferStatus.failed);
    expect(await singleTryVault.readLocalPath(300), isNull);
    final leftoverAssembled = tmpDir.listSync().where((e) => e.path.contains('televault_assembled_'));
    expect(leftoverAssembled.map((f) => f.path), [published.path]);
    expect(await published.readAsBytes(), [9, 8, 7]);
  });

  test('multiple VaultService instances sharing TransferQueue keep independent transfer persistence', () async {
    final sharedQueue = TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero);
    final db2Path = nextTestDbPath();
    final db2 = await IndexDb.open(databaseFactoryFfi, db2Path);
    addTearDown(() async {
      await db2.close();
      await deleteTestDb(db2Path);
    });

    final tmp = File('${Directory.systemTemp.path}/televault_iso_${DateTime.now().microsecondsSinceEpoch}.bin');
    await tmp.writeAsBytes([7, 8]);
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete();
    });
    final digest = sha256.convert([7, 8]).toString();

    final v1 = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: sharedQueue,
      chatId: -100,
    );
    // Constructing v2 later must not overwrite v1's callbacks
    final v2 = VaultService(
      td: td,
      db: db2,
      channel: ChannelService(td, db2),
      queue: sharedQueue,
      chatId: -200,
    );
    expect(v2.chatId, -200);

    await db.upsert(f(55, '/one.bin', sha256: digest));
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 55,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 550}},
        },
      },
    ];
    td.responses['getFile'] = [
      {
        '@type': 'file',
        'id': 550,
        'size': 2,
        'local': {'is_downloading_completed': true, 'path': tmp.path},
      },
    ];

    final (_, done) = v1.enqueueDownload((await db.getAll()).single);
    await done;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await db.transfersPending(), isEmpty);
  });

  test('enqueueUpload completes immediately when sendMessage returns already-sent message', () async {
    final dir = await Directory.systemTemp.createTemp('upload_already_sent');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2, 3]);
    td.responses['sendMessage'] = [
      {'id': 44, 'chat_id': -100},
    ];
    final (task, done) = vault.enqueueUpload(file, '/test.bin');
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.done);
    expect((await db.getAll()).single.messageId, 44);
  });

  test('enqueueUpload captures updateMessageSendSucceeded emitted synchronously during sendMessage', () async {
    final dir = await Directory.systemTemp.createTemp('upload_sync_event');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2, 3]);
    td.onSend = (req) async {
      if (req['@type'] == 'sendMessage') {
        td.updateCtrl.add({
          '@type': 'updateMessageSendSucceeded',
          'old_message_id': 31,
          'message': {'id': 45, 'chat_id': -100},
        });
        return {'id': 31, 'sending_state': {'@type': 'messageSendingStatePending'}};
      }
      return {'@type': 'ok'};
    };
    final (task, done) = vault.enqueueUpload(file, '/test.bin');
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.done);
    expect((await db.getAll()).single.messageId, 45);
  });

  test('enqueueUpload fails fast when sendMessage returns messageSendingStateFailed', () async {
    final dir = await Directory.systemTemp.createTemp('upload_sync_fail');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2, 3]);
    final singleTryVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, maxAttempts: 1, baseBackoff: Duration.zero),
      chatId: -100,
    );
    td.responses['sendMessage'] = [
      {
        'id': 31,
        'sending_state': {
          '@type': 'messageSendingStateFailed',
          'error_message': 'FILE_PARTS_INVALID',
        },
      },
    ];
    final (task, done) = singleTryVault.enqueueUpload(file, '/test.bin');
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.failed);
    expect(task.error.toString(), contains('FILE_PARTS_INVALID'));
    expect((await db.transfersPending()).single.status, 'failed');
  });

  test('enqueueUpload fails fast on stall timeout when no progress arrives', () async {
    final dir = await Directory.systemTemp.createTemp('upload_stall');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2, 3]);
    final stallVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, maxAttempts: 1, baseBackoff: Duration.zero),
      chatId: -100,
      transferStallTimeout: const Duration(milliseconds: 50),
    );
    td.responses['sendMessage'] = [
      {'id': 31, 'sending_state': {'@type': 'messageSendingStatePending'}},
    ];
    final (task, done) = stallVault.enqueueUpload(file, '/test.bin');
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.failed);
    expect(task.error, isA<TimeoutException>());
  });

  test('enqueueUpload ignores unrelated updateFile events when uploadFileId is null', () async {
    final dir = await Directory.systemTemp.createTemp('upload_null_fileid');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2, 3, 4]);
    td.responses['sendMessage'] = [
      {'id': 31, 'sending_state': {'@type': 'messageSendingStatePending'}},
    ];
    final (task, done) = vault.enqueueUpload(file, '/test.bin');
    final reported = <double>[];
    task.progress.listen(reported.add);
    await waitForRequest('sendMessage');
    td.updateCtrl.add({
      '@type': 'updateFile',
      'file': {'id': 999, 'size': 4, 'remote': {'uploaded_size': 2}},
    });
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(reported, isEmpty);
    td.updateCtrl.add({
      '@type': 'updateMessageSendSucceeded',
      'old_message_id': 31,
      'message': {'id': 46, 'chat_id': -100},
    });
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.done);
  });

  test('enqueueDownload completes immediately when downloadFile response is already completed and uses priority 16', () async {
    final tmp = File('${Directory.systemTemp.path}/televault_dl_imm_${DateTime.now().microsecondsSinceEpoch}.bin');
    await tmp.writeAsBytes([0x42]);
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete();
    });
    final digest = sha256.convert([0x42]).toString();
    await db.upsert(f(5, '/imm.bin', sha256: digest));
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 5,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 50}},
        },
      },
    ];
    td.responses['getFile'] = [
      {'@type': 'file', 'id': 50, 'size': 1, 'local': {'is_downloading_completed': false}},
    ];
    td.responses['downloadFile'] = [
      {'@type': 'file', 'id': 50, 'size': 1, 'local': {'is_downloading_completed': true, 'path': tmp.path}},
    ];
    final (task, done) = vault.enqueueDownload((await db.getAll()).single);
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.done);
    expect(await vault.readLocalPath(5), tmp.path);
    final dlReq = td.sent.singleWhere((r) => r['@type'] == 'downloadFile');
    expect(dlReq['priority'], 16);
  });

  test('stale inactive window update does not fail a full download', () async {
    final entry = f(5, '/video.mp4', sha256: '');
    await db.upsert(entry);
    td.responses['getMessage'] = [
      {'content': {'@type': 'messageDocument', 'document': {'document': {'id': 50}}}},
    ];
    td.responses['getFile'] = [
      {'local': {'is_downloading_active': true}},
      {'local': {'is_downloading_active': true}},
    ];
    final (task, done) = vault.enqueueDownload(entry);
    await waitForRequest('downloadFile');
    for (final active in [true, false]) {
      td.updateCtrl.add({'@type': 'updateFile', 'file': {
        'id': 50, 'local': {'is_downloading_active': active},
      }});
    }
    await waitForRequest('getFile', count: 2);
    td.updateCtrl.add({'@type': 'updateFile', 'file': {
      'id': 50, 'local': {'is_downloading_completed': true, 'path': dbPath},
    }});
    await done.timeout(const Duration(seconds: 1));
    expect(await vault.readLocalPath(5), dbPath);
    expect(task.status, isNot(TransferStatus.failed));
  });

  test('enqueueDownload fails fast when TDLib stops download without completing', () async {
    final entry = f(5, '/abort.bin');
    await db.upsert(entry);
    final singleTryVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, maxAttempts: 1, baseBackoff: Duration.zero),
      chatId: -100,
    );
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 5,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 50}},
        },
      },
    ];
    final (task, done) = singleTryVault.enqueueDownload(entry);
    await waitForRequest('downloadFile');
    td.updateCtrl.add({
      '@type': 'updateFile',
      'file': {'id': 50, 'size': 10, 'local': {'is_downloading_active': true, 'is_downloading_completed': false, 'downloaded_size': 2}},
    });
    td.updateCtrl.add({
      '@type': 'updateFile',
      'file': {'id': 50, 'size': 10, 'local': {'is_downloading_active': false, 'is_downloading_completed': false, 'downloaded_size': 2}},
    });
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.failed);
  });

  test('enqueueDownload fails fast on stall timeout', () async {
    final entry = f(5, '/stall.bin');
    await db.upsert(entry);
    final stallVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, maxAttempts: 1, baseBackoff: Duration.zero),
      chatId: -100,
      transferStallTimeout: const Duration(milliseconds: 50),
    );
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 5,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 50}},
        },
      },
    ];
    final (task, done) = stallVault.enqueueDownload(entry);
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.failed);
    expect(task.error, isA<TimeoutException>());
  });

  test('computeFileSha256 matches crypto sha256 for small and >= 1MB files', () async {
    final dir = await Directory.systemTemp.createTemp('sha256_isolate');
    addTearDown(() => dir.delete(recursive: true));

    final small = await File('${dir.path}/small.bin').writeAsBytes([1, 2, 3, 4, 5]);
    expect(await computeFileSha256(small.path), sha256.convert([1, 2, 3, 4, 5]).toString());

    final bigBytes = List<int>.generate(1024 * 1024 + 37, (i) => i & 0xff);
    final big = await File('${dir.path}/big.bin').writeAsBytes(bigBytes);
    expect(await computeFileSha256(big.path), sha256.convert(bigBytes).toString());
  });

  test('enqueueUpload with precomputedSha256 uses provided hash in caption and DB', () async {
    final dir = await Directory.systemTemp.createTemp('upload_precomputed_sha');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2, 3]);
    td.responses['sendMessage'] = [
      {'id': 77, 'chat_id': -100},
    ];
    final (task, done) = vault.enqueueUpload(
      file,
      '/test.bin',
      precomputedSha256: 'deadbeefprecomputed',
    );
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.done);
    final sent = td.sent.singleWhere((r) => r['@type'] == 'sendMessage');
    final caption = ((sent['input_message_content'] as Map)['caption'] as Map)['text'] as String;
    expect(caption, contains('"deadbeefprecomputed"'));
    expect((await db.getAll()).single.sha256, 'deadbeefprecomputed');
  });

  test('enqueueUpload captures updateMessageSendFailed emitted synchronously during sendMessage', () async {
    final dir = await Directory.systemTemp.createTemp('upload_sync_failed_evt');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/test.bin').writeAsBytes([1, 2, 3]);
    final singleTryVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, maxAttempts: 1, baseBackoff: Duration.zero),
      chatId: -100,
    );
    td.onSend = (req) async {
      if (req['@type'] == 'sendMessage') {
        td.updateCtrl.add({
          '@type': 'updateMessageSendFailed',
          'old_message_id': 31,
          'error_message': 'SYNC_SEND_FAILED',
        });
        return {'id': 31, 'sending_state': {'@type': 'messageSendingStatePending'}};
      }
      return {'@type': 'ok'};
    };
    final (task, done) = singleTryVault.enqueueUpload(file, '/test.bin');
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.failed);
    expect(task.error.toString(), contains('SYNC_SEND_FAILED'));
    expect((await db.transfersPending()).single.status, 'failed');
  });

  test('enqueueDownload fails fast when downloadFile returns can_be_downloaded false and cancels on stall', () async {
    final entry = f(5, '/undownloadable.bin');
    await db.upsert(entry);
    final singleTryVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, maxAttempts: 1, baseBackoff: Duration.zero),
      chatId: -100,
    );
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 5,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 50}},
        },
      },
    ];
    td.responses['downloadFile'] = [
      {'@type': 'file', 'id': 50, 'local': {'can_be_downloaded': false, 'is_downloading_completed': false}},
    ];
    final (task, done) = singleTryVault.enqueueDownload(entry);
    await done.timeout(const Duration(seconds: 1));
    expect(task.status, TransferStatus.failed);
    expect(td.sent.where((r) => r['@type'] == 'cancelDownloadFile'), hasLength(1));
  });

  test('computeFileSha256 handles empty files', () async {
    final dir = await Directory.systemTemp.createTemp('sha256_empty');
    addTearDown(() => dir.delete(recursive: true));
    final empty = await File('${dir.path}/empty.bin').writeAsBytes(const []);
    expect(await computeFileSha256(empty.path), sha256.convert(const []).toString());
  });

  test('enqueueUpload uses bot pool, rotates on FloodWait, and falls back to main account', () async {
    final dir = await Directory.systemTemp.createTemp('vault_bot_pool');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/doc.bin').writeAsBytes([1, 2, 3, 4]);

    final store = BotPoolStore(dir.path)..setEnabled(true);
    final b1 = store.addBot(token: '111111:TOKEN_ONE_1234567890123');
    final b2 = store.addBot(token: '222222:TOKEN_TWO_1234567890123');

    ScriptedTd makeBotTd({
      required String username,
      required bool floodOnSend,
    }) {
      final btd = ScriptedTd();
      btd.onSend = (req) async {
        switch (req['@type']) {
          case 'getAuthorizationState':
            return {'@type': 'authorizationStateWaitPhoneNumber'};
          case 'checkAuthenticationBotToken':
            btd.updateCtrl.add({
              '@type': 'updateAuthorizationState',
              'authorization_state': {'@type': 'authorizationStateReady'},
            });
            return {'@type': 'ok'};
          case 'getMe':
            return {
              '@type': 'user',
              'first_name': username,
              'usernames': {'editable_username': username},
            };
          case 'getChat':
            return {'@type': 'chat', 'id': -100};
          case 'sendMessage':
            if (floodOnSend) {
              throw TdException(429, 'Too Many Requests: retry after 20');
            }
            return {'id': 901, 'chat_id': -100};
          default:
            return {'@type': 'ok'};
        }
      };
      return btd;
    }

    final botTds = <String, ScriptedTd>{
      b1.id: makeBotTd(username: 'bot_flood', floodOnSend: true),
      b2.id: makeBotTd(username: 'bot_ok', floodOnSend: false),
    };
    final pool = BotUploadPool(
      store: store,
      rootDataDir: dir.path,
      getApiCredentials: () => (apiId: 1, apiHash: 'hash'),
      createClient: ({required botId, required tdDir, required filesDir}) async =>
          botTds[botId]!,
    );
    addTearDown(pool.dispose);
    await pool.syncClients();

    final botVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero),
      chatId: -100,
      botUploadPool: pool,
    );

    final (task, done) = botVault.enqueueUpload(file, '/doc.bin');
    await done.timeout(const Duration(seconds: 2));
    expect(task.status, TransferStatus.done);
    expect(task.uploaderType, 'bot');
    expect(task.uploaderLabel, '@bot_ok');
    expect(td.sent.where((r) => r['@type'] == 'sendMessage'), isEmpty);
    expect(
      pool.getSnapshot().bots.firstWhere((b) => b.id == b1.id).status,
      BotWorkerStatus.cooldown,
    );

    // Disable bot_ok so remaining bot is on cooldown -> falls back to main account.
    store.toggleBot(b2.id, false);
    await pool.syncClients();
    td.responses['sendMessage'] = [
      {'id': 902, 'chat_id': -100},
    ];
    final (fallbackTask, fallbackDone) = botVault.enqueueUpload(file, '/doc2.bin');
    await fallbackDone.timeout(const Duration(seconds: 2));
    expect(fallbackTask.status, TransferStatus.done);
    expect(fallbackTask.uploaderType, 'account');
    expect(fallbackTask.uploaderLabel, isNull);
    expect(td.sent.where((r) => r['@type'] == 'sendMessage'), hasLength(1));
  });

  test('enqueueUpload splits plain files larger than maxSinglePartBytes into parts and manifest', () async {
    final dir = await Directory.systemTemp.createTemp('vault_plain_split');
    addTearDown(() => dir.delete(recursive: true));
    final data = List<int>.generate(25, (i) => i);
    final file = await File('${dir.path}/big.mp4').writeAsBytes(data);

    var nextMsgId = 500;
    final captions = <String>[];
    td.onSend = (req) async {
      if (req['@type'] == 'sendMessage') {
        final content = req['input_message_content'] as Map<String, dynamic>;
        final doc = content['document'] as Map<String, dynamic>? ?? content;
        final cap = (content['caption'] ?? doc['caption']) as Map<String, dynamic>?;
        captions.add((cap?['text'] as String?) ?? '');
        return {'id': nextMsgId++, 'chat_id': -100};
      }
      return {'@type': 'ok'};
    };

    final (task, done) = vault.enqueueUpload(
      file,
      '/Videos/big.mp4',
      maxSinglePartBytes: 10,
    );
    await done.timeout(const Duration(seconds: 2));

    expect(task.status, TransferStatus.done);
    expect(captions, hasLength(4)); // 3 parts + 1 manifest
    final saved = (await db.getAll()).single;
    expect(saved.path, '/Videos/big.mp4');
    expect(saved.size, 25);
    expect(saved.parts, isNotNull);
    expect(saved.parts!.map((p) => (p.offset, p.size)).toList(), [
      (0, 10),
      (10, 10),
      (20, 5),
    ]);
  });

  test('FILE_PARTS_INVALID does not retry across other bots or record bot lastError', () async {
    final dir = await Directory.systemTemp.createTemp('vault_bot_file_parts');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/huge.mp4').writeAsBytes([1, 2, 3, 4]);

    final store = BotPoolStore(dir.path)..setEnabled(true);
    final b1 = store.addBot(token: '111111:TOKEN_ONE_1234567890123');
    final b2 = store.addBot(token: '222222:TOKEN_TWO_1234567890123');

    var b1Sends = 0;
    var b2Sends = 0;
    ScriptedTd makeBotTd({
      required String username,
      required void Function() onSendMessage,
    }) {
      final btd = ScriptedTd();
      btd.onSend = (req) async {
        switch (req['@type']) {
          case 'getAuthorizationState':
            return {'@type': 'authorizationStateWaitPhoneNumber'};
          case 'checkAuthenticationBotToken':
            btd.updateCtrl.add({
              '@type': 'updateAuthorizationState',
              'authorization_state': {'@type': 'authorizationStateReady'},
            });
            return {'@type': 'ok'};
          case 'getMe':
            return {
              '@type': 'user',
              'first_name': username,
              'usernames': {'editable_username': username},
            };
          case 'getChat':
            return {'@type': 'chat', 'id': -100};
          case 'sendMessage':
            onSendMessage();
            throw Exception('FILE_PARTS_INVALID');
          default:
            return {'@type': 'ok'};
        }
      };
      return btd;
    }

    final botTds = <String, ScriptedTd>{
      b1.id: makeBotTd(username: 'bot_one', onSendMessage: () => b1Sends++),
      b2.id: makeBotTd(username: 'bot_two', onSendMessage: () => b2Sends++),
    };
    final pool = BotUploadPool(
      store: store,
      rootDataDir: dir.path,
      getApiCredentials: () => (apiId: 1, apiHash: 'hash'),
      createClient: ({required botId, required tdDir, required filesDir}) async =>
          botTds[botId]!,
    );
    addTearDown(pool.dispose);
    await pool.syncClients();

    final botVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero),
      chatId: -100,
      botUploadPool: pool,
    );

    td.responses['sendMessage'] = [
      {'id': 950, 'chat_id': -100},
    ];
    final (task, done) = botVault.enqueueUpload(file, '/huge.mp4');
    await done.timeout(const Duration(seconds: 2));

    expect(task.status, TransferStatus.done);
    expect(b1Sends + b2Sends, 1);
    final bots = pool.getSnapshot().bots;
    expect(bots.every((b) => b.lastError == null), isTrue);
    expect(task.uploaderType, 'account');
  });

  test('enqueueUpload handles missing file cleanly and respects restartable false', () async {
    final missing = File('${Directory.systemTemp.path}/definitely_missing_${DateTime.now().microsecondsSinceEpoch}.mp4');
    final (task, done) = vault.enqueueUpload(
      missing,
      '/Videos/missing.mp4',
      restartable: false,
    );
    await done.timeout(const Duration(seconds: 2));

    expect(task.restartable, isFalse);
    expect(task.status, TransferStatus.failed);
    expect(task.canRetry, isFalse);
    expect(task.error, isA<FileSystemException>());
  });
}
