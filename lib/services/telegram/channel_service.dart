import 'dart:async';

import '../../models/caption_codec.dart';
import '../../models/vault_entry.dart';
import '../index_db.dart';
import 'td_client.dart';
import 'vault_permissions.dart';

const vaultMarker = '#televault-v1';

/// Result of discovering shared vault channels.
class SharedVaultInfo {
  final int chatId;
  final String title;
  final bool canWrite;
  final bool isOwner;
  const SharedVaultInfo(
    this.chatId,
    this.title, {
    this.canWrite = false,
    this.isOwner = false,
  });
}

class ChannelService {
  final TdSender _td;
  final IndexDb _db;
  final int _maxPageAttempts;
  final Future<void> Function(Duration) _delay;

  final changes = StreamController<void>.broadcast();
  StreamSubscription<Map<String, dynamic>>? _updatesSub;
  final _pendingUploadIds = <int>{};
  final _pendingUploadPaths = <String>{};

  ChannelService(
    this._td,
    this._db, {
    int maxPageAttempts = 3,
    Future<void> Function(Duration)? delay,
  })  : _maxPageAttempts = maxPageAttempts < 1 ? 1 : maxPageAttempts,
        _delay = delay ?? Future<void>.delayed;

  void markUploadPath(String destPath) {
    if (destPath.isNotEmpty) _pendingUploadPaths.add(destPath);
  }

  void clearUploadPath(String destPath) {
    if (destPath.isNotEmpty) _pendingUploadPaths.remove(destPath);
  }

  void markUploadPending(int messageId) {
    if (messageId > 0) _pendingUploadIds.add(messageId);
  }

  void clearUploadPending(int? messageId, [int? otherId]) {
    for (final id in [messageId, otherId]) {
      if (id != null && id > 0) _pendingUploadIds.remove(id);
    }
  }

  void rekeyUploadPending(int oldId, int newId) {
    if (_pendingUploadIds.remove(oldId) && newId > 0) {
      _pendingUploadIds.add(newId);
    }
  }

  bool _shouldIndexMessage(Map<String, dynamic> msg) {
    if (!_isDocumentMessage(msg)) return true;
    final id = msg['id'];
    if (id is num && id.toInt() > 0 && _pendingUploadIds.contains(id.toInt())) {
      return false;
    }
    final entry = entryFromMessage(msg);
    if (entry != null && _pendingUploadPaths.contains(entry.path)) return false;
    return true;
  }

  Future<void> dispose() async {
    await _updatesSub?.cancel();
    _updatesSub = null;
  }

  static Future<Map<String, dynamic>?> _tryGetSupergroupStatus(
    TdSender td,
    int supergroupId,
  ) async {
    try {
      final sg = await td.send({
        '@type': 'getSupergroup',
        'supergroup_id': supergroupId,
      });
      return sg['status'] as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  Future<int> createVaultChannel({String title = 'TeleVault Storage'}) async {
    final trimmed = title.trim();
    final safeTitle = trimmed.isEmpty ? 'TeleVault Storage' : trimmed;
    final chat = await _td.send({
      '@type': 'createNewSupergroupChat',
      'title': safeTitle,
      'is_channel': true,
      'description': 'Kho file TeleVault — không xoá kênh này. $vaultMarker',
    });
    return chat['id'] as int;
  }

  /// Warms TDLib's given chat list from the server before reading `getChats`.
  /// Safely stops on 404 (all chats loaded) or unsupported stubs in tests.
  static Future<void> _warmChatList(
    TdSender td, {
    Map<String, dynamic>? chatList,
    int maxPages = 5,
  }) async {
    final targetList = chatList ?? const <String, dynamic>{'@type': 'chatListMain'};
    for (var i = 0; i < maxPages; i++) {
      try {
        await td.send({
          '@type': 'loadChats',
          'chat_list': targetList,
          'limit': 200,
        });
      } on TdException catch (e) {
        if (e.code == 404) break;
        break;
      } catch (_) {
        break;
      }
    }
  }

  Future<int?> findVaultChannel() async {
    await _warmChatList(_td);
    final chats = await _td.send({'@type': 'getChats', 'limit': 500});
    for (final chatId in (chats['chat_ids'] as List? ?? const [])) {
      final chat = await _td.send({'@type': 'getChat', 'chat_id': chatId});
      final type = chat['type'] as Map<String, dynamic>?;
      if (type?['@type'] != 'chatTypeSupergroup' || type?['is_channel'] != true) continue;
      final supergroupId = type!['supergroup_id'] as int;
      final status = await _tryGetSupergroupStatus(_td, supergroupId);
      if (status != null && !isCreatorSupergroupStatus(status)) continue;
      final full = await _td.send({
        '@type': 'getSupergroupFullInfo',
        'supergroup_id': supergroupId,
      });
      if ((full['description'] as String? ?? '').contains(vaultMarker)) {
        return chatId as int;
      }
    }
    return null;
  }

  Future<bool> _isVaultChat(int chatId) async {
    try {
      final chat = await _td.send({'@type': 'getChat', 'chat_id': chatId});
      final type = chat['type'] as Map<String, dynamic>?;
      if (type?['@type'] != 'chatTypeSupergroup' || type?['is_channel'] != true) return false;
      final supergroupId = type!['supergroup_id'] as int;
      final status = await _tryGetSupergroupStatus(_td, supergroupId);
      if (status != null && !isCreatorSupergroupStatus(status)) return false;
      final full = await _td.send({
        '@type': 'getSupergroupFullInfo',
        'supergroup_id': supergroupId,
      });
      return (full['description'] as String? ?? '').contains(vaultMarker);
    } catch (_) {
      return false;
    }
  }

  /// Dùng chat id đã lưu (2 request) thay vì quét toàn bộ getChats mỗi lần đăng nhập.
  Future<int> resolveVaultChatId() async {
    final cached = await _db.getVaultChatId();
    if (cached != null && await _isVaultChat(cached)) return cached;
    final found = await findVaultChannel();
    if (found != null) {
      await _db.setVaultChatId(found);
      return found;
    }
    final created = await createVaultChannel();
    await _db.setVaultChatId(created);
    return created;
  }

  /// Read-only variant for Android TV: resolves an existing primary vault
  /// without ever creating a new channel on Telegram.
  Future<int?> findPrimaryVaultChatIdReadOnly() async {
    final cached = await _db.getVaultChatId();
    if (cached != null && await _isVaultChat(cached)) return cached;
    final found = await findVaultChannel();
    if (found != null) {
      await _db.setVaultChatId(found);
      return found;
    }
    return null;
  }

  VaultEntry? entryFromMessage(Map<String, dynamic> msg) {
    final content = msg['content'] as Map<String, dynamic>?;
    final id = msg['id'] as int;
    switch (content?['@type']) {
      case 'messageDocument':
      case 'messageVideo':
        final caption = (content!['caption'] as Map<String, dynamic>?)?['text'] as String? ?? '';
        return decodeCaption(id, caption);
      case 'messageText':
        final text = (content!['text'] as Map<String, dynamic>?)?['text'] as String? ?? '';
        return decodeCaption(id, text);
    }
    return null;
  }

  bool _isDocumentMessage(Map<String, dynamic> msg) {
    final content = msg['content'] as Map<String, dynamic>?;
    return content?['@type'] == 'messageDocument';
  }

  int? tdFileIdFromMessage(Map<String, dynamic> msg) {
    final content = msg['content'] as Map<String, dynamic>?;
    final type = content?['@type'];
    final Map<String, dynamic>? file;
    if (type == 'messageDocument') {
      final doc = content!['document'] as Map<String, dynamic>?;
      file = doc?['document'] as Map<String, dynamic>?;
    } else if (type == 'messageVideo') {
      final video = content!['video'] as Map<String, dynamic>?;
      file = video?['video'] as Map<String, dynamic>?;
    } else {
      return null;
    }
    final id = file?['id'];
    if (id is int) return id;
    if (id is num) return id.toInt();
    return null;
  }

  static final _retryAfterRe = RegExp(r'retry after\s+(\d+)', caseSensitive: false);

  static bool _isRetryableHistoryError(Object error) {
    if (error is TimeoutException) return true;
    if (error is TdException) {
      return error.code == 429 || error.code == 408 || error.code >= 500;
    }
    return false;
  }

  static Duration _retryDelayFor(Object error, int attempt) {
    if (error is TdException && error.code == 429) {
      final match = _retryAfterRe.firstMatch(error.message);
      final seconds = match != null ? int.tryParse(match.group(1)!) : null;
      if (seconds != null) {
        return Duration(seconds: seconds.clamp(1, 30));
      }
    }
    return Duration(seconds: attempt * 2);
  }

  Future<Map<String, dynamic>> _getChatHistoryWithRetry(
    int chatId,
    int fromMessageId, {
    bool Function()? isCancelled,
  }) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await _td.send({
          '@type': 'getChatHistory',
          'chat_id': chatId,
          'from_message_id': fromMessageId,
          'offset': 0,
          'limit': 100,
          'only_local': false,
        });
      } catch (e) {
        if (attempt >= _maxPageAttempts ||
            !_isRetryableHistoryError(e) ||
            isCancelled?.call() == true) {
          rethrow;
        }
        await _delay(_retryDelayFor(e, attempt));
        if (isCancelled?.call() == true) {
          rethrow;
        }
      }
    }
  }

  Future<int> scanHistory(
    int chatId, {
    void Function(int scanned)? onProgress,
    bool forceFull = false,
    bool Function()? isCancelled,
  }) async {
    if (forceFull) {
      await _db.clearSyncCheckpoint();
      final prevLastKnown = await _db.getLastMessageId();
      final scanned = await _scanHistoryFull(
        chatId,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
      if (isCancelled?.call() == true && prevLastKnown > 0) {
        await _db.clearSyncCheckpoint();
      }
      return scanned;
    }
    final checkpoint = await _db.getSyncCheckpoint();
    if (checkpoint != null) {
      return _scanHistoryFull(
        chatId,
        resumeFrom: checkpoint,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    final lastKnown = await _db.getLastMessageId();
    final count = await _db.countEntries();
    final hasLocalIndex = lastKnown > 0 && count > 0;
    if (hasLocalIndex) {
      return _scanHistoryIncremental(chatId, lastKnown, onProgress: onProgress, isCancelled: isCancelled);
    }
    return _scanHistoryFull(chatId, onProgress: onProgress, isCancelled: isCancelled);
  }

  Future<int> _scanHistoryIncremental(
    int chatId,
    int lastKnown, {
    void Function(int scanned)? onProgress,
    bool Function()? isCancelled,
  }) async {
    var fromMessageId = 0;
    var scanned = 0;
    var maxId = lastKnown;

    while (true) {
      if (isCancelled?.call() == true) {
        changes.add(null);
        return scanned;
      }
      final page = await _getChatHistoryWithRetry(
        chatId,
        fromMessageId,
        isCancelled: isCancelled,
      );
      if (isCancelled?.call() == true) {
        changes.add(null);
        return scanned;
      }
      final messages = (page['messages'] as List? ?? const []).cast<Map<String, dynamic>>();
      if (messages.isEmpty) break;

      var hitKnown = false;
      final pageEntries = <VaultEntry>[];
      for (final msg in messages) {
        final id = msg['id'] as int;
        if (id <= lastKnown) {
          hitKnown = true;
          continue;
        }
        final entry = entryFromMessage(msg);
        if (entry != null) pageEntries.add(entry);
        scanned++;
        if (id > maxId) maxId = id;
      }
      await _db.upsertBatch(pageEntries);

      onProgress?.call(scanned);
      if (hitKnown) break;

      final nextFrom = messages.last['id'] as int;
      if (nextFrom == fromMessageId) break;
      fromMessageId = nextFrom;
    }

    await _db.setLastMessageId(maxId);
    changes.add(null);
    return scanned;
  }

  Future<int> _scanHistoryFull(
    int chatId, {
    SyncCheckpoint? resumeFrom,
    void Function(int scanned)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final resumedFromCheckpoint = resumeFrom != null;
    var fromMessageId = 0;
    var scanned = resumeFrom?.scannedCount ?? 0;
    var maxId = resumeFrom?.maxMessageId ?? 0;
    final seenIds = resumedFromCheckpoint ? null : <int>{};

    if (resumeFrom != null) {
      // First catch up any newer messages posted since the interrupted scan started.
      var catchUpFrom = 0;
      while (true) {
        if (isCancelled?.call() == true) {
          changes.add(null);
          return scanned;
        }
        final page = await _getChatHistoryWithRetry(
          chatId,
          catchUpFrom,
          isCancelled: isCancelled,
        );
        if (isCancelled?.call() == true) {
          changes.add(null);
          return scanned;
        }
        final messages = (page['messages'] as List? ?? const []).cast<Map<String, dynamic>>();
        if (messages.isEmpty) break;

        var hitKnown = false;
        final pageEntries = <VaultEntry>[];
        for (final msg in messages) {
          final id = msg['id'] as int;
          if (id <= resumeFrom.maxMessageId) {
            hitKnown = true;
            continue;
          }
          final entry = entryFromMessage(msg);
          if (entry != null) pageEntries.add(entry);
          scanned++;
          if (id > maxId) maxId = id;
        }
        await _db.upsertBatch(pageEntries);
        onProgress?.call(scanned);
        if (hitKnown) break;

        final nextFrom = messages.last['id'] as int;
        if (nextFrom == catchUpFrom) break;
        catchUpFrom = nextFrom;
      }

      fromMessageId = resumeFrom.cursorMessageId;
      await _db.setSyncCheckpoint(SyncCheckpoint(
        cursorMessageId: fromMessageId,
        maxMessageId: maxId,
        scannedCount: scanned,
      ));
    }

    while (true) {
      if (isCancelled?.call() == true) {
        changes.add(null);
        return scanned;
      }
      final page = await _getChatHistoryWithRetry(
        chatId,
        fromMessageId,
        isCancelled: isCancelled,
      );
      if (isCancelled?.call() == true) {
        changes.add(null);
        return scanned;
      }
      final messages = (page['messages'] as List? ?? const []).cast<Map<String, dynamic>>();
      if (messages.isEmpty) break;

      final pageEntries = <VaultEntry>[];
      for (final msg in messages) {
        final id = msg['id'] as int;
        seenIds?.add(id);
        final entry = entryFromMessage(msg);
        if (entry != null) pageEntries.add(entry);
        scanned++;
        if (id > maxId) maxId = id;
      }
      await _db.upsertBatch(pageEntries);

      final nextFrom = messages.last['id'] as int;
      if (nextFrom == fromMessageId) break;
      fromMessageId = nextFrom;
      await _db.setSyncCheckpoint(SyncCheckpoint(
        cursorMessageId: fromMessageId,
        maxMessageId: maxId,
        scannedCount: scanned,
      ));
      onProgress?.call(scanned);
    }

    if (isCancelled?.call() == true) {
      changes.add(null);
      return scanned;
    }
    if (!resumedFromCheckpoint) {
      await _db.reconcileToMessageIds(seenIds!);
    }
    await _db.setLastMessageId(maxId);
    await _db.clearSyncCheckpoint();
    changes.add(null);
    return scanned;
  }

  void listenUpdates(int chatId) {
    _updatesSub?.cancel();
    _updatesSub = _td.updates.listen((u) async {
      switch (u['@type']) {
        case 'updateNewMessage':
          final msg = u['message'] as Map<String, dynamic>;
          if (msg['chat_id'] != chatId) return;
          final id = msg['id'];
          if (id is num && id.toInt() < 0) return;
          if (!_shouldIndexMessage(msg)) return;
          final entry = entryFromMessage(msg);
          if (entry != null) {
            await _db.upsert(entry);
            changes.add(null);
          }
        case 'updateMessageSendSucceeded':
          final msg = u['message'] as Map<String, dynamic>?;
          if (msg == null || msg['chat_id'] != chatId) return;
          final oldId = u['old_message_id'];
          final newId = msg['id'];
          if (oldId is num && newId is num) {
            rekeyUploadPending(oldId.toInt(), newId.toInt());
          }
          if (oldId is num && newId is num && oldId.toInt() != newId.toInt()) {
            await _db.rekeyMessageId(oldId.toInt(), newId.toInt());
          }
          if (!_isDocumentMessage(msg)) {
            final entry = entryFromMessage(msg);
            if (entry != null) {
              await _db.upsert(entry);
              changes.add(null);
            }
          }
        case 'updateMessageContent':
          if (u['chat_id'] != chatId) return;
          final msgId = u['message_id'];
          if (msgId is num && _pendingUploadIds.contains(msgId.toInt())) return;
          final entry = entryFromMessage({
            'id': u['message_id'],
            'content': u['new_content'],
          });
          if (entry != null) {
            await _db.upsert(entry);
            changes.add(null);
          }
        case 'updateDeleteMessages':
          if (u['chat_id'] != chatId || u['is_permanent'] != true) return;
          for (final id in (u['message_ids'] as List? ?? const [])) {
            await _db.delete(id as int);
          }
          changes.add(null);
      }
    });
  }

  /// Scan chatListMain and chatListArchive for all channels with #televault-v1,
  /// excluding own vault.
  static Future<List<SharedVaultInfo>> findAllVaultChannels(
      TdSender td, int excludeChatId) async {
    const mainList = <String, dynamic>{'@type': 'chatListMain'};
    const archiveList = <String, dynamic>{'@type': 'chatListArchive'};

    await _warmChatList(td, chatList: mainList);
    final chatIds = <int>{};
    final mainChats = await td.send({
      '@type': 'getChats',
      'chat_list': mainList,
      'limit': 500,
    });
    for (final rawId in (mainChats['chat_ids'] as List? ?? const [])) {
      if (rawId is num) chatIds.add(rawId.toInt());
    }

    try {
      await _warmChatList(td, chatList: archiveList, maxPages: 3);
      final archivedChats = await td.send({
        '@type': 'getChats',
        'chat_list': archiveList,
        'limit': 500,
      });
      for (final rawId in (archivedChats['chat_ids'] as List? ?? const [])) {
        if (rawId is num) chatIds.add(rawId.toInt());
      }
    } catch (_) {
      // Ignore archive errors on unsupported test stubs or TDLib versions.
    }

    final results = <SharedVaultInfo>[];
    for (final chatId in chatIds) {
      if (chatId == excludeChatId) continue;
      try {
        final chat =
            await td.send({'@type': 'getChat', 'chat_id': chatId});
        final type = chat['type'] as Map<String, dynamic>?;
        if (type?['@type'] != 'chatTypeSupergroup' ||
            type?['is_channel'] != true) {
          continue;
        }
        final full = await td.send({
          '@type': 'getSupergroupFullInfo',
          'supergroup_id': type!['supergroup_id'],
        });
        final description = (full['description'] as String?) ?? '';
        final title = (chat['title'] as String?) ?? 'Vault $chatId';
        if (description.contains(vaultMarker) ||
            title.contains(vaultMarker)) {
          final status = await _tryGetSupergroupStatus(
            td,
            type['supergroup_id'] as int,
          );
          if (status != null && isRemovedSupergroupStatus(status)) continue;
          final canWrite = isWritableSupergroupStatus(status);
          final isOwner = isCreatorSupergroupStatus(status);
          results.add(SharedVaultInfo(
            chatId,
            title,
            canWrite: canWrite,
            isOwner: isOwner,
          ));
        }
      } catch (_) {
        // skip inaccessible chats
      }
    }
    return results;
  }
}
