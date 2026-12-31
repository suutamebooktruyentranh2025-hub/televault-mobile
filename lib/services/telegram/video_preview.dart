import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../models/vault_entry.dart';
import '../crypto/encrypted_video_proxy_server.dart';
import 'td_client.dart';
import 'video_source.dart';

/// Short-lived, low-priority reader for a single visible video.
class VideoPreview {
  VideoPreview(this.td, this.chatId, this.entry);

  final TdSender td;
  final int chatId;
  final VaultEntry entry;
  final _documents = <int, Future<Map<String, dynamic>>>{};
  TelegramVideoSource? _source;
  EncryptedVideoSession? _session;
  bool Function()? visible;
  bool _disposed = false;
  bool get _closed => _disposed || visible?.call() == false;

  Future<Map<String, dynamic>> _document(int id) =>
      _documents.putIfAbsent(id, () async {
        final message = await td
            .send({'@type': 'getMessage', 'chat_id': chatId, 'message_id': id})
            .timeout(const Duration(seconds: 6));
        final content = message['content'];
        if (content?['@type'] != 'messageDocument') {
          throw const FormatException('Missing document');
        }
        return content['document'] as Map<String, dynamic>;
      });

  /// Do not use the original document as a fallback for a missing thumbnail.
  Future<Uint8List?> telegramThumbnail() async {
    if (entry.isEncrypted || _closed) return null;
    final doc = await _document(entry.messageId);
    final thumb = doc['thumbnail']?['file'];
    final id = thumb?['id'] as int?;
    const limit = 512 * 1024;
    if (_closed ||
        id == null ||
        id <= 0 ||
        id == doc['document']?['id'] ||
        (thumb['size'] as int? ?? 0) > limit) {
      return null;
    }
    td.acquireDownload(id);
    var complete = false;
    try {
      final result = await td
          .send({
            '@type': 'downloadFile',
            'file_id': id,
            'priority': 1,
            'synchronous': true,
            'limit': limit,
          })
          .timeout(const Duration(seconds: 6));
      final local = result['local'];
      complete = local?['is_downloading_completed'] == true;
      if (!complete || _closed) return null;
      final file = File(local['path'] as String);
      if (await file.length() > limit) return null;
      return await file.readAsBytes();
    } finally {
      if (td.releaseDownload(id) && !complete) {
        td.send({
          '@type': 'cancelDownloadFile',
          'file_id': id,
          'only_if_pending': false,
        }).ignore();
      }
    }
  }

  Future<Uint8List> read(int offset, int count, {bool Function()? cancelled}) {
    if (_closed) throw StateError('Closed video preview');
    final parts = entry.parts;
    final source = _source ??= TelegramVideoSource(
      td: td,
      size: entry.size,
      previewBudget: (entry.isEncrypted ? 12 : 4) * 1024 * 1024,
      parts: parts != null && parts.isNotEmpty
          ? parts
          : [
              VaultFilePart(
                messageId: entry.messageId,
                offset: 0,
                size: entry.size,
              ),
            ],
      resolve: (id) async => (await _document(id))['document']['id'] as int,
    );
    return source
        .read(
          offset,
          count,
          cancelled: () => _closed || (cancelled?.call() ?? false),
        )
        .timeout(const Duration(seconds: 10));
  }

  Future<Uint8List?> capture(
    Future<Uint8List?> Function(String) capturer, {
    Uint8List? key,
  }) async {
    if (_closed || entry.isEncrypted != (key != null)) return null;
    final session = await EncryptedVideoProxyServer.startStream(
      name: entry.displayName,
      size: entry.size,
      read: read,
      fileAesKey: key,
      maxCachedChunks: 1,
    );
    if (_closed) {
      await session.dispose();
      return null;
    }
    _session = session;
    return capturer(
      session.streamUri.toString(),
    ).timeout(const Duration(seconds: 15));
  }

  Future<void> dispose() async {
    _disposed = true;
    await Future.wait([
      if (_session != null) _session!.dispose(),
      if (_source != null) _source!.dispose(),
    ]);
  }
}
