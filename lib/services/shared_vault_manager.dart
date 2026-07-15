import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../utils/folder_tags.dart';
import '../utils/search_text.dart';
import '../utils/trash.dart';
import 'index_db.dart';
import 'telegram/channel_service.dart';
import 'telegram/td_client.dart';
import 'transfer_service.dart';
import 'vault_service.dart';

class _SharedVaultInstance {
  final IndexDb db;
  final ChannelService channel;
  VaultService? vaultService;
  bool scanned = false;
  StreamSubscription<void>? changesSub;

  _SharedVaultInstance(this.db, this.channel);

  Future<void> dispose() async {
    await changesSub?.cancel();
    await channel.dispose();
    await db.close();
  }
}

/// Manages discovered shared vault channels (other users' TeleVault channels).
///
/// Each shared vault gets its own [IndexDb] + [ChannelService] instance
/// stored under `<userDataPath>/shared-vaults/<chatId>/`.
class SharedVaultManager {
  final TdSender _td;
  final int _ownChatId;
  final String _userDataPath;
  final DatabaseFactory _dbFactory;
  final StreamController<void> changes = StreamController<void>.broadcast();

  List<SharedVaultInfo> _vaults = [];
  final _instances = <int, _SharedVaultInstance>{};

  SharedVaultManager({
    required TdSender td,
    required int ownChatId,
    required String userDataPath,
    required DatabaseFactory dbFactory,
  })  : _td = td,
        _ownChatId = ownChatId,
        _userDataPath = userDataPath,
        _dbFactory = dbFactory;

  List<SharedVaultInfo> get discoveredVaults => List.unmodifiable(_vaults);

  List<int> _listKnownSharedChatIds() {
    final root = Directory(p.join(_userDataPath, 'shared-vaults'));
    if (!root.existsSync()) return [];
    return root
        .listSync()
        .whereType<Directory>()
        .map((d) => int.tryParse(p.basename(d.path)))
        .whereType<int>()
        .where((id) => id != _ownChatId)
        .toList();
  }

  Future<SharedVaultInfo?> _verifySharedVaultChat(int chatId) async {
    final prev = _vaults.where((v) => v.chatId == chatId).firstOrNull;
    try {
      final chat = await _td.send({'@type': 'getChat', 'chat_id': chatId});
      final type = chat['type'] as Map<String, dynamic>?;
      if (type?['@type'] != 'chatTypeSupergroup' || type?['is_channel'] != true) {
        return prev;
      }
      final full = await _td.send({
        '@type': 'getSupergroupFullInfo',
        'supergroup_id': type!['supergroup_id'],
      });
      final description = (full['description'] as String?) ?? '';
      final title = (chat['title'] as String?) ?? prev?.title ?? 'Vault $chatId';
      if (description.contains(vaultMarker) || title.contains(vaultMarker)) {
        return SharedVaultInfo(chatId, title);
      }
      if (prev != null || _listKnownSharedChatIds().contains(chatId)) {
        return SharedVaultInfo(chatId, title);
      }
      return null;
    } catch (_) {
      if (prev != null) return prev;
      if (_listKnownSharedChatIds().contains(chatId)) {
        return SharedVaultInfo(chatId, prev?.title ?? 'Vault $chatId');
      }
      return null;
    }
  }

  /// Discover all shared vault channels in the user's chat list,
  /// preserving channels previously synced locally on disk.
  Future<void> discover() async {
    final fromNetwork = await ChannelService.findAllVaultChannels(_td, _ownChatId);
    final byId = {for (final v in fromNetwork) v.chatId: v};

    final knownOnDisk = _listKnownSharedChatIds().toSet();
    final candidateIds = {
      ...fromNetwork.map((v) => v.chatId),
      ..._vaults.map((v) => v.chatId),
      ...knownOnDisk,
    }..remove(_ownChatId);

    for (final chatId in candidateIds) {
      if (byId.containsKey(chatId)) continue;
      final verified = await _verifySharedVaultChat(chatId);
      if (verified != null) byId[chatId] = verified;
    }

    _vaults = byId.values.toList();

    // Clean up instances for vaults no longer accessible and not known on disk.
    final staleIds = _instances.keys
        .where((id) => !byId.containsKey(id) && !knownOnDisk.contains(id))
        .toList();
    for (final id in staleIds) {
      await _instances[id]?.dispose();
      _instances.remove(id);
    }
    _notifyChanges();
  }

  void _notifyChanges() {
    if (!changes.isClosed) changes.add(null);
  }

  /// Ensure a per-vault IndexDb + ChannelService instance exists.
  Future<_SharedVaultInstance> _ensureInstance(int chatId) async {
    if (_instances.containsKey(chatId)) return _instances[chatId]!;
    final dir = Directory(p.join(_userDataPath, 'shared-vaults', '$chatId'));
    dir.createSync(recursive: true);
    final dbPath = p.join(dir.path, 'index.db');
    final db = await IndexDb.open(_dbFactory, dbPath);
    final channel = ChannelService(_td, db);
    final inst = _SharedVaultInstance(db, channel);
    _instances[chatId] = inst;
    return inst;
  }

  /// Scan a shared vault's history and start listening for updates.
  Future<void> scanVault(
    int chatId, {
    void Function(int scanned)? onProgress,
    bool forceFull = false,
    bool Function()? isCancelled,
  }) async {
    final inst = await _ensureInstance(chatId);
    if (inst.scanned && !forceFull) return;
    inst.channel.listenUpdates(chatId);
    await inst.channel.scanHistory(
      chatId,
      onProgress: onProgress,
      forceFull: forceFull,
      isCancelled: isCancelled,
    );
    inst.scanned = true;
    inst.changesSub?.cancel();
    inst.changesSub = inst.channel.changes.stream.listen((_) => _notifyChanges());
    _notifyChanges();
  }

  /// Force full Telegram history rescan into the shared vault index.
  Future<int> forceRescanVault(
    int chatId, {
    void Function(int scanned)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final inst = await _ensureInstance(chatId);
    inst.scanned = false;
    inst.channel.listenUpdates(chatId);
    final scanned = await inst.channel.scanHistory(
      chatId,
      onProgress: onProgress,
      forceFull: true,
      isCancelled: isCancelled,
    );
    inst.scanned = true;
    inst.changesSub?.cancel();
    inst.changesSub = inst.channel.changes.stream.listen((_) => _notifyChanges());
    _notifyChanges();
    return scanned;
  }

  /// Get folder listing for a shared vault.
  Future<FolderListing> getListing(
    int chatId,
    String folder, {
    VaultSortField sortField = VaultSortField.name,
    SortDirection sortDirection = SortDirection.ascending,
  }) async {
    final inst = _instances[chatId];
    if (inst == null) return const FolderListing([], []);
    final all = await inst.db.getAll();
    final listing = listFolder(all, folder);
    return sortFolderListing(listing, all, folder,
        field: sortField, direction: sortDirection);
  }

  /// Search files in a shared vault.
  Future<List<VaultEntry>> search(int chatId, String query) async {
    final inst = _instances[chatId];
    if (inst == null) return [];
    final all = await inst.db.getAll();
    final folderTags = await inst.db.folderTagsIndex();
    return all
        .where((e) => !e.isDir && !isInTrash(e.path))
        .where((e) => entryMatchesSearch(
            e.path, effectiveTagsForPath(e.path, folderTags), query))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
  }

  /// Get visible file count for a shared vault.
  Future<int> getFileCount(int chatId) async {
    final inst = _instances[chatId];
    if (inst == null) return 0;
    final all = await inst.db.getAll();
    return all.where((e) => !e.isDir && !isInTrash(e.path)).length;
  }

  /// Get all entries for a shared vault (for folder mtime/size calculations).
  Future<List<VaultEntry>> getAllEntries(int chatId) async {
    final inst = _instances[chatId];
    if (inst == null) return [];
    return inst.db.getAll();
  }

  /// Returns the [IndexDb] for an initialized shared vault, or null if not yet opened.
  IndexDb? dbFor(int chatId) => _instances[chatId]?.db;

  /// Returns a [VaultService] scoped to [chatId] using the shared [queue].
  VaultService? vaultServiceFor(
    int chatId,
    TransferQueue queue, {
    bool legacyTdApi = true,
  }) {
    final inst = _instances[chatId];
    if (inst == null) return null;
    final existing = inst.vaultService;
    if (existing != null && identical(existing.queue, queue)) {
      return existing;
    }
    final service = VaultService(
      td: _td,
      db: inst.db,
      channel: inst.channel,
      queue: queue,
      chatId: chatId,
      legacyTdApi: legacyTdApi,
    );
    inst.vaultService = service;
    return service;
  }

  /// Dispose all instances and clean up.
  Future<void> dispose() async {
    for (final inst in _instances.values) {
      await inst.dispose();
    }
    _instances.clear();
    _vaults = [];
    await changes.close();
  }
}
