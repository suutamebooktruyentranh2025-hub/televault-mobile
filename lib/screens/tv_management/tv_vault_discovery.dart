import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../providers/session_provider.dart';
import '../../providers/shared_vault_provider.dart';
import '../../services/telegram/channel_service.dart';
import '../../services/telegram/vault_permissions.dart';

/// Deduplicated vault descriptor displayed in mobile TV permission pickers.
final class TvSelectableVault {
  const TvSelectableVault({
    required this.chatId,
    required this.title,
    required this.isOwner,
    required this.isPrimary,
  });

  final int chatId;
  final String title;
  final bool isOwner;
  final bool isPrimary;

  String get groupBadge => isPrimary
      ? 'Kho chính'
      : (isOwner ? 'Kho phụ' : 'Được chia sẻ');
}

/// Loads all selectable vaults on mobile by merging three sources:
/// 1. Primary vault from [SessionProvider]
/// 2. Already-discovered vaults from [SharedVaultProvider] (if mounted) +
///    locally synced directories under `<tdDir>/shared-vaults/`
/// 3. Live [ChannelService.findAllVaultChannels] (which warms `loadChats`)
Future<List<TvSelectableVault>> loadMobileSelectableVaults(
  BuildContext context,
  SessionProvider session, {
  SharedVaultProvider? sharedVaultProvider,
}) async {
  final byId = <int, TvSelectableVault>{};

  final primaryId = session.primaryVaultChatId;
  if (primaryId != null) {
    byId[primaryId] = TvSelectableVault(
      chatId: primaryId,
      title: session.primaryVaultTitle,
      isOwner: true,
      isPrimary: true,
    );
  }

  SharedVaultProvider? sharedProvider = sharedVaultProvider;
  if (sharedProvider == null) {
    try {
      sharedProvider = context.read<SharedVaultProvider?>();
    } catch (_) {
      sharedProvider = null;
    }
  }
  if (sharedProvider != null) {
    try {
      await sharedProvider.ensureDiscovered();
    } catch (_) {}
    for (final v in [
      ...sharedProvider.ownedExtraVaults,
      ...sharedProvider.vaults,
      ...sharedProvider.hiddenVaults,
    ]) {
      if (v.chatId == primaryId) continue;
      byId[v.chatId] = TvSelectableVault(
        chatId: v.chatId,
        title: v.title,
        isOwner: v.isOwner,
        isPrimary: false,
      );
    }
  }

  if (session.hasBoot) {
    final td = session.boot.td;
    // Live scan after warming chatListMain via loadChats.
    try {
      final found = await ChannelService.findAllVaultChannels(
        td,
        primaryId ?? 0,
      );
      for (final v in found) {
        if (v.chatId == primaryId) continue;
        byId[v.chatId] = TvSelectableVault(
          chatId: v.chatId,
          title: v.title,
          isOwner: v.isOwner,
          isPrimary: false,
        );
      }
    } catch (_) {}

    // Fallback: verify any locally synced shared-vault folders missing from getChats.
    try {
      final root = Directory(
        p.join(session.boot.auth.databaseDirectory, 'shared-vaults'),
      );
      if (root.existsSync()) {
        for (final entity in root.listSync().whereType<Directory>()) {
          final id = int.tryParse(p.basename(entity.path));
          if (id == null || id == primaryId || byId.containsKey(id)) continue;
          try {
            final chat = await td.send({'@type': 'getChat', 'chat_id': id});
            final type = chat['type'] as Map<String, dynamic>?;
            if (type?['@type'] != 'chatTypeSupergroup' ||
                type?['is_channel'] != true) {
              continue;
            }
            var isOwner = false;
            try {
              final sg = await td.send({
                '@type': 'getSupergroup',
                'supergroup_id': type!['supergroup_id'],
              });
              final status = sg['status'] as Map<String, dynamic>?;
              if (status != null) {
                if (isRemovedSupergroupStatus(status)) continue;
                isOwner = isCreatorSupergroupStatus(status);
              }
            } catch (_) {}
            final title = (chat['title'] as String?)?.trim();
            byId[id] = TvSelectableVault(
              chatId: id,
              title: (title != null && title.isNotEmpty) ? title : 'Vault $id',
              isOwner: isOwner,
              isPrimary: false,
            );
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  final list = byId.values.toList()
    ..sort((a, b) {
      if (a.isPrimary != b.isPrimary) return a.isPrimary ? -1 : 1;
      if (a.isOwner != b.isOwner) return a.isOwner ? -1 : 1;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
  return list;
}
