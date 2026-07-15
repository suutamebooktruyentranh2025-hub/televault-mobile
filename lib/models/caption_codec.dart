import 'dart:convert';

import 'vault_entry.dart';

const int captionVersion = 1;
const int captionVersionV2 = 2;

List<VaultFilePart>? normalizeParts(dynamic raw) {
  if (raw is! List || raw.isEmpty) return null;
  final parts = <VaultFilePart>[];
  for (final item in raw) {
    if (item is! Map<String, dynamic>) return null;
    final msgId = item['messageId'];
    final offset = item['offset'];
    final size = item['size'];
    if (msgId is! num || offset is! num || size is! num) return null;
    if (offset < 0 || size <= 0) return null;
    parts.add(VaultFilePart(
      messageId: msgId.toInt(),
      offset: offset.toInt(),
      size: size.toInt(),
    ));
  }
  return parts.isEmpty ? null : parts;
}

String encodeCaption(VaultEntry e) {
  if (e.isDir) {
    return jsonEncode({
      'v': captionVersion,
      'dir': e.path,
      if (e.tags.isNotEmpty) 'tags': e.tags,
    });
  }

  final parts = e.parts;
  if (parts != null && parts.isNotEmpty) {
    return jsonEncode({
      'v': captionVersionV2,
      'path': e.path,
      'size': e.size,
      'sha256': e.sha256,
      'mtime': e.mtime.toUtc().toIso8601String(),
      'parts': parts.map((p) => p.toJson()).toList(),
    });
  }

  return jsonEncode({
    'v': captionVersion,
    'path': e.path,
    'size': e.size,
    'sha256': e.sha256,
    'mtime': e.mtime.toUtc().toIso8601String(),
  });
}

/// Trả null nếu caption không phải metadata hợp lệ của app (không throw).
VaultEntry? decodeCaption(int messageId, String caption) {
  Map<String, dynamic> m;
  try {
    final d = jsonDecode(caption);
    if (d is! Map<String, dynamic>) return null;
    m = d;
  } catch (_) {
    return null;
  }

  // Shard messages are not standalone vault entries — skip indexing.
  if (m['partOf'] != null) return null;

  final v = m['v'];
  if (v != captionVersion && v != captionVersionV2) return null;

  final dir = m['dir'];
  if (dir is String && dir.startsWith('/') && dir.endsWith('/')) {
    final tagsRaw = m['tags'];
    return VaultEntry.dirMarker(
      messageId: messageId,
      path: dir,
      tags: tagsRaw is List ? tagsRaw.whereType<String>().toList() : const [],
    );
  }

  final path = m['path'];
  if (path is! String || !path.startsWith('/') || path.endsWith('/')) return null;
  final mtimeRaw = m['mtime'];
  final mtime = mtimeRaw is String ? DateTime.tryParse(mtimeRaw) : null;
  if (mtime == null) return null;
  final sizeRaw = m['size'];
  final shaRaw = m['sha256'];
  final tagsRaw = m['tags'];
  final parts = v == captionVersionV2 ? normalizeParts(m['parts']) : null;

  return VaultEntry(
    messageId: messageId,
    path: path,
    size: sizeRaw is num ? sizeRaw.toInt() : 0,
    sha256: shaRaw is String ? shaRaw : '',
    mtime: mtime.toUtc(),
    tags: tagsRaw is List ? tagsRaw.whereType<String>().toList() : const [],
    parts: parts,
  );
}
