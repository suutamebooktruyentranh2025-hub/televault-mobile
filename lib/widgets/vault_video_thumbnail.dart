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
  final OfflineThumbnailService? service;

  const VaultVideoThumbnail({
    super.key,
    required this.chatId,
    required this.entry,
    required this.placeholder,
    this.service,
  });

  @override
  State<VaultVideoThumbnail> createState() => _VaultVideoThumbnailState();
}

class _VaultVideoThumbnailState extends State<VaultVideoThumbnail> {
  Object? _request;
  Timer? _deferTimer;

  @override
  void dispose() {
    _deferTimer?.cancel();
    _deferTimer = null;
    super.dispose();
  }

  Widget _buildForService(OfflineThumbnailService? service) {
    final entry = widget.entry;
    final chat = widget.chatId;
    if (service == null || (entry.isEncrypted && !service.isVaultUnlocked)) {
      _deferTimer?.cancel();
      _deferTimer = null;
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
        _deferTimer?.cancel();
        _deferTimer = null;
        _request = id;
        bool visible() => mounted && _request == id;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!visible()) return;
          if (Scrollable.recommendDeferredLoadingForContext(context)) {
            _deferTimer = Timer(const Duration(milliseconds: 120), () {
              _deferTimer = null;
              if (!visible()) return;
              unawaited(
                service.requestVaultThumbnail(chat, entry, visible: visible),
              );
            });
          } else {
            unawaited(
              service.requestVaultThumbnail(chat, entry, visible: visible),
            );
          }
        });
      }
      return widget.placeholder;
    }
    _deferTimer?.cancel();
    _deferTimer = null;
    _request = null;
    return Image.memory(
      bytes,
      key: ValueKey(id),
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => widget.placeholder,
    );
  }

  @override
  Widget build(BuildContext context) {
    final explicitService = widget.service;
    if (explicitService != null) {
      return ListenableBuilder(
        listenable: explicitService,
        builder: (_, __) => _buildForService(explicitService),
      );
    }
    return _buildForService(context.watch<OfflineThumbnailService?>());
  }
}
