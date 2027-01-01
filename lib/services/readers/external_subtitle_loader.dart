import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../utils/video_subtitle_discovery.dart';
import '../crypto/tvenc_format.dart';
import '../crypto/tvenc_key_service.dart';
import '../offline_download_service.dart';
import '../telegram/td_client.dart';
import '../vault_service.dart';

/// Resolves an [ExternalSubtitleCandidate] into a readable local file path.
///
/// Resolution priority:
/// 1. `candidate.localPath` (if it exists on disk)
/// 2. Durable offline copy from [OfflineDownloadService]
/// 3. Cached TDLib path from [VaultService.readLocalPath]
/// 4. Silent single-part TDLib download (bounded by [maxSubtitleBytes])
///
/// Encrypted `.tvenc` subtitles are decrypted non-interactively using
/// [TvencKeyService.tryResolveFileKeyForHeader] into a temporary file whose
/// extension matches `candidate.extension`, and all temp files are deleted on
/// [dispose].
class ExternalSubtitleLoader {
  ExternalSubtitleLoader({
    required this.chatId,
    this.vault,
    this.offlineService,
    this.tvencKeyService,
    Directory? tempDir,
    this.maxSubtitleBytes = 25 * 1024 * 1024,
    this.downloadTimeout = const Duration(seconds: 20),
  }) : _tempDir = tempDir;

  final int chatId;
  final VaultService? vault;
  final OfflineDownloadService? offlineService;
  final TvencKeyService? tvencKeyService;
  final Directory? _tempDir;
  final int maxSubtitleBytes;
  final Duration downloadTimeout;

  final List<File> _tempFiles = <File>[];
  final Map<String, String> _resolvedCache = <String, String>{};
  int _tempSeq = 0;
  bool _disposed = false;

  Future<String?> resolveToLocalFile(ExternalSubtitleCandidate candidate) async {
    if (_disposed) return null;

    final cached = _resolvedCache[candidate.id];
    if (cached != null && File(cached).existsSync()) {
      return cached;
    }

    String? sourcePath;

    final candidatePath = candidate.localPath;
    if (candidatePath != null &&
        candidatePath.isNotEmpty &&
        File(candidatePath).existsSync()) {
      sourcePath = candidatePath;
    }

    if (sourcePath == null &&
        offlineService != null &&
        candidate.messageId > 0) {
      try {
        final offlinePath = await offlineService!.resolveExistingOfflinePath(
          chatId,
          candidate.messageId,
        );
        if (offlinePath != null && File(offlinePath).existsSync()) {
          sourcePath = offlinePath;
        }
      } catch (e) {
        debugPrint('[ExternalSub] offline lookup failed: $e');
      }
    }

    if (sourcePath == null && vault != null && candidate.messageId > 0) {
      try {
        final cachedPath = await vault!.readLocalPath(candidate.messageId);
        if (cachedPath != null && File(cachedPath).existsSync()) {
          sourcePath = cachedPath;
        }
      } catch (e) {
        debugPrint('[ExternalSub] cache lookup failed: $e');
      }
    }

    if (_disposed) return null;

    if (sourcePath == null &&
        vault != null &&
        candidate.entry != null &&
        candidate.messageId > 0) {
      sourcePath = await _downloadSilently(candidate);
    }

    if (_disposed ||
        sourcePath == null ||
        sourcePath.isEmpty ||
        !File(sourcePath).existsSync()) {
      return null;
    }

    if (candidate.isEncrypted) {
      final decrypted = await _decryptToTemp(candidate, sourcePath);
      if (decrypted != null) {
        _resolvedCache[candidate.id] = decrypted;
      }
      return decrypted;
    }

    _resolvedCache[candidate.id] = sourcePath;
    return sourcePath;
  }

  Future<String?> _downloadSilently(ExternalSubtitleCandidate candidate) async {
    final v = vault;
    final entry = candidate.entry;
    if (v == null || entry == null) return null;
    if (entry.size > maxSubtitleBytes) return null;
    if (entry.parts != null && entry.parts!.length > 1) return null;

    int? fileId;
    var acquired = false;
    var completed = false;
    String? resultPath;
    try {
      final msg = await v.td
          .send({
            '@type': 'getMessage',
            'chat_id': v.chatId,
            'message_id': candidate.messageId,
          })
          .timeout(downloadTimeout);
      fileId = v.channel.tdFileIdFromMessage(msg);
      if (fileId == null || _disposed) return null;

      v.td.acquireDownload(fileId);
      acquired = true;
      final dl = await v.td
          .send({
            '@type': 'downloadFile',
            'file_id': fileId,
            'priority': 24,
            'synchronous': true,
          })
          .timeout(downloadTimeout);

      final local = dl['local'] as Map<String, dynamic>? ?? const {};
      if (local['is_downloading_completed'] == true) {
        resultPath = local['path'] as String?;
      } else {
        resultPath = await _waitForDownload(v, fileId);
      }
      completed = resultPath != null && resultPath.isNotEmpty;
    } catch (e) {
      debugPrint('[ExternalSub] download failed for ${candidate.displayName}: $e');
    } finally {
      if (acquired && fileId != null) {
        final shouldCancel = v.td.releaseDownload(fileId) && !completed;
        if (shouldCancel) {
          unawaited(_cancelBestEffort(v, fileId));
        }
      }
    }

    if (_disposed ||
        resultPath == null ||
        resultPath.isEmpty ||
        !File(resultPath).existsSync()) {
      return null;
    }

    try {
      await v.db.setLocalPath(candidate.messageId, resultPath);
    } catch (_) {
      // Best-effort cache index update.
    }
    return resultPath;
  }

  Future<String?> _waitForDownload(VaultService v, int fileId) async {
    final completer = Completer<String?>();
    final sub = v.td.updates.listen((event) {
      if (event['@type'] != 'updateFile') return;
      final file = event['file'];
      if (file is! Map || file['id'] != fileId) return;
      final local = file['local'];
      if (local is! Map) return;
      if (local['is_downloading_completed'] == true) {
        final path = local['path'] as String?;
        if (!completer.isCompleted) {
          completer.complete(
            (path != null && path.isNotEmpty) ? path : null,
          );
        }
      } else if (local['is_downloading_active'] == false &&
          local['can_be_downloaded'] == false) {
        if (!completer.isCompleted) completer.complete(null);
      }
    });

    try {
      return await completer.future.timeout(downloadTimeout, onTimeout: () => null);
    } finally {
      await sub.cancel();
    }
  }

  Future<void> _cancelBestEffort(VaultService v, int fileId) async {
    try {
      await v.td.send({
        '@type': 'cancelDownloadFile',
        'file_id': fileId,
        'only_if_pending': false,
      });
    } catch (_) {}
  }

  Future<String?> _decryptToTemp(
    ExternalSubtitleCandidate candidate,
    String encryptedPath,
  ) async {
    final keys = tvencKeyService;
    if (keys == null) return null;

    Uint8List? aesKey;
    File? tempFile;
    try {
      final encFile = File(encryptedPath);
      final raf = await encFile.open(mode: FileMode.read);
      final TvencHeader header;
      try {
        header = await TvencCipher.readHeader(raf);
      } finally {
        await raf.close();
      }

      if (_disposed) return null;
      final derived = await keys.tryResolveFileKeyForHeader(header);
      if (derived == null || _disposed) return null;
      aesKey = derived.aesKeyBytes;

      final root = _tempDir ?? Directory.systemTemp;
      if (!root.existsSync()) {
        root.createSync(recursive: true);
      }
      final safeExt = candidate.extension
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]'), '');
      final ext = safeExt.isEmpty ? 'srt' : safeExt;
      final name =
          'televault_sub_${DateTime.now().microsecondsSinceEpoch}_${++_tempSeq}.$ext';
      tempFile = File(p.join(root.path, name));

      await TvencCipher.decryptToFile(
        encryptedSource: encFile,
        plainDest: tempFile,
        fileAesKey: aesKey,
      );

      if (_disposed) {
        await _deleteQuietly(tempFile);
        return null;
      }

      _tempFiles.add(tempFile);
      return tempFile.path;
    } catch (e) {
      debugPrint('[ExternalSub] decrypt failed for ${candidate.displayName}: $e');
      if (tempFile != null) {
        await _deleteQuietly(tempFile);
      }
      return null;
    } finally {
      if (aesKey != null) {
        aesKey.fillRange(0, aesKey.length, 0);
      }
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _resolvedCache.clear();
    final files = List<File>.from(_tempFiles);
    _tempFiles.clear();
    for (final file in files) {
      await _deleteQuietly(file);
    }
  }
}
