import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/caption_codec.dart';
import '../models/pending_transfer.dart';
import '../models/vault_entry.dart';
import 'crypto/tvenc_format.dart';
import 'file_intake.dart';
import 'index_db.dart';
import 'offline_thumbnail_service.dart';
import 'video_thumbnail_jpeg.dart';
import '../utils/file_viewer_kind.dart';
import 'telegram/bot_upload_pool.dart';
import 'telegram/channel_service.dart';
import 'telegram/td_api_builders.dart';
import 'telegram/td_client.dart';
import 'transfer_service.dart';
import 'vault_ops.dart';
import '../utils/bot_error_display.dart';
import '../utils/flood_wait.dart';
import '../utils/folder_tags.dart';
import '../utils/trash.dart';

const int _kIsolateSha256ThresholdBytes = 1024 * 1024;

class _SingleDigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

String _sha256FileSync(String path) {
  final sink = _SingleDigestSink();
  final input = sha256.startChunkedConversion(sink);
  final raf = File(path).openSync(mode: FileMode.read);
  try {
    final buffer = Uint8List(256 * 1024);
    while (true) {
      final read = raf.readIntoSync(buffer);
      if (read <= 0) break;
      input.add(Uint8List.sublistView(buffer, 0, read));
    }
  } finally {
    raf.closeSync();
  }
  input.close();
  return sink.value!.toString();
}

/// Computes the hex SHA-256 of [path], offloading files >= 1 MB to a worker
/// isolate with bounded 256 KB reads so the UI isolate stays responsive.
Future<String> computeFileSha256(String path) async {
  final file = File(path);
  final length = await file.length();
  if (length >= _kIsolateSha256ThresholdBytes) {
    return Isolate.run(() => _sha256FileSync(path));
  }
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}

enum FolderMoveReason { intoDescendant }

class FolderMoveException implements Exception {
  final FolderMoveReason reason;
  const FolderMoveException(this.reason);
}

class VaultService {
  static const int defaultMaxSinglePartBytes = 1900 * 1024 * 1024;

  final TdSender td;
  final IndexDb db;
  final ChannelService channel;
  final TransferQueue queue;
  final int chatId;
  final bool legacyTdApi;
  final Duration transferStallTimeout;
  final BotUploadPool? botUploadPool;
  final VideoFrameCapturer captureUploadFrame;
  int _taskSeq = 0;
  Future<void>? _conflictRun;

  VaultService({
    required this.td,
    required this.db,
    required this.channel,
    required this.queue,
    required this.chatId,
    this.legacyTdApi = true,
    this.transferStallTimeout = const Duration(minutes: 3),
    this.botUploadPool,
    this.captureUploadFrame = OfflineThumbnailService.captureVideoFrame,
  });

  TransferTask _attachTaskCallbacks(TransferTask task) {
    task.onStatusChange = _onTransferStatusChange;
    if (task.restartable) task.onRetry = () => retryTransfer(task);
    task.onResume = () => resumeTransfer(task);
    return task;
  }

  void _onTransferStatusChange(TransferTask task) {
    final finished = task.status == TransferStatus.done ||
        task.status == TransferStatus.cancelled ||
        (task.status == TransferStatus.failed && !task.canRetry);
    if (finished &&
        task.kind == TransferKind.upload &&
        task.localPath != null) {
      unawaited(cleanupStagedFile(task.localPath!));
    }
    final pid = task.persistId;
    if (pid == null) return;
    if (finished) {
      unawaited(db.transferRemove(pid));
      return;
    }
    switch (task.status) {
      case TransferStatus.failed:
        unawaited(db.transferUpdate(pid,
            status: task.status.name, error: task.error?.toString()));
      case TransferStatus.running:
        unawaited(db.transferUpdate(pid, status: 'running'));
      case TransferStatus.done:
      case TransferStatus.cancelled:
      case TransferStatus.queued:
      case TransferStatus.paused:
        break;
    }
  }

  Future<void> _editCaption(int messageId, String caption) async {
    await td.send({
      '@type': 'editMessageCaption',
      'chat_id': chatId,
      'message_id': messageId,
      'caption': {'@type': 'formattedText', 'text': caption},
    });
  }

  Future<void> _editMessageText(int messageId, String text) async {
    await td.send({
      '@type': 'editMessageText',
      'chat_id': chatId,
      'message_id': messageId,
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {'@type': 'formattedText', 'text': text},
      },
    });
  }

  Future<void> _syncEntryMetadata(VaultEntry entry) async {
    final payload = encodeCaption(entry);
    if (entry.isDir) {
      await _editMessageText(entry.messageId, payload);
    } else {
      await _editCaption(entry.messageId, payload);
    }
  }

  Future<void> renameFile(int messageId, String newPath) async {
    final entry = (await db.getAll()).firstWhere((e) => e.messageId == messageId);
    final updated = entry.copyWith(path: newPath);
    await _syncEntryMetadata(updated);
    await db.upsert(updated);
  }

  Future<void> ensureFolderMarker(String folderPath, List<String> tags) async {
    assert(folderPath.endsWith('/'));
    final normalized = normalizeFolderTags(tags);
    if (normalized.isEmpty) return;
    final existing =
        (await db.getAll()).where((e) => e.isDir && e.path == folderPath).firstOrNull;
    if (existing != null) return;
    final marker = VaultEntry.dirMarker(messageId: 0, path: folderPath, tags: normalized);
    await td.send({
      '@type': 'sendMessage',
      'chat_id': chatId,
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {'@type': 'formattedText', 'text': encodeCaption(marker)},
      },
    });
  }

  Future<void> setFolderTags(String folderPath, List<String> tags) async {
    assert(folderPath.endsWith('/'));
    final normalized = normalizeFolderTags(tags);
    await db.setFolderTags(folderPath, normalized);
    final marker = (await db.getAll()).where((e) => e.isDir && e.path == folderPath).firstOrNull;
    if (marker != null) {
      final updated = marker.copyWith(tags: normalized);
      await _syncEntryMetadata(updated);
      await db.upsert(updated);
    } else if (normalized.isNotEmpty) {
      await ensureFolderMarker(folderPath, normalized);
    }
  }

  Future<void> deleteEntries(List<int> messageIds) async {
    if (messageIds.isEmpty) return;
    final all = await db.getAll();
    final entryMap = {for (final e in all) e.messageId: e};
    final tgIds = <int>{};
    for (final id in messageIds) {
      tgIds.add(id);
      final e = entryMap[id];
      if (e?.parts != null) {
        for (final p in e!.parts!) {
          if (p.messageId > 0) tgIds.add(p.messageId);
        }
      }
    }
    await td.send({
      '@type': 'deleteMessages',
      'chat_id': chatId,
      'message_ids': tgIds.toList(),
      'revoke': true,
    });
    for (final id in messageIds) {
      await db.delete(id);
    }
  }

  Future<void> ensureTrashFolder() async {
    final all = await db.getAll();
    if (all.any((e) => e.isDir && e.path == kTrashFolder)) return;
    await createFolder(kTrashFolder);
  }

  Future<void> trashEntries(List<int> messageIds) async {
    if (messageIds.isEmpty) return;
    await ensureTrashFolder();
    final all = await db.getAll();
    final paths = all.map((e) => e.path).toList();
    for (final id in messageIds) {
      final entry = all.firstWhere((e) => e.messageId == id);
      if (isInTrash(entry.path)) continue;
      final dest = uniqueVaultPath(pathInTrash(entry.path), paths);
      paths.add(dest);
      await renameFile(id, dest);
    }
  }

  Future<void> trashFolder(String folder) async {
    assert(folder.endsWith('/'));
    if (isTrashFolder(folder) || isInTrash(folder)) {
      await deleteFolderPermanently(folder);
      return;
    }
    await ensureTrashFolder();
    final all = await db.getAll();
    final paths = all.map((e) => e.path).toList();
    final dest = uniqueVaultPath(pathInTrash(folder), paths);
    await renameFolder(folder, dest);
  }

  Future<void> deleteFolderPermanently(String folder) async {
    final all = await db.getAll();
    final byId = {for (final e in all) e.messageId: e};
    final steps = planFolderDelete(all, folder: folder);
    await _runJournaled([
      for (final s in steps)
        ('delete', {
          'messageId': s.messageId,
          'messageIds': <int>{
            s.messageId,
            ...?byId[s.messageId]?.parts?.where((p) => p.messageId > 0).map((p) => p.messageId),
          }.toList(),
        }),
    ]);
  }

  /// Permanently deletes all entries inside [kTrashFolder] and returns the
  /// number of entries removed.
  Future<int> emptyTrash() async {
    final all = await db.getAll();
    final steps = planFolderDelete(all, folder: kTrashFolder);
    if (steps.isEmpty) return 0;
    await deleteFolderPermanently(kTrashFolder);
    return steps.length;
  }

  Future<void> deleteFileOrTrash(VaultEntry entry) async {
    if (isInTrash(entry.path)) {
      await deleteEntries([entry.messageId]);
    } else {
      await trashEntries([entry.messageId]);
    }
  }

  Future<void> deleteFilesOrTrash(List<VaultEntry> entries) async {
    final files = entries.where((e) => !e.isDir).toList();
    if (files.isEmpty) return;
    if (files.every((e) => isInTrash(e.path))) {
      await deleteEntries(files.map((e) => e.messageId).toList());
      return;
    }
    await trashEntries(files.where((e) => !isInTrash(e.path)).map((e) => e.messageId).toList());
    final inTrash = files.where((e) => isInTrash(e.path)).map((e) => e.messageId).toList();
    if (inTrash.isNotEmpty) await deleteEntries(inTrash);
  }

  Future<void> restoreEntries(List<int> messageIds) async {
    if (messageIds.isEmpty) return;
    final all = await db.getAll();
    final paths = all.map((e) => e.path).toList();
    for (final id in messageIds) {
      final entry = all.firstWhere((e) => e.messageId == id);
      if (!isInTrash(entry.path) || entry.isDir) continue;
      final dest = uniqueVaultPath(pathFromTrash(entry.path), paths);
      paths.add(dest);
      await renameFile(id, dest);
    }
  }

  Future<void> restoreFolder(String folder) async {
    assert(folder.endsWith('/') && isInTrash(folder));
    final all = await db.getAll();
    final paths = all.map((e) => e.path).toList();
    final dest = uniqueVaultPath(pathFromTrash(folder), paths);
    await renameFolder(folder, dest);
  }

  Future<void> createFolder(String path) async {
    assert(path.endsWith('/'));
    final marker = VaultEntry.dirMarker(messageId: 0, path: path);
    await td.send({
      '@type': 'sendMessage',
      'chat_id': chatId,
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {'@type': 'formattedText', 'text': encodeCaption(marker)},
      },
    });
  }

  Future<VaultEntry?> checkDuplicate(String sha256) => db.findBySha(sha256);

  Future<void> _runJournaled(List<(String, Map<String, dynamic>)> steps) async {
    final ids = <int>[];
    for (final (op, args) in steps) {
      ids.add(await db.journalAdd(op, args));
    }
    for (var i = 0; i < steps.length; i++) {
      await _applyJournalStep(steps[i].$1, steps[i].$2);
      await db.journalRemove(ids[i]);
    }
  }

  Future<void> _applyJournalStep(String op, Map<String, dynamic> args) async {
    switch (op) {
      case 'editCaption':
        final messageId = args['messageId'] as int;
        final caption = args['caption'] as String;
        final decoded = decodeCaption(messageId, caption);
        if (decoded?.isDir == true) {
          await _editMessageText(messageId, caption);
        } else {
          await _editCaption(messageId, caption);
        }
        if (decoded != null) await db.upsert(decoded);
      case 'delete':
        final primaryId = args['messageId'] as int;
        final rawIds = args['messageIds'];
        final messageIds = rawIds is List
            ? rawIds.whereType<num>().map((e) => e.toInt()).toList()
            : <int>[primaryId];
        await td.send({
          '@type': 'deleteMessages',
          'chat_id': chatId,
          'message_ids': messageIds,
          'revoke': true,
        });
        await db.delete(primaryId);
    }
  }

  Future<void> resumePendingJournal() async {
    for (final item in await db.journalPending()) {
      try {
        await _applyJournalStep(item.op, item.args);
        await db.journalRemove(item.id);
      } on TdException catch (e) {
        if (e.code == 404 || e.code == 400) {
          await db.journalRemove(item.id);
        } else {
          rethrow;
        }
      }
    }
  }

  Future<void> resolveConflictsNow() {
    final active = _conflictRun;
    if (active != null) return active;
    final run = _resolveConflictsImpl();
    _conflictRun = run;
    return run.whenComplete(() {
      if (identical(_conflictRun, run)) _conflictRun = null;
    });
  }

  Future<void> _resolveConflictsImpl() async {
    final fixes = resolvePathConflicts(await db.getAll(), today: DateTime.now().toUtc());
    for (final fix in fixes) {
      try {
        await _editCaption(fix.entry.messageId, encodeCaption(fix.entry.copyWith(path: fix.newPath)));
        await db.upsert(fix.entry.copyWith(path: fix.newPath));
      } on TdException catch (e) {
        if (e.code == 404 || e.code == 400) {
          await db.delete(fix.entry.messageId);
        } else {
          rethrow;
        }
      }
    }
  }

  Future<void> renameFolder(String from, String to) async {
    final all = await db.getAll();
    final steps = planFolderRename(all, from: from, to: to);
    final byId = {for (final e in all) e.messageId: e};
    await db.renameFolderTagsPath(from, to);
    await _runJournaled([
      for (final s in steps)
        ('editCaption', {
          'messageId': s.messageId,
          'caption': encodeCaption(byId[s.messageId]!.copyWith(path: s.newPath)),
        })
    ]);
  }

  /// Di chuyển folder [folder] vào [destParent] (giữ tên folder).
  /// Throws [FolderMoveException] nếu đích nằm trong cây nguồn.
  Future<void> moveFolder(String folder, String destParent) async {
    assert(folder.endsWith('/') && destParent.endsWith('/'));
    final name = folder.substring(0, folder.length - 1).split('/').last;
    var to = '$destParent$name/';
    if (to == folder) return;
    if (to.startsWith(folder)) {
      throw FolderMoveException(FolderMoveReason.intoDescendant);
    }
    final all = await db.getAll();
    final paths = all.map((e) => e.path).toList();
    to = uniqueVaultPath(to, paths);
    await renameFolder(folder, to);
  }

  Future<void> deleteFolder(String folder) async {
    if (isTrashFolder(folder) || isInTrash(folder)) {
      await deleteFolderPermanently(folder);
    } else {
      await trashFolder(folder);
    }
  }

  Future<void> renameTag(String from, String to) async {
    final all = await db.getAll();
    final steps = planTagRename(all, from: from, to: to);
    final byId = {for (final e in all) e.messageId: e};
    await db.renameTagName(from, to);
    await _runJournaled([
      for (final s in steps)
        ('editCaption', {
          'messageId': s.messageId,
          'caption': encodeCaption(byId[s.messageId]!.copyWith(tags: s.newTags)),
        })
    ]);
  }

  Future<void> deleteTag(String tag) async {
    await db.deleteTagName(tag);
    final all = await db.getAll();
    final steps = planTagDelete(all, tag: tag);
    final byId = {for (final e in all) e.messageId: e};
    await _runJournaled([
      for (final s in steps)
        ('editCaption', {
          'messageId': s.messageId,
          'caption': encodeCaption(byId[s.messageId]!.copyWith(tags: s.newTags)),
        })
    ]);
  }

  Stream<List<int>> _readFile(File file, TransferTask? task) {
    return file.openRead().map((chunk) {
      task?.throwIfCancelled();
      return chunk;
    });
  }

  Future<String> _sha256Of(File file, [TransferTask? task]) async {
    task?.throwIfCancelled();
    final digest = await computeFileSha256(file.path);
    task?.throwIfCancelled();
    return digest;
  }

  Future<bool> _isUploadAlreadyOnVault(PendingTransfer p) async {
    final localPath = p.localPath;
    final destPath = p.destPath;
    if (localPath == null || destPath == null) return false;
    final local = File(localPath);
    if (!await local.exists()) return false;
    final entry = (await db.getAll()).where((e) => e.path == destPath && !isInTrash(e.path)).firstOrNull;
    if (entry == null) return false;
    final sha = await _sha256Of(local);
    final size = await local.length();
    return entry.sha256 == sha && entry.size == size;
  }

  Future<bool> _isDownloadAlreadyComplete(VaultEntry entry) async {
    final localPath = entry.localPath;
    if (localPath == null) return false;
    final local = File(localPath);
    if (!await local.exists()) return false;
    if (entry.sha256.isEmpty) return true;
    final actual = await _sha256Of(local);
    return actual == entry.sha256;
  }

  Future<void> _verifyLocalSha256(File file, String expected, TransferTask task) async {
    if (expected.isEmpty) return;
    final actual = await _sha256Of(file, task);
    if (actual != expected) {
      throw Exception('SHA256 không khớp — file có thể bị hỏng (mong đợi $expected, nhận $actual)');
    }
  }

  int _tdId(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? -1;
    return -1;
  }

  Future<String?> readLocalPath(int messageId) => db.getLocalPath(messageId);

  (TransferTask, Future<void>) enqueueUpload(
    File local,
    String destPath, {
    String? precomputedSha256,
    int maxSinglePartBytes = defaultMaxSinglePartBytes,
    bool restartable = true,
  }) {
    if (maxSinglePartBytes <= 0) {
      throw ArgumentError.value(
        maxSinglePartBytes,
        'maxSinglePartBytes',
        'Must be greater than 0',
      );
    }
    final label = destPath.substring(destPath.lastIndexOf('/') + 1);
    late final TransferTask task;
    task = _attachTaskCallbacks(TransferTask(
      id: 'up:${chatId}_${DateTime.now().microsecondsSinceEpoch}_${++_taskSeq}',
      kind: TransferKind.upload,
      label: label,
      restartable: restartable,
      localPath: local.path,
      destPath: destPath,
      run: (report) => _runUpload(
        task,
        local,
        destPath,
        report,
        precomputedSha256: precomputedSha256,
        maxSinglePartBytes: maxSinglePartBytes,
      ),
    ));
    final done = _enqueue(
      task,
      () async => await local.exists() ? await local.length() : 0,
    );
    return (task, done);
  }

  (TransferTask, Future<void>) enqueueEncryptedUpload(
    File localVideo,
    String destVirtualPath, {
    required Uint8List masterSecret,
    int maxSinglePartBytes = defaultMaxSinglePartBytes,
    int chunkPlaintextSize = TvencCipher.defaultChunkSize,
  }) {
    if (maxSinglePartBytes <= 0) {
      throw ArgumentError.value(
        maxSinglePartBytes,
        'maxSinglePartBytes',
        'Must be greater than 0',
      );
    }
    final normalized = _normalizeTvencDestPath(destVirtualPath);
    final label = normalized.origName;
    final masterCopy = Uint8List.fromList(masterSecret);
    late final TransferTask task;
    task = _attachTaskCallbacks(TransferTask(
      id: 'upenc:${chatId}_${DateTime.now().microsecondsSinceEpoch}_${++_taskSeq}',
      kind: TransferKind.upload,
      label: label,
      restartable: false,
      localPath: localVideo.path,
      destPath: normalized.vaultPath,
      run: (report) => _runEncryptedUpload(
        task,
        localVideo,
        normalized.vaultPath,
        origExt: normalized.origExt,
        origName: normalized.origName,
        masterSecretCopy: masterCopy,
        maxSinglePartBytes: maxSinglePartBytes,
        chunkPlaintextSize: chunkPlaintextSize,
        report: report,
      ),
    ));
    final done = _enqueue(task, localVideo.length).whenComplete(() {
      masterCopy.fillRange(0, masterCopy.length, 0);
    });
    return (task, done);
  }

  ({String vaultPath, String origExt, String origName}) _normalizeTvencDestPath(
    String destVirtualPath,
  ) {
    final normalized = destVirtualPath.replaceAll('\\', '/');
    final withoutSuffix = normalized.toLowerCase().endsWith('.tvenc')
        ? normalized.substring(0, normalized.length - '.tvenc'.length)
        : normalized;
    final origName = withoutSuffix.substring(withoutSuffix.lastIndexOf('/') + 1);
    final dot = origName.lastIndexOf('.');
    final origExt = (dot > 0 && dot < origName.length - 1)
        ? origName.substring(dot + 1).toLowerCase()
        : 'mp4';
    return (
      vaultPath: '$withoutSuffix.tvenc',
      origExt: origExt,
      origName: origName,
    );
  }

  static String _randomHex16() {
    final rng = Random.secure();
    final bytes = List<int>.generate(8, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _mimeTypeForExtension(String ext) => switch (ext.toLowerCase()) {
        'mp4' || 'm4v' => 'video/mp4',
        'mkv' => 'video/x-matroska',
        'mov' => 'video/quicktime',
        'webm' => 'video/webm',
        'avi' => 'video/x-msvideo',
        'mp3' => 'audio/mpeg',
        'm4a' => 'audio/mp4',
        'flac' => 'audio/flac',
        'ogg' => 'audio/ogg',
        _ => 'application/octet-stream',
      };

  Future<Directory> _resolveEncryptedStagingDir() async {
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(p.join(support.path, 'upload_staging'));
      dir.createSync(recursive: true);
      return dir;
    } catch (_) {
      final dir = Directory(
        p.join(Directory.systemTemp.path, 'televault_upload_staging'),
      );
      dir.createSync(recursive: true);
      return dir;
    }
  }

  Future<void> _stopTransfer(
    Map<String, dynamic> request, {
    TdSender? sender,
  }) async {
    try {
      await (sender ?? td).send(request);
    } catch (_) {
      // The transfer may already have completed or the client may be closed.
    }
  }

  static bool isTelegramFilePartsInvalidError(Object error) =>
      error.toString().toUpperCase().contains('FILE_PARTS_INVALID');

  Future<int> _sendDocumentWithBotPool({
    required TransferTask task,
    required File file,
    required String captionText,
    required int totalBytes,
    required ProgressReporter report,
    bool disableContentTypeDetection = true,
    bool isPart = false,
    ({String path, int width, int height})? thumbnail,
  }) async {
    final pool = botUploadPool;
    if (pool != null && pool.isEnabled) {
      final triedBots = <String>{};
      for (var botAttempt = 0; botAttempt < 5; botAttempt++) {
        task.throwIfCancelled();
        final lease = await task.waitFor(
          pool.acquireBot(chatId, excludeBotIds: triedBots),
        );
        if (lease == null) break;
        triedBots.add(lease.botId);
        final startedAt = DateTime.now();
        try {
          task.throwIfCancelled();
          task.uploaderLabel = lease.uploaderLabel;
          task.uploaderType = 'bot';
          queue.notifyTaskChanged(task);
          final messageId = await _sendAndAwaitDocument(
            sender: lease.client,
            task: task,
            file: file,
            thumbnail: thumbnail,
            captionText: captionText,
            totalBytes: totalBytes,
            report: report,
            disableContentTypeDetection: disableContentTypeDetection,
            isPart: isPart,
          );
          final elapsedSec =
              DateTime.now().difference(startedAt).inMicroseconds / 1e6;
          final safeElapsed = elapsedSec < 0.05 ? 0.05 : elapsedSec;
          lease.reportSuccess(
            bytes: totalBytes,
            speedBps: totalBytes / safeElapsed,
          );
          return messageId;
        } catch (e) {
          if (task.status == TransferStatus.cancelled ||
              e is TransferCancelledException) {
            rethrow;
          }
          final floodSec = parseFloodWaitSeconds(e);
          if (floodSec != null) {
            lease.reportFlood(floodSec);
          } else if (isTelegramFilePartsInvalidError(e)) {
            if (totalBytes == 0) rethrow;
            break;
          } else if (isBotAccessError(e)) {
            lease.reportInaccessible(chatId, e.toString());
          } else {
            lease.reportError(e.toString());
            debugPrint(
              '[VaultService] Bot ${lease.uploaderLabel} upload failed, '
              'falling back: ${e.runtimeType}',
            );
          }
        } finally {
          lease.release();
        }
      }
    }

    task.uploaderLabel = null;
    task.uploaderType = 'account';
    queue.notifyTaskChanged(task);
    return _sendAndAwaitDocument(
      sender: td,
      task: task,
      file: file,
      thumbnail: thumbnail,
      captionText: captionText,
      totalBytes: totalBytes,
      report: report,
      disableContentTypeDetection: disableContentTypeDetection,
      isPart: isPart,
    );
  }

  Future<int> _sendAndAwaitDocument({
    TdSender? sender,
    required TransferTask task,
    required File file,
    required String captionText,
    required int totalBytes,
    required ProgressReporter report,
    bool disableContentTypeDetection = true,
    bool isPart = false,
    ({String path, int width, int height})? thumbnail,
  }) async {
    final activeSender = sender ?? td;
    task.throwIfCancelled();
    int? tempId;
    int? messageId;
    final earlyUpdates = <Map<String, dynamic>>[];
    StreamSubscription<Map<String, dynamic>>? earlySub;
    var handedOff = false;
    try {
      // Subscribe before sendMessage so fast/synchronous TDLib updates are never missed.
      earlySub = activeSender.updates.listen(earlyUpdates.add);
      final sent = await activeSender.send({
        '@type': 'sendMessage',
        'chat_id': chatId,
        'input_message_content': inputMessageDocument(
          filePath: file.path,
          thumbnail: thumbnail,
          captionText: captionText,
          legacyApi: legacyTdApi,
          disableContentTypeDetection: disableContentTypeDetection,
        ),
      });
      tempId = _tdId(sent['id'] ?? (sent['message'] as Map?)?['id']);
      if (tempId < 0) {
        throw StateError('sendMessage không trả message id');
      }
      final message = (sent['message'] as Map<String, dynamic>?) ?? sent;
      final sendingState = message['sending_state'] as Map<String, dynamic>?;
      final sendingType = sendingState?['@type'] as String?;
      if (sendingType == null) {
        await earlySub.cancel();
        earlySub = null;
        if (!isPart) task.markCommitted();
        report(1, bytesDone: totalBytes, bytesTotal: totalBytes);
        return tempId;
      }
      if (sendingType == 'messageSendingStateFailed') {
        await earlySub.cancel();
        earlySub = null;
        throw Exception(
          sendingState?['error_message'] as String? ?? 'Gửi Telegram thất bại',
        );
      }

      channel.markUploadPending(tempId);
      final uploadFileId = channel.tdFileIdFromMessage(message);
      handedOff = true;
      messageId = await _awaitUploadComplete(
        tempId,
        report,
        sender: activeSender,
        task: task,
        isPart: isPart,
        pending: sendingType == 'messageSendingStatePending',
        totalBytes: totalBytes,
        uploadFileId: uploadFileId,
        initialUpdates: earlyUpdates,
        existingSub: earlySub,
      );
      return messageId;
    } finally {
      if (!handedOff) {
        await earlySub?.cancel();
      }
      channel.clearUploadPending(tempId, messageId);
    }
  }

  Future<void> _writeSliceToFile({
    required TransferTask task,
    required RandomAccessFile src,
    required int offset,
    required int length,
    required File dest,
  }) async {
    await src.setPosition(offset);
    final out = dest.openWrite();
    var remaining = length;
    const bufSize = 1024 * 1024;
    try {
      while (remaining > 0) {
        task.throwIfCancelled();
        final toRead = remaining < bufSize ? remaining : bufSize;
        final chunk = await src.read(toRead);
        if (chunk.isEmpty) break;
        out.add(chunk);
        remaining -= chunk.length;
      }
      await out.flush();
    } finally {
      await out.close();
    }
  }

  Future<void> _runEncryptedUpload(
    TransferTask task,
    File localVideo,
    String destVaultPath, {
    required String origExt,
    required String origName,
    required Uint8List masterSecretCopy,
    required int maxSinglePartBytes,
    required int chunkPlaintextSize,
    required ProgressReporter report,
  }) async {
    if (!await localVideo.exists()) {
      throw FileSystemException('File không tồn tại — thử chọn lại', localVideo.path);
    }
    final stagingDir = await _resolveEncryptedStagingDir();
    final token = _randomHex16();
    final stagingFile = File(p.join(stagingDir.path, 'payload_$token.tvenc'));
    final tempFiles = <File>[stagingFile];
    final encMeta = VaultEncryptionMeta(origExt: origExt);
    channel.markUploadPath(destVaultPath);
    try {
      task.throwIfCancelled();
      final attemptMasterCopy = Uint8List.fromList(masterSecretCopy);
      try {
        await TvencCipher.encryptFile(
          source: localVideo,
          dest: stagingFile,
          originChatId: chatId,
          masterSecret: attemptMasterCopy,
          meta: TvencEmbeddedMeta(
            originalName: origName,
            mimeType: _mimeTypeForExtension(origExt),
          ),
          chunkPlaintextSize: chunkPlaintextSize,
          onProgress: (processed, total) {
            task.throwIfCancelled();
            if (total > 0) {
              report(
                (processed / total).clamp(0, 1) * 0.25,
                bytesDone: processed,
                bytesTotal: total,
              );
            }
          },
        );
      } finally {
        attemptMasterCopy.fillRange(0, attemptMasterCopy.length, 0);
      }

      final encryptedSize = await stagingFile.length();
      final encryptedSha = await _sha256Of(stagingFile, task);
      int manifestMsgId;
      final VaultEntry entry;

      if (encryptedSize <= maxSinglePartBytes) {
        entry = VaultEntry(
          messageId: 0,
          path: destVaultPath,
          size: encryptedSize,
          sha256: encryptedSha,
          mtime: DateTime.now().toUtc(),
          enc: encMeta,
        );
        manifestMsgId = await _sendDocumentWithBotPool(
          task: task,
          file: stagingFile,
          captionText: encodeCaption(entry),
          totalBytes: encryptedSize,
          disableContentTypeDetection: true,
          report: (frac, {int? bytesDone, int? bytesTotal}) {
            report(
              0.25 + frac.clamp(0, 1) * 0.75,
              bytesDone: bytesDone,
              bytesTotal: bytesTotal,
            );
          },
        );
      } else {
        final parts = <VaultFilePart>[];
        final raf = await stagingFile.open(mode: FileMode.read);
        try {
          var offset = 0;
          var partIndex = 0;
          while (offset < encryptedSize) {
            final partSize = (encryptedSize - offset) > maxSinglePartBytes
                ? maxSinglePartBytes
                : (encryptedSize - offset);
            final shardToken = _randomHex16();
            final shardFile = File(
              p.join(stagingDir.path, 'payload_${shardToken}_p$partIndex.tvenc'),
            );
            tempFiles.add(shardFile);
            await _writeSliceToFile(
              task: task,
              src: raf,
              offset: offset,
              length: partSize,
              dest: shardFile,
            );
            final partOffset = offset;
            final shardMsgId = await _sendDocumentWithBotPool(
              task: task,
              isPart: true,
              file: shardFile,
              captionText: encodePartCaption(0, partIndex),
              totalBytes: partSize,
              disableContentTypeDetection: true,
              report: (frac, {int? bytesDone, int? bytesTotal}) {
                if (encryptedSize > 0) {
                  final overall =
                      (partOffset + (frac.clamp(0, 1) * partSize)).round();
                  report(
                    0.25 + (overall / encryptedSize).clamp(0, 1) * 0.70,
                    bytesDone: overall,
                    bytesTotal: encryptedSize,
                  );
                }
              },
            );
            parts.add(VaultFilePart(
              messageId: shardMsgId,
              offset: offset,
              size: partSize,
            ));
            if (await shardFile.exists()) {
              await shardFile.delete();
            }
            offset += partSize;
            partIndex++;
          }
        } finally {
          await raf.close();
        }

        final manifestPlaceholder = File(
          p.join(stagingDir.path, 'payload_${_randomHex16()}.tvenc'),
        );
        tempFiles.add(manifestPlaceholder);
        await manifestPlaceholder.writeAsBytes(const <int>[0]);
        entry = VaultEntry(
          messageId: 0,
          path: destVaultPath,
          size: encryptedSize,
          sha256: encryptedSha,
          mtime: DateTime.now().toUtc(),
          parts: parts,
          enc: encMeta,
        );
        manifestMsgId = await _sendDocumentWithBotPool(
          task: task,
          file: manifestPlaceholder,
          captionText: encodeCaption(entry),
          totalBytes: 1,
          disableContentTypeDetection: true,
          report: (frac, {int? bytesDone, int? bytesTotal}) {
            report(
              0.95 + frac.clamp(0, 1) * 0.05,
              bytesDone: encryptedSize,
              bytesTotal: encryptedSize,
            );
          },
        );
      }

      await db.upsert(entry.copyWith(messageId: manifestMsgId));
      channel.changes.add(null);
      report(1, bytesDone: encryptedSize, bytesTotal: encryptedSize);
    } finally {
      channel.clearUploadPath(destVaultPath);
      for (final f in tempFiles) {
        try {
          if (await f.exists()) {
            await f.delete();
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _runUpload(
    TransferTask task,
    File local,
    String destPath,
    ProgressReporter report, {
    String? precomputedSha256,
    int maxSinglePartBytes = defaultMaxSinglePartBytes,
  }) async {
    if (!await local.exists()) {
      throw FileSystemException('File không tồn tại — thử chọn lại', local.path);
    }
    final sha = (precomputedSha256 != null && precomputedSha256.isNotEmpty)
        ? precomputedSha256
        : await _sha256Of(local, task);
    final fileSize = await local.length();
    // Only ordinary uploads may expose a preview to Telegram. TVENC1 and
    // all encrypted parts use their own send path with no thumbnail.
    Directory? scratch;
    final tempFiles = <File>[];
    ({String path, int width, int height})? thumbnail;
    channel.markUploadPath(destPath);
    try {
      final baseName = destPath.substring(destPath.lastIndexOf('/') + 1);
      if (isStreamableVideo(baseName) &&
          !destPath.toLowerCase().endsWith('.tvenc') &&
          !local.path.toLowerCase().endsWith('.tvenc')) {
        try {
          final frame = await task.waitFor(captureUploadFrame(local.uri.toString())
              .timeout(const Duration(seconds: 12)));
          if (frame != null) {
            final jpeg = await compute(videoThumbnailJpeg, frame);
            if (jpeg != null) {
              scratch = await Directory.systemTemp.createTemp('tv_preview_');
              final path = p.join(scratch.path, 'thumb.jpg');
              await File(path).writeAsBytes(jpeg.bytes);
              thumbnail = (path: path, width: jpeg.width, height: jpeg.height);
            }
          }
        } on TransferCancelledException {
          rethrow;
        } catch (_) {
          // A failed frame extraction must not block the upload.
        }
      }
      task.throwIfCancelled();

      final int messageId;
      final VaultEntry entry;
      if (fileSize <= maxSinglePartBytes) {
        entry = VaultEntry(
          messageId: 0,
          path: destPath,
          size: fileSize,
          sha256: sha,
          mtime: DateTime.now().toUtc(),
        );
        messageId = await _sendDocumentWithBotPool(
          thumbnail: thumbnail,
          task: task,
          file: local,
          captionText: encodeCaption(entry),
          totalBytes: fileSize,
          report: report,
          disableContentTypeDetection: shouldDisableContentTypeDetection(local.path),
        );
      } else {
        final stagingDir = await _resolveEncryptedStagingDir();
        final parts = <VaultFilePart>[];
        final raf = await local.open(mode: FileMode.read);
        try {
          var offset = 0;
          var partIndex = 0;
          while (offset < fileSize) {
            final partSize = (fileSize - offset) > maxSinglePartBytes
                ? maxSinglePartBytes
                : (fileSize - offset);
            final shardToken = _randomHex16();
            final shardFile = File(
              p.join(stagingDir.path, 'payload_${shardToken}_p$partIndex.bin'),
            );
            tempFiles.add(shardFile);
            await _writeSliceToFile(
              task: task,
              src: raf,
              offset: offset,
              length: partSize,
              dest: shardFile,
            );
            final partOffset = offset;
            final shardMsgId = await _sendDocumentWithBotPool(
              task: task,
              isPart: true,
              file: shardFile,
              captionText: encodePartCaption(0, partIndex),
              totalBytes: partSize,
              disableContentTypeDetection: true,
              report: (frac, {int? bytesDone, int? bytesTotal}) {
                if (fileSize > 0) {
                  final overall =
                      (partOffset + (frac.clamp(0, 1) * partSize)).round();
                  report(
                    (overall / fileSize).clamp(0, 1) * 0.95,
                    bytesDone: overall,
                    bytesTotal: fileSize,
                  );
                }
              },
            );
            parts.add(VaultFilePart(
              messageId: shardMsgId,
              offset: offset,
              size: partSize,
            ));
            if (await shardFile.exists()) {
              await shardFile.delete();
            }
            offset += partSize;
            partIndex++;
          }
        } finally {
          await raf.close();
        }

        final manifestPlaceholder = File(
          p.join(stagingDir.path, 'payload_${_randomHex16()}_manifest.bin'),
        );
        tempFiles.add(manifestPlaceholder);
        await manifestPlaceholder.writeAsBytes(const <int>[0]);
        entry = VaultEntry(
          messageId: 0,
          path: destPath,
          size: fileSize,
          sha256: sha,
          mtime: DateTime.now().toUtc(),
          parts: parts,
        );
        messageId = await _sendDocumentWithBotPool(
          task: task,
          thumbnail: thumbnail,
          file: manifestPlaceholder,
          captionText: encodeCaption(entry),
          totalBytes: 1,
          disableContentTypeDetection: true,
          report: (frac, {int? bytesDone, int? bytesTotal}) {
            report(
              0.95 + frac.clamp(0, 1) * 0.05,
              bytesDone: fileSize,
              bytesTotal: fileSize,
            );
          },
        );
      }

      await db.upsert(entry.copyWith(messageId: messageId));
      channel.changes.add(null);
      if (fileSize > maxSinglePartBytes) {
        report(1, bytesDone: fileSize, bytesTotal: fileSize);
      }
    } finally {
      channel.clearUploadPath(destPath);
      for (final f in tempFiles) {
        try {
          if (await f.exists()) {
            await f.delete();
          }
        } catch (_) {}
      }
      if (scratch != null) {
        try {
          await scratch.delete(recursive: true);
        } on FileSystemException {
          // Best effort on cancellation while TDLib is still releasing files.
        }
      }
    }
  }

  Future<int> _awaitUploadComplete(
    int tempMessageId,
    ProgressReporter report, {
    TdSender? sender,
    required int totalBytes,
    required TransferTask task,
    required bool pending,
    required bool isPart,
    int? uploadFileId,
    List<Map<String, dynamic>> initialUpdates = const [],
    StreamSubscription<Map<String, dynamic>>? existingSub,
  }) async {
    final activeSender = sender ?? td;
    final completer = Completer<int>();
    var realMessageId = 0;
    var lastUploadedBytes = 0;
    Timer? stallTimer;

    void resetStallTimer() {
      stallTimer?.cancel();
      if (completer.isCompleted || transferStallTimeout <= Duration.zero) return;
      stallTimer = Timer(transferStallTimeout, () {
        if (!completer.isCompleted) {
          completer.completeError(
            TimeoutException('Upload stalled — không có tiến độ mới'),
          );
        }
      });
    }

    void handleUpdate(Map<String, dynamic> u) {
      if (completer.isCompleted) return;
      switch (u['@type']) {
        case 'updateFile':
          if (uploadFileId == null) break;
          final file = u['file'] as Map<String, dynamic>?;
          if (file == null || _tdId(file['id']) != uploadFileId) break;
          final remote = file['remote'] as Map<String, dynamic>? ?? const {};
          final size = (file['size'] as num?)?.toDouble() ?? totalBytes.toDouble();
          final up = (remote['uploaded_size'] as num?)?.toDouble() ?? 0;
          final upInt = up.round();
          if (upInt > lastUploadedBytes) {
            lastUploadedBytes = upInt;
            resetStallTimer();
          }
          if (size > 0) {
            report((up / size).clamp(0, 1), bytesDone: upInt, bytesTotal: size.round());
          }
        case 'updateMessageSendSucceeded':
          if (_tdId(u['old_message_id']) != tempMessageId || completer.isCompleted) break;
          final msg = u['message'] as Map<String, dynamic>? ?? const {};
          if (msg['chat_id'] != null && _tdId(msg['chat_id']) != chatId) break;
          realMessageId = _tdId(msg['id']);
          if (realMessageId <= 0 || task.status == TransferStatus.cancelled) break;
          // Delivery is authoritative even if the last updateFile is delayed.
          if (!isPart) task.markCommitted();
          report(1, bytesDone: totalBytes, bytesTotal: totalBytes);
          completer.complete(realMessageId);
        case 'updateMessageSendFailed':
          if (_tdId(u['old_message_id']) == tempMessageId) {
            if (!completer.isCompleted) {
              final err = u['error'] as Map<String, dynamic>?;
              completer.completeError(Exception(
                err?['message'] as String? ?? u['error_message'] as String? ?? 'Gửi Telegram thất bại',
              ));
            }
          }
      }
    }

    late final StreamSubscription<Map<String, dynamic>> sub;
    if (existingSub != null) {
      sub = existingSub;
      sub.onData(handleUpdate);
    } else {
      sub = activeSender.updates.listen(handleUpdate);
    }
    resetStallTimer();
    for (final u in initialUpdates) {
      handleUpdate(u);
      if (completer.isCompleted) break;
    }

    try {
      return await task.waitFor(completer.future).timeout(
        const Duration(minutes: 30),
        onTimeout: () => throw TimeoutException('Upload timeout — kiểm tra kết nối mạng'),
      );
    } finally {
      stallTimer?.cancel();
      await sub.cancel();
      // sendMessage owns this upload. Only withdraw its temporary pending ID.
      if (task.status == TransferStatus.cancelled && pending &&
          realMessageId == 0 && tempMessageId > 0) {
        await _stopTransfer(
          {
            '@type': 'deleteMessages',
            'chat_id': chatId,
            'message_ids': [tempMessageId],
            'revoke': true,
          },
          sender: activeSender,
        );
      }
    }
  }

  (TransferTask, Future<void>) enqueueDownload(VaultEntry entry) {
    late final TransferTask task;
    task = _attachTaskCallbacks(TransferTask(
      id: 'down:${chatId}_${entry.messageId}_${++_taskSeq}',
      kind: TransferKind.download,
      label: entry.name,
      messageId: entry.messageId,
      totalBytes: entry.size,
      run: (report) => _runDownload(task, entry, report),
    ));
    final done = _enqueue(task, () => entry.size);
    return (task, done);
  }

  Future<({String path, int totalBytes})> _downloadMessageFile(
    int messageId, {
    required TransferTask task,
    required int fallbackSize,
    bool recordTdFileId = false,
    void Function(int bytesDone, int bytesTotal)? onProgress,
  }) async {
    task.throwIfCancelled();
    final msg = await td.send({'@type': 'getMessage', 'chat_id': chatId, 'message_id': messageId});
    task.throwIfCancelled();
    final fileId = channel.tdFileIdFromMessage(msg);
    if (fileId == null) throw Exception('message has no document');
    if (recordTdFileId) await db.setTdFileId(messageId, fileId);

    td.acquireDownload(fileId);
    var completed = false;
    var started = false;
    try {
      final result = await _downloadClaimedFile(fileId, task, fallbackSize, onProgress, () => started = true);
      completed = true;
      return result;
    } finally {
      if (td.releaseDownload(fileId) && started && !completed) {
        await _stopTransfer({
          '@type': 'cancelDownloadFile', 'file_id': fileId, 'only_if_pending': false,
        });
      }
    }
  }

  Future<({String path, int totalBytes})> _downloadClaimedFile(
    int fileId, TransferTask task, int fallbackSize,
    void Function(int, int)? onProgress, VoidCallback onStart,
  ) async {
    final fileInfo = await td.send({'@type': 'getFile', 'file_id': fileId});
    final cached = fileInfo['local'] as Map<String, dynamic>? ?? const {};
    final totalBytes = (fileInfo['size'] as num?)?.toInt() ?? fallbackSize;
    if (cached['is_downloading_completed'] == true) {
      final path = cached['path'] as String?;
      if (path != null && path.isNotEmpty && await File(path).exists()) {
        onProgress?.call(totalBytes, totalBytes);
        return (path: path, totalBytes: totalBytes);
      }
    }

    task.throwIfCancelled();
    final completer = Completer<String>();
    var sawActive = false;
    var lastGot = 0;
    Timer? stallTimer;

    void resetStallTimer() {
      stallTimer?.cancel();
      if (completer.isCompleted || transferStallTimeout <= Duration.zero) return;
      stallTimer = Timer(transferStallTimeout, () {
        if (!completer.isCompleted) {
          completer.completeError(
            TimeoutException('Download stalled — không có tiến độ mới'),
          );
        }
      });
    }

    // An inactive update can belong to a previous playback window. Check
    // the current TDLib state before failing the replacement full transfer.
    var revision = 0;
    Future<void> confirmStopped(int observed) async {
      try {
        final current = await td.send({'@type': 'getFile', 'file_id': fileId});
        if (completer.isCompleted || observed != revision) return;
        final local = current['local'] as Map?;
        if (local?['is_downloading_active'] == true) return;
        final path = local?['path'] as String?;
        if (local?['is_downloading_completed'] == true && path != null && path.isNotEmpty) {
          completer.complete(path);
          return;
        }
      } catch (_) {
        // The interrupted transfer can be retried by the queue.
      }
      if (!completer.isCompleted && observed == revision) {
        completer.completeError(Exception('Tải xuống bị gián đoạn bởi TDLib'));
      }
    }

    final sub = td.updates.listen((u) {
      if (u['@type'] != 'updateFile' || completer.isCompleted) return;
      final file = u['file'] as Map<String, dynamic>?;
      if (file == null || _tdId(file['id']) != fileId) return;
      revision++;
      final local = file['local'] as Map<String, dynamic>? ?? const {};
      final size = (file['size'] as num?)?.toInt() ?? totalBytes;
      final got = (local['downloaded_size'] as num?)?.toInt() ?? 0;
      if (got > lastGot) {
        lastGot = got;
        resetStallTimer();
      }
      if (size > 0) {
        onProgress?.call(got, size);
      }
      if (local['is_downloading_completed'] == true) {
        final path = local['path'] as String?;
        if (path != null && path.isNotEmpty) {
          completer.complete(path);
        }
      } else if (local['is_downloading_active'] == true) {
        sawActive = true;
      } else if (local['is_downloading_active'] == false &&
          (sawActive || local['can_be_downloaded'] == false)) {
        unawaited(confirmStopped(revision));
      }
    });
    onStart();
    var awaitedCompleter = false;
    try {
      final dlResp = await task.waitFor(td.send({
        '@type': 'downloadFile', 'file_id': fileId, 'priority': 16, 'synchronous': false,
        'offset': 0, 'limit': 0,
      }));
      final dlLocal = dlResp['local'] as Map<String, dynamic>?;
      if (dlLocal?['is_downloading_completed'] == true) {
        final immediatePath = dlLocal?['path'] as String?;
        if (immediatePath != null &&
            immediatePath.isNotEmpty &&
            await File(immediatePath).exists()) {
          if (!completer.isCompleted) completer.complete(immediatePath);
          onProgress?.call(totalBytes, totalBytes);
          return (path: immediatePath, totalBytes: totalBytes);
        }
      }
      if (dlLocal?['can_be_downloaded'] == false) {
        throw Exception('Tải xuống bị gián đoạn bởi TDLib');
      }
      if (dlLocal?['is_downloading_active'] == true) {
        sawActive = true;
      }
      final dlGot = (dlLocal?['downloaded_size'] as num?)?.toInt() ?? 0;
      if (dlGot > lastGot) {
        lastGot = dlGot;
      }
      resetStallTimer();
      awaitedCompleter = true;
      final path = await task.waitFor(completer.future).timeout(
        const Duration(minutes: 30),
        onTimeout: () => throw TimeoutException('Download timeout'),
      );
      return (path: path, totalBytes: totalBytes);
    } finally {
      if (!awaitedCompleter) {
        completer.future.ignore();
      }
      stallTimer?.cancel();
      await sub.cancel();
    }
  }

  Future<void> _runDownload(
    TransferTask task, VaultEntry entry, ProgressReporter report,
  ) async {
    final parts = entry.parts;
    if (parts == null || parts.isEmpty) {
      final result = await _downloadMessageFile(
        entry.messageId,
        task: task,
        fallbackSize: entry.size,
        recordTdFileId: true,
        onProgress: (got, size) {
          if (size > 0) {
            report((got / size).clamp(0, 1), bytesDone: got, bytesTotal: size);
          }
        },
      );
      await _verifyLocalSha256(File(result.path), entry.sha256, task);
      task.markCommitted();
      await db.setLocalPath(entry.messageId, result.path);
      report(1, bytesDone: result.totalBytes, bytesTotal: result.totalBytes);
      return;
    }

    final sortedParts = [...parts]..sort((a, b) => a.offset.compareTo(b.offset));
    final totalBytes = entry.size > 0
        ? entry.size
        : sortedParts.fold<int>(0, (sum, part) => sum + part.size);
    final partPaths = <String>[];
    var completedBytes = 0;

    for (var i = 0; i < sortedParts.length; i++) {
      final part = sortedParts[i];
      final res = await _downloadMessageFile(
        part.messageId,
        task: task,
        fallbackSize: part.size,
        recordTdFileId: i == 0,
        onProgress: (got, partSize) {
          if (totalBytes > 0) {
            final overall = (completedBytes + got).clamp(0, totalBytes);
            report((overall / totalBytes).clamp(0, 1), bytesDone: overall, bytesTotal: totalBytes);
          }
        },
      );
      partPaths.add(res.path);
      completedBytes += part.size > 0 ? part.size : res.totalBytes;
    }

    final safeName = entry.name.replaceAll(RegExp(r'[^\w.\- ]'), '_');
    final assembled = File(
      p.join(p.dirname(partPaths.first), 'televault_assembled_${chatId}_${entry.messageId}_$safeName'),
    );
    // A concurrent download may already own the published cache path.
    final partial = File('${assembled.path}.${_randomHex16()}.part');
    try {
      final sink = partial.openWrite();
      try {
        for (final partPath in partPaths) {
          await sink.addStream(_readFile(File(partPath), task));
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      await _verifyLocalSha256(partial, entry.sha256, task);
      task.markCommitted();
      await partial.rename(assembled.path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }

    await db.setLocalPath(entry.messageId, assembled.path);
    report(1, bytesDone: totalBytes, bytesTotal: totalBytes);
  }

  Future<void> _enqueue(TransferTask task, FutureOr<int> Function() sizeOf) {
    return queue.add(task, prepare: () async {
      final size = await sizeOf();
      task.throwIfCancelled();
      task.totalBytes = size;
      // The in-memory key is wiped on completion and cannot survive a restart.
      if (!task.restartable) return;
      final id = await db.transferAdd(
        kind: task.kind,
        label: task.label,
        localPath: task.localPath,
        destPath: task.destPath,
        messageId: task.messageId,
        size: size,
      );
      if (task.status == TransferStatus.cancelled) {
        await db.transferRemove(id);
      } else {
        task.persistId = id;
      }
    });
  }

  Future<void> restorePendingTransfers({required bool autoStart}) async {
    final pending = await db.transfersPending();
    for (final p in pending) {
      if (p.status == 'cancelled') {
        await db.transferRemove(p.id);
        continue;
      }
      if (p.status == 'running') await db.transferUpdate(p.id, status: 'queued');

      if (p.kind == TransferKind.upload) {
        final localPath = p.localPath;
        final destPath = p.destPath;
        if (localPath == null || destPath == null) {
          await db.transferRemove(p.id);
          continue;
        }
        // Legacy rows may describe a plaintext source awaiting encryption.
        if (destPath.toLowerCase().endsWith('.tvenc') &&
            !localPath.toLowerCase().endsWith('.tvenc')) {
          await db.transferRemove(p.id);
          await cleanupStagedFile(localPath);
          continue;
        }
        final local = File(localPath);
        if (!await local.exists()) {
          await db.transferUpdate(p.id, status: 'failed', error: 'File không tồn tại — thử chọn lại');
          queue.restorePaused(_taskFromPending(p, status: TransferStatus.failed));
          continue;
        }
        if (await _isUploadAlreadyOnVault(p)) {
          await db.transferRemove(p.id);
          continue;
        }
        final task = _taskFromPending(p,
            status: p.status == 'failed' ? TransferStatus.failed : TransferStatus.paused);
        queue.restorePaused(task);
        if (autoStart && p.status != 'failed') {
          await db.transferUpdate(p.id, status: 'queued');
          await queue.startTask(task);
        }
        continue;
      }

      if (p.kind == TransferKind.download && p.messageId != null) {
        final entry = (await db.getAll()).where((e) => e.messageId == p.messageId).firstOrNull;
        if (entry == null) {
          await db.transferRemove(p.id);
          continue;
        }
        if (await _isDownloadAlreadyComplete(entry)) {
          await db.transferRemove(p.id);
          continue;
        }
        final task = _taskFromPending(p,
            status: p.status == 'failed' ? TransferStatus.failed : TransferStatus.paused,
            entry: entry);
        queue.restorePaused(task);
        if (autoStart && p.status != 'failed') {
          await db.transferUpdate(p.id, status: 'queued');
          await queue.startTask(task);
        }
      }
    }
    final needsPanel = queue.tasks.any((t) =>
        t.status == TransferStatus.queued ||
        t.status == TransferStatus.running ||
        t.status == TransferStatus.paused ||
        t.status == TransferStatus.failed);
    if (!needsPanel) queue.clearFinished();
  }

  TransferTask _taskFromPending(
    PendingTransfer p, {
    required TransferStatus status,
    VaultEntry? entry,
  }) {
    final task = _attachTaskCallbacks(TransferTask(
      id: p.kind == TransferKind.upload
          ? 'up:${chatId}_${p.id}'
          : 'down:${chatId}_${p.messageId}_${++_taskSeq}',
      kind: p.kind,
      label: p.label,
      localPath: p.localPath,
      destPath: p.destPath,
      messageId: p.messageId,
      totalBytes: p.size,
      persistId: p.id,
      run: (_) async {},
    ));
    task.status = status;
    if (p.error != null) task.error = p.error;
    if (p.kind == TransferKind.upload && p.localPath != null && p.destPath != null) {
      final local = File(p.localPath!);
      final dest = p.destPath!;
      task.run = (report) => _runUpload(task, local, dest, report);
    } else if (entry != null) {
      task.run = (report) => _runDownload(task, entry, report);
    }
    return task;
  }

  void retryTransfer(TransferTask task) {
    if (!task.canRetry) return;
    queue.removeTask(task.id);
    if (task.persistId != null) unawaited(db.transferRemove(task.persistId!));

    if (task.kind == TransferKind.upload &&
        task.localPath != null &&
        task.destPath != null) {
      enqueueUpload(File(task.localPath!), task.destPath!);
      return;
    }
    if (task.kind == TransferKind.download && task.messageId != null) {
      db.getAll().then((all) {
        final entry = all.where((e) => e.messageId == task.messageId).firstOrNull;
        if (entry != null) enqueueDownload(entry);
      });
    }
  }

  void resumeTransfer(TransferTask task) {
    if (task.persistId != null) {
      unawaited(db.transferUpdate(task.persistId!, status: 'queued'));
    }
    unawaited(queue.startTask(task));
  }
}
