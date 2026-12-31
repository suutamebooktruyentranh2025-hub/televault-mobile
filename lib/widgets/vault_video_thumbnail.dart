import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../services/offline_thumbnail_service.dart';

/// Only request a frame while the tile is mounted and the vault permits it.
class VaultVideoThumbnail extends StatefulWidget {
  final int chatId;
  final VaultEntry entry;
  final Widget placeholder;

  const VaultVideoThumbnail({
    super.key,
    required this.chatId,
    required this.entry,
    required this.placeholder,
  });

  @override
  State<VaultVideoThumbnail> createState() => _VaultVideoThumbnailState();
}

class _VaultVideoThumbnailState extends State<VaultVideoThumbnail> {
  Object? _request;

  @override
  Widget build(BuildContext context) {
    final service = context.watch<OfflineThumbnailService?>();
    final entry = widget.entry;
    final chat = widget.chatId;
    if (service == null || (entry.isEncrypted && !service.isVaultUnlocked)) {
      _request = null;
      return widget.placeholder;
    }
    final bytes = service.getCachedBytesForEntry(
      chatId: chat,
      messageId: entry.messageId,
      isEncrypted: entry.isEncrypted,
    );
    final id = (
      service,
      chat,
      entry.messageId,
      entry.localPath,
      entry.isEncrypted,
    );
    if (bytes == null) {
      if (_request != id) {
        _request = id;
        bool visible() => mounted && _request == id;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!visible()) return;
          unawaited(
            service.requestVaultThumbnail(chat, entry, visible: visible),
          );
        });
      }
      return widget.placeholder;
    }
    _request = null;
    return Image.memory(
      bytes,
      key: ValueKey(id),
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => widget.placeholder,
    );
  }
}
