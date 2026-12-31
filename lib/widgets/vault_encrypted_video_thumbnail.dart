import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/offline_thumbnail_service.dart';

/// Displays a decrypted-in-RAM thumbnail for a locally cached `TVENC1` video
/// while the vault is unlocked, falling back to [placeholder] when locked or
/// unavailable.
class VaultEncryptedVideoThumbnail extends StatefulWidget {
  final int chatId;
  final int messageId;
  final String localPath;
  final OfflineThumbnailService? thumbService;
  final Widget placeholder;
  final BoxFit fit;

  const VaultEncryptedVideoThumbnail({
    super.key,
    required this.chatId,
    required this.messageId,
    required this.localPath,
    this.thumbService,
    required this.placeholder,
    this.fit = BoxFit.cover,
  });

  @override
  State<VaultEncryptedVideoThumbnail> createState() =>
      _VaultEncryptedVideoThumbnailState();
}

class _VaultEncryptedVideoThumbnailState
    extends State<VaultEncryptedVideoThumbnail> {
  int _lastRequestedHash = 0;

  OfflineThumbnailService? _watchService(BuildContext context) {
    if (widget.thumbService != null) return widget.thumbService;
    try {
      return context.watch<OfflineThumbnailService?>();
    } catch (_) {
      return null;
    }
  }

  void _maybeRequest(OfflineThumbnailService? service) {
    if (service == null ||
        !service.isVaultUnlocked ||
        widget.chatId == 0 ||
        widget.messageId <= 0 ||
        widget.localPath.isEmpty) {
      return;
    }
    final cached = service.getCachedBytesForEntry(
      chatId: widget.chatId,
      messageId: widget.messageId,
      isEncrypted: true,
    );
    if (cached != null && cached.isNotEmpty) return;

    final reqHash = Object.hash(
      widget.chatId,
      widget.messageId,
      widget.localPath,
      service.isVaultUnlocked,
    );
    if (reqHash == _lastRequestedHash) return;
    _lastRequestedHash = reqHash;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !service.isVaultUnlocked) return;
      unawaited(service.requestEntryThumbnail(
        chatId: widget.chatId,
        messageId: widget.messageId,
        localPath: widget.localPath,
        isEncrypted: true,
      ));
    });
  }

  @override
  void didUpdateWidget(covariant VaultEncryptedVideoThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chatId != widget.chatId ||
        oldWidget.messageId != widget.messageId ||
        oldWidget.localPath != widget.localPath ||
        oldWidget.thumbService != widget.thumbService) {
      _lastRequestedHash = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = _watchService(context);
    if (service == null ||
        !service.isVaultUnlocked ||
        widget.chatId == 0 ||
        widget.messageId <= 0 ||
        widget.localPath.isEmpty) {
      _lastRequestedHash = 0;
      return widget.placeholder;
    }
    final bytes = service.getCachedBytesForEntry(
      chatId: widget.chatId,
      messageId: widget.messageId,
      isEncrypted: true,
    );
    if (bytes == null || bytes.isEmpty) {
      _maybeRequest(service);
      return widget.placeholder;
    }
    return Image.memory(
      bytes,
      fit: widget.fit,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => widget.placeholder,
    );
  }
}
