import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Per-TV local watch progress entry keyed by `(accountId, chatId, messageId)`.
///
/// Keying by stable IDs prevents collisions between identically named videos
/// in different vaults.
final class TvWatchHistoryEntry {
  const TvWatchHistoryEntry({
    required this.accountId,
    required this.chatId,
    required this.messageId,
    required this.title,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAtMs,
    this.completed = false,
  });

  final int accountId;
  final int chatId;
  final int messageId;
  final String title;
  final int positionMs;
  final int durationMs;
  final int updatedAtMs;
  final bool completed;

  String get key => '$accountId:$chatId:$messageId';

  double get progress {
    if (durationMs <= 0) return 0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'accountId': accountId,
        'chatId': chatId,
        'messageId': messageId,
        'title': title,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'updatedAtMs': updatedAtMs,
        'completed': completed,
      };

  static TvWatchHistoryEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final accountId = (raw['accountId'] as num?)?.toInt();
    final chatId = (raw['chatId'] as num?)?.toInt();
    final messageId = (raw['messageId'] as num?)?.toInt();
    if (accountId == null || chatId == null || messageId == null) return null;
    return TvWatchHistoryEntry(
      accountId: accountId,
      chatId: chatId,
      messageId: messageId,
      title: raw['title']?.toString() ?? '',
      positionMs: (raw['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (raw['updatedAtMs'] as num?)?.toInt() ?? 0,
      completed: raw['completed'] == true,
    );
  }
}

/// Isolated local watch-history and last-active-vault store for one Android TV.
final class TvWatchHistoryStore {
  TvWatchHistoryStore(this.directoryPath);

  final String directoryPath;
  final Map<String, TvWatchHistoryEntry> _entries =
      <String, TvWatchHistoryEntry>{};
  final Map<int, int> _lastActiveVaultByAccount = <int, int>{};
  bool _loaded = false;

  File get _file => File(p.join(directoryPath, 'tv_watch_history.json'));

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final f = _file;
    if (!f.existsSync()) return;
    try {
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! Map) return;
      final rawEntries = decoded['entries'];
      if (rawEntries is List) {
        for (final item in rawEntries) {
          final e = TvWatchHistoryEntry.fromJson(item);
          if (e != null) _entries[e.key] = e;
        }
      }
      final rawLast = decoded['lastActiveVault'];
      if (rawLast is Map) {
        for (final entry in rawLast.entries) {
          final accId = int.tryParse(entry.key.toString());
          final chatId = (entry.value as num?)?.toInt();
          if (accId != null && chatId != null) {
            _lastActiveVaultByAccount[accId] = chatId;
          }
        }
      }
    } catch (_) {}
  }

  Future<void> saveProgress(TvWatchHistoryEntry entry) async {
    await load();
    _entries[entry.key] = entry;
    await _persist();
  }

  Future<TvWatchHistoryEntry?> getProgress({
    required int accountId,
    required int chatId,
    required int messageId,
  }) async {
    await load();
    return _entries['$accountId:$chatId:$messageId'];
  }

  /// Returns recent in-progress videos ONLY within the specified `(accountId, chatId)`.
  Future<List<TvWatchHistoryEntry>> getContinueWatching({
    required int accountId,
    required int chatId,
    int limit = 20,
  }) async {
    await load();
    final list = _entries.values
        .where((e) =>
            e.accountId == accountId &&
            e.chatId == chatId &&
            !e.completed &&
            e.positionMs > 0)
        .toList()
      ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    if (list.length > limit) return list.sublist(0, limit);
    return list;
  }

  Future<int?> getLastActiveVault(int accountId) async {
    await load();
    return _lastActiveVaultByAccount[accountId];
  }

  Future<void> setLastActiveVault(int accountId, int chatId) async {
    await load();
    _lastActiveVaultByAccount[accountId] = chatId;
    await _persist();
  }

  /// Immediately removes all history (and last-active pointer) for a revoked vault.
  Future<void> purgeVault({
    required int accountId,
    required int chatId,
  }) async {
    await load();
    _entries.removeWhere((k, v) => v.accountId == accountId && v.chatId == chatId);
    if (_lastActiveVaultByAccount[accountId] == chatId) {
      _lastActiveVaultByAccount.remove(accountId);
    }
    await _persist();
  }

  Future<void> clearAll() async {
    _entries.clear();
    _lastActiveVaultByAccount.clear();
    final f = _file;
    if (f.existsSync()) {
      await f.delete();
    }
  }

  Future<void> _persist() async {
    final dir = Directory(directoryPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final payload = jsonEncode(<String, dynamic>{
      'entries': _entries.values.map((e) => e.toJson()).toList(),
      'lastActiveVault': _lastActiveVaultByAccount
          .map((k, v) => MapEntry(k.toString(), v)),
    });
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    await tmp.rename(_file.path);
  }
}
