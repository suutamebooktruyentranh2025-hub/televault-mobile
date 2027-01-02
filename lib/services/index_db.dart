import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/caption_codec.dart';
import '../models/offline_file_record.dart';
import '../models/pending_transfer.dart';
import '../models/reading_progress.dart';
import '../models/video_player_preferences.dart';
import '../models/vault_entry.dart';
import '../models/youtube_sync_models.dart';
import 'transfer_service.dart';
import 'youtube/youtube_sync_queue.dart';
import '../settings/app_settings.dart';
import '../theme/theme_preset_ids.dart';
import '../utils/folder_tags.dart';
import '../utils/search_history.dart';
import '../utils/search_text.dart';
import '../utils/trash.dart';
import '../utils/version_archive.dart';
import 'cache_manager.dart';

class FolderSearchMatch {
  final String path;
  final String name;
  final String parentPath;
  final int size;
  final DateTime mtime;

  const FolderSearchMatch({
    required this.path,
    required this.name,
    required this.parentPath,
    required this.size,
    required this.mtime,
  });
}

class JournalItem {
  final int id;
  final String op;
  final Map<String, dynamic> args;
  const JournalItem(this.id, this.op, this.args);
}

class SyncCheckpoint {
  final int cursorMessageId;
  final int maxMessageId;
  final int scannedCount;

  const SyncCheckpoint({
    required this.cursorMessageId,
    required this.maxMessageId,
    required this.scannedCount,
  });
}

class IndexDb {
  final Database _db;
  IndexDb._(this._db);

  static Future<IndexDb> open(DatabaseFactory factory, String path) async {
    final db = await factory.openDatabase(path,
        options: OpenDatabaseOptions(
          version: 6,
          onCreate: (db, _) async {
            await _createSchema(db);
          },
          onUpgrade: (db, oldVersion, newVersion) async {
            if (oldVersion < 2) {
              await db.execute('''
                CREATE TABLE folder_tags(
                  folder_path TEXT NOT NULL,
                  tag TEXT NOT NULL,
                  PRIMARY KEY(folder_path, tag)
                )''');
              await _migrateFileTagsToFolderTags(db);
            }
            if (oldVersion < 3) {
              await db.execute('''
                CREATE TABLE transfers(
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  kind TEXT NOT NULL,
                  label TEXT NOT NULL,
                  status TEXT NOT NULL DEFAULT 'queued',
                  local_path TEXT,
                  dest_path TEXT,
                  message_id INTEGER,
                  size INTEGER NOT NULL DEFAULT 0,
                  error TEXT,
                  created_at TEXT NOT NULL
                )''');
            }
            if (oldVersion < 4) {
              await db.execute('ALTER TABLE files ADD COLUMN parts TEXT');
            }
            if (oldVersion < 5) {
              await _createV5Schema(db);
            }
            if (oldVersion < 6) {
              await _createV6Schema(db);
            }
          },
        ));
    return IndexDb._(db);
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
              CREATE TABLE files(
                message_id INTEGER PRIMARY KEY,
                path TEXT NOT NULL,
                size INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                mtime TEXT NOT NULL,
                local_path TEXT,
                last_used TEXT,
                td_file_id INTEGER,
                parts TEXT
              )''');
    await db.execute('CREATE INDEX idx_files_path ON files(path)');
    await db.execute('CREATE INDEX idx_files_sha ON files(sha256)');
    await db.execute('''
              CREATE TABLE file_tags(
                message_id INTEGER NOT NULL,
                tag TEXT NOT NULL,
                PRIMARY KEY(message_id, tag)
              )''');
    await db.execute('''
              CREATE TABLE folder_tags(
                folder_path TEXT NOT NULL,
                tag TEXT NOT NULL,
                PRIMARY KEY(folder_path, tag)
              )''');
    await db.execute('''
              CREATE TABLE journal(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                op TEXT NOT NULL,
                args TEXT NOT NULL
              )''');
    await db.execute('CREATE TABLE kv(key TEXT PRIMARY KEY, value TEXT NOT NULL)');
    await db.execute('''
              CREATE TABLE transfers(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL,
                label TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'queued',
                local_path TEXT,
                dest_path TEXT,
                message_id INTEGER,
                size INTEGER NOT NULL DEFAULT 0,
                error TEXT,
                created_at TEXT NOT NULL
              )''');
    await _createV5Schema(db);
    await _createV6Schema(db);
  }

  static Future<void> _createV6Schema(Database db) async {
    await db.execute('''
              CREATE TABLE IF NOT EXISTS youtube_playlists(
                playlist_id TEXT PRIMARY KEY,
                url TEXT NOT NULL,
                title TEXT NOT NULL,
                author TEXT,
                thumbnail_url TEXT,
                dest_folder TEXT NOT NULL,
                target_chat_id INTEGER NOT NULL,
                preferred_quality INTEGER NOT NULL DEFAULT 1080,
                encrypt_enabled INTEGER NOT NULL DEFAULT 0,
                last_synced_at TEXT,
                created_at TEXT NOT NULL
              )''');
    await db.execute('''
              CREATE TABLE IF NOT EXISTS youtube_synced_videos(
                playlist_id TEXT NOT NULL,
                video_id TEXT NOT NULL,
                title TEXT NOT NULL,
                vault_path TEXT NOT NULL,
                message_id INTEGER,
                status TEXT NOT NULL,
                error TEXT,
                synced_at TEXT,
                PRIMARY KEY(playlist_id, video_id)
              )''');
  }

  static Future<void> _createV5Schema(Database db) async {
    await db.execute('''
              CREATE TABLE IF NOT EXISTS offline_files(
                chat_id INTEGER NOT NULL,
                message_id INTEGER NOT NULL,
                vault_title TEXT NOT NULL,
                vault_path TEXT NOT NULL,
                display_name TEXT NOT NULL,
                offline_path TEXT NOT NULL,
                size INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                kind TEXT NOT NULL,
                is_encrypted INTEGER NOT NULL DEFAULT 0,
                downloaded_at TEXT NOT NULL,
                PRIMARY KEY(chat_id, message_id)
              )''');
    await db.execute('''
              CREATE TABLE IF NOT EXISTS reading_progress(
                chat_id INTEGER NOT NULL,
                message_id INTEGER NOT NULL,
                kind TEXT NOT NULL,
                position_int INTEGER NOT NULL DEFAULT 0,
                secondary_int INTEGER NOT NULL DEFAULT 0,
                total_int INTEGER NOT NULL DEFAULT 0,
                progress_fraction REAL NOT NULL DEFAULT 0.0,
                updated_at TEXT NOT NULL,
                PRIMARY KEY(chat_id, message_id)
              )''');
  }

  static Future<void> _migrateFileTagsToFolderTags(Database db) async {
    final rows = await db.rawQuery('''
      SELECT f.path, ft.tag
      FROM file_tags ft
      JOIN files f ON f.message_id = ft.message_id
      WHERE f.path NOT LIKE '%/'
    ''');
    for (final r in rows) {
      final filePath = r['path'] as String;
      final tag = r['tag'] as String;
      final parent = _parentFolder(filePath);
      await db.insert(
        'folder_tags',
        {'folder_path': parent, 'tag': tag},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    await db.delete('file_tags');
  }

  static String _parentFolder(String filePath) {
    final i = filePath.lastIndexOf('/');
    return i <= 0 ? '/' : filePath.substring(0, i + 1);
  }

  Future<void> close() => _db.close();

  Future<void> upsert(VaultEntry e) async {
    await _db.transaction((tx) async {
      final existing = await tx.query(
        'files',
        columns: ['local_path', 'last_used', 'td_file_id'],
        where: 'message_id = ?',
        whereArgs: [e.messageId],
        limit: 1,
      );
      final prev = existing.isEmpty ? null : existing.first;
      await tx.insert(
        'files',
        {
          'message_id': e.messageId,
          'path': e.path,
          'size': e.size,
          'sha256': e.sha256,
          'mtime': e.mtime.toIso8601String(),
          'local_path': e.localPath ?? prev?['local_path'] as String?,
          'last_used': prev?['last_used'] as String?,
          'td_file_id': prev?['td_file_id'] as int?,
          'parts': e.parts != null ? jsonEncode(e.parts!.map((p) => p.toJson()).toList()) : null,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await tx.delete('file_tags', where: 'message_id = ?', whereArgs: [e.messageId]);
      if (e.isDir) {
        await tx.delete('folder_tags', where: 'folder_path = ?', whereArgs: [e.path]);
        for (final t in e.tags) {
          await tx.insert('folder_tags', {'folder_path': e.path, 'tag': t},
              conflictAlgorithm: ConflictAlgorithm.replace);
          await tx.insert('file_tags', {'message_id': e.messageId, 'tag': t});
        }
      }
    });
  }

  /// Inserts or updates multiple entries in a single SQLite transaction,
  /// preserving existing local cache metadata when incoming `localPath` is null.
  Future<void> upsertBatch(List<VaultEntry> entries) async {
    if (entries.isEmpty) return;
    await _db.transaction((tx) async {
      final uniqueIds = entries.map((e) => e.messageId).toSet().toList(growable: false);
      final prevById = <int, Map<String, Object?>>{};
      const chunkSize = 500;
      for (var i = 0; i < uniqueIds.length; i += chunkSize) {
        final end = (i + chunkSize < uniqueIds.length) ? i + chunkSize : uniqueIds.length;
        final chunk = uniqueIds.sublist(i, end);
        final placeholders = List.filled(chunk.length, '?').join(',');
        final rows = await tx.query(
          'files',
          columns: ['message_id', 'local_path', 'last_used', 'td_file_id'],
          where: 'message_id IN ($placeholders)',
          whereArgs: chunk,
        );
        for (final r in rows) {
          prevById[r['message_id'] as int] = Map<String, Object?>.from(r);
        }
      }

      final batch = tx.batch();
      for (final e in entries) {
        final prev = prevById[e.messageId];
        final mergedLocalPath = e.localPath ?? prev?['local_path'] as String?;
        final mergedLastUsed = prev?['last_used'] as String?;
        final mergedTdFileId = prev?['td_file_id'] as int?;
        prevById[e.messageId] = {
          'message_id': e.messageId,
          'local_path': mergedLocalPath,
          'last_used': mergedLastUsed,
          'td_file_id': mergedTdFileId,
        };
        batch.insert(
          'files',
          {
            'message_id': e.messageId,
            'path': e.path,
            'size': e.size,
            'sha256': e.sha256,
            'mtime': e.mtime.toIso8601String(),
            'local_path': mergedLocalPath,
            'last_used': mergedLastUsed,
            'td_file_id': mergedTdFileId,
            'parts': e.parts != null
                ? jsonEncode(e.parts!.map((p) => p.toJson()).toList())
                : null,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        batch.delete('file_tags', where: 'message_id = ?', whereArgs: [e.messageId]);
        if (e.isDir) {
          batch.delete('folder_tags', where: 'folder_path = ?', whereArgs: [e.path]);
          for (final t in e.tags) {
            batch.insert(
              'folder_tags',
              {'folder_path': e.path, 'tag': t},
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            batch.insert(
              'file_tags',
              {'message_id': e.messageId, 'tag': t},
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> setFolderTags(String folderPath, List<String> tags) async {
    assert(folderPath.endsWith('/'));
    await _db.transaction((tx) async {
      await tx.delete('folder_tags', where: 'folder_path = ?', whereArgs: [folderPath]);
      for (final t in tags) {
        await tx.insert('folder_tags', {'folder_path': folderPath, 'tag': t});
      }
    });
    final markerRows = await _db.query('files', where: 'path = ?', whereArgs: [folderPath], limit: 1);
    if (markerRows.isNotEmpty) {
      final id = markerRows.first['message_id'] as int;
      await _db.transaction((tx) async {
        await tx.delete('file_tags', where: 'message_id = ?', whereArgs: [id]);
        for (final t in tags) {
          await tx.insert('file_tags', {'message_id': id, 'tag': t});
        }
      });
    }
  }

  Future<Map<String, List<String>>> folderTagsIndex() async {
    final rows = await _db.query('folder_tags', orderBy: 'folder_path, tag');
    final index = <String, List<String>>{};
    for (final r in rows) {
      final path = r['folder_path'] as String;
      index.putIfAbsent(path, () => []).add(r['tag'] as String);
    }
    return index;
  }

  Future<List<String>> allTagNames() async {
    final rows = await _db.rawQuery('SELECT DISTINCT tag FROM folder_tags ORDER BY tag');
    return rows.map((r) => r['tag'] as String).toList();
  }

  Future<void> renameFolderTagsPath(String from, String to) async {
    await _db.transaction((tx) async {
      final rows = await tx.query('folder_tags');
      for (final r in rows) {
        final oldPath = r['folder_path'] as String;
        if (!oldPath.startsWith(from)) continue;
        final newPath = to + oldPath.substring(from.length);
        final tag = r['tag'] as String;
        await tx.delete('folder_tags', where: 'folder_path = ? AND tag = ?', whereArgs: [oldPath, tag]);
        await tx.insert('folder_tags', {'folder_path': newPath, 'tag': tag},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }

  Future<void> renameTagName(String from, String to) async {
    await _db.transaction((tx) async {
      final rows = await tx.query('folder_tags', where: 'tag = ?', whereArgs: [from]);
      for (final r in rows) {
        await tx.delete('folder_tags',
            where: 'folder_path = ? AND tag = ?', whereArgs: [r['folder_path'], from]);
        await tx.insert('folder_tags', {'folder_path': r['folder_path'], 'tag': to},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      final fileTagRows = await tx.query('file_tags', where: 'tag = ?', whereArgs: [from]);
      for (final r in fileTagRows) {
        await tx.delete('file_tags',
            where: 'message_id = ? AND tag = ?', whereArgs: [r['message_id'], from]);
        await tx.insert('file_tags', {'message_id': r['message_id'], 'tag': to},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }

  Future<void> deleteTagName(String tag) async {
    await _db.transaction((tx) async {
      await tx.delete('folder_tags', where: 'tag = ?', whereArgs: [tag]);
      await tx.delete('file_tags', where: 'tag = ?', whereArgs: [tag]);
    });
  }

  Future<void> delete(int messageId) async {
    await _db.transaction((tx) async {
      await tx.delete('files', where: 'message_id = ?', whereArgs: [messageId]);
      await tx.delete('file_tags', where: 'message_id = ?', whereArgs: [messageId]);
    });
  }

  /// TDLib gán message id tạm khi gửi, đổi sang id thật qua updateMessageSendSucceeded.
  Future<void> rekeyMessageId(int oldId, int newId) async {
    if (oldId == newId) return;
    await _db.transaction((tx) async {
      final rows = await tx.query('files', where: 'message_id = ?', whereArgs: [oldId]);
      if (rows.isEmpty) return;
      final row = Map<String, Object?>.from(rows.first)..['message_id'] = newId;
      await tx.delete('files', where: 'message_id = ?', whereArgs: [oldId]);
      await tx.insert('files', row, conflictAlgorithm: ConflictAlgorithm.replace);
      final tagRows = await tx.query('file_tags', where: 'message_id = ?', whereArgs: [oldId]);
      await tx.delete('file_tags', where: 'message_id = ?', whereArgs: [oldId]);
      for (final t in tagRows) {
        await tx.insert('file_tags', {'message_id': newId, 'tag': t['tag']});
      }
    });
  }

  /// TDLib message id tạm âm — sau khi gửi xong không còn hợp lệ.
  Future<void> deleteTemporaryMessageIds() async {
    await _db.transaction((tx) async {
      await tx.delete('file_tags', where: 'message_id < 0');
      await tx.delete('files', where: 'message_id < 0');
    });
    await purgeStaleJournal();
  }

  /// Xoá index entries không còn message trên kênh (sau scanHistory).
  Future<void> reconcileToMessageIds(Set<int> validIds) async {
    final rows = await _db.query('files', columns: ['message_id']);
    for (final r in rows) {
      final id = r['message_id'] as int;
      if (!validIds.contains(id)) await delete(id);
    }
  }

  /// Journal còn tham chiếu message id tạm — bỏ để không kẹt resumePendingJournal.
  Future<void> purgeStaleJournal() async {
    for (final item in await journalPending()) {
      final mid = item.args['messageId'];
      if (mid is num && mid < 0) await journalRemove(item.id);
    }
  }

  Future<int?> getVaultChatId() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['vault_chat_id']);
    return rows.isEmpty ? null : int.parse(rows.first['value'] as String);
  }

  Future<void> setVaultChatId(int chatId) async {
    await _db.insert('kv', {'key': 'vault_chat_id', 'value': '$chatId'},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getLastVaultFolder(int chatId) async {
    final rows = await _db.query('kv',
        where: 'key = ?', whereArgs: ['last_vault_folder_$chatId']);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> setLastVaultFolder(int chatId, String path) async {
    await _db.insert('kv', {'key': 'last_vault_folder_$chatId', 'value': path},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getSaveAsDirectory() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['save_as_dir']);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> setSaveAsDirectory(String path, {String? bookmark}) async {
    await _db.insert('kv', {'key': 'save_as_dir', 'value': path},
        conflictAlgorithm: ConflictAlgorithm.replace);
    if (bookmark != null && bookmark.isNotEmpty) {
      await _db.insert('kv', {'key': 'save_as_bookmark', 'value': bookmark},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<String?> getSaveAsBookmark() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['save_as_bookmark']);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> clearSaveAsDirectory() async {
    await _db.delete('kv', where: 'key = ?', whereArgs: ['save_as_dir']);
    await _db.delete('kv', where: 'key = ?', whereArgs: ['save_as_bookmark']);
  }

  Future<int> countEntries() async {
    final count = Sqflite.firstIntValue(
      await _db.rawQuery('SELECT COUNT(*) FROM files WHERE message_id > 0'),
    );
    return count ?? 0;
  }

  Future<List<VaultEntry>> getAll() async {
    final rows = await _db.query('files', where: 'message_id > 0');
    final tagRows = await _db.rawQuery('SELECT message_id, tag FROM file_tags');
    final tagsByMsgId = <int, List<String>>{};
    for (final r in tagRows) {
      final mid = r['message_id'] as int;
      final tag = r['tag'] as String;
      (tagsByMsgId[mid] ??= []).add(tag);
    }

    return rows.map((r) {
      final id = r['message_id'] as int;
      return _rowToEntry(r, tagsByMsgId[id] ?? const []);
    }).toList();
  }

  Future<VaultEntry> _toEntry(Map<String, Object?> r) async {
    final id = r['message_id'] as int;
    final tagRows = await _db.query('file_tags', where: 'message_id = ?', whereArgs: [id]);
    final tags = tagRows.map((t) => t['tag'] as String).toList();
    return _rowToEntry(r, tags);
  }

  static VaultEntry _rowToEntry(Map<String, Object?> r, List<String> tags) {
    final id = r['message_id'] as int;
    List<VaultFilePart>? parts;
    final partsStr = r['parts'] as String?;
    if (partsStr != null && partsStr.isNotEmpty) {
      try {
        final decoded = jsonDecode(partsStr);
        parts = normalizeParts(decoded);
      } catch (_) {}
    }
    return VaultEntry(
      messageId: id,
      path: r['path'] as String,
      size: r['size'] as int,
      sha256: r['sha256'] as String,
      mtime: DateTime.parse(r['mtime'] as String),
      tags: tags,
      localPath: r['local_path'] as String?,
      parts: parts,
    );
  }

  /// Normalizes a vault folder prefix to `'/...'/` (or `'/'`), returning null
  /// when blank or omitted.
  static String? normalizeFolderPrefix(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    var path = trimmed.replaceAll(RegExp(r'/+'), '/');
    if (!path.startsWith('/')) path = '/$path';
    if (!path.endsWith('/')) path = '$path/';
    return path;
  }

  Future<List<VaultEntry>> search({
    String? query,
    List<String> tags = const [],
    String? folderPrefix,
    bool directChildrenOnly = false,
    bool namesOnly = false,
    bool includeTrash = false,
  }) async {
    final trimmedQuery = query?.trim();
    final hasQuery = trimmedQuery != null && trimmedQuery.isNotEmpty;
    if (!hasQuery && tags.isEmpty) return [];

    final folderTags = namesOnly && tags.isEmpty
        ? const <String, List<String>>{}
        : await folderTagsIndex();
    final all = await getAll();
    return _searchFilesInMemory(
      all,
      folderTags,
      query: hasQuery ? trimmedQuery : null,
      tags: tags,
      folderPrefix: folderPrefix,
      directChildrenOnly: directChildrenOnly,
      namesOnly: namesOnly,
      includeTrash: includeTrash,
    );
  }

  List<VaultEntry> _searchFilesInMemory(
    List<VaultEntry> all,
    Map<String, List<String>> folderTags, {
    String? query,
    List<String> tags = const [],
    String? folderPrefix,
    bool directChildrenOnly = false,
    bool namesOnly = false,
    bool includeTrash = false,
  }) {
    final trimmedQuery = query?.trim();
    final hasQuery = trimmedQuery != null && trimmedQuery.isNotEmpty;
    if (!hasQuery && tags.isEmpty) return [];

    Iterable<VaultEntry> candidates = all.where(
      (e) =>
          !e.isDir &&
          !isArchivedVersionPath(e.path) &&
          (includeTrash || !isInTrash(e.path)),
    );

    final normalizedPrefix = normalizeFolderPrefix(folderPrefix);
    if (normalizedPrefix != null) {
      if (directChildrenOnly) {
        candidates = candidates.where((e) => e.parent == normalizedPrefix);
      } else {
        candidates =
            candidates.where((e) => e.path.startsWith(normalizedPrefix));
      }
    }

    if (tags.isNotEmpty) {
      candidates = candidates.where((e) {
        final eff = effectiveTagsForPath(e.path, folderTags);
        return tags.every(eff.contains);
      });
    }

    var results = candidates.toList();

    if (hasQuery) {
      results = results
          .where((e) => namesOnly
              ? searchTextMatches(e.displayName, trimmedQuery)
              : entryMatchesSearch(e.path, effectiveTagsForPath(e.path, folderTags), trimmedQuery))
          .toList();
    }

    results.sort((a, b) => a.path.compareTo(b.path));
    return results;
  }

  /// Single-pass combined search returning both matching files and folders.
  Future<({List<VaultEntry> files, List<FolderSearchMatch> folders})>
      searchEntriesAndFolders({
    required String query,
    String? folderPrefix,
    bool directChildrenOnly = false,
    bool includeTrash = false,
  }) async {
    final trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) {
      return (files: const <VaultEntry>[], folders: const <FolderSearchMatch>[]);
    }
    final folderTags = await folderTagsIndex();
    final all = await getAll();
    final files = _searchFilesInMemory(
      all,
      folderTags,
      query: trimmedQuery,
      folderPrefix: folderPrefix,
      directChildrenOnly: directChildrenOnly,
      includeTrash: includeTrash,
    );
    final folders = _searchFoldersInMemory(
      all,
      folderTags,
      query: trimmedQuery,
      folderPrefix: folderPrefix,
      directChildrenOnly: directChildrenOnly,
      includeTrash: includeTrash,
    );
    return (files: files, folders: folders);
  }

  Future<List<FolderSearchMatch>> searchFolders({
    required String query,
    String? folderPrefix,
    bool directChildrenOnly = false,
    bool namesOnly = false,
    bool includeTrash = false,
  }) async {
    final trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) return const [];
    final folderTags = namesOnly
        ? const <String, List<String>>{}
        : await folderTagsIndex();
    final all = await getAll();
    return _searchFoldersInMemory(
      all,
      folderTags,
      query: trimmedQuery,
      folderPrefix: folderPrefix,
      directChildrenOnly: directChildrenOnly,
      namesOnly: namesOnly,
      includeTrash: includeTrash,
    );
  }

  List<FolderSearchMatch> _searchFoldersInMemory(
    List<VaultEntry> all,
    Map<String, List<String>> folderTags, {
    required String query,
    String? folderPrefix,
    bool directChildrenOnly = false,
    bool namesOnly = false,
    bool includeTrash = false,
  }) {
    final trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) return const [];

    final normalizedPrefix = normalizeFolderPrefix(folderPrefix);
    final epoch0 = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

    final stats = <String, ({int size, DateTime mtime})>{};
    void registerFolder(String path, {int addSize = 0, DateTime? mtime}) {
      if (path == '/' || !path.endsWith('/')) return;
      if (isArchivedVersionPath(path)) return;
      if (!includeTrash && (isTrashFolder(path) || isInTrash(path))) return;
      final prev = stats[path];
      final nextSize = (prev?.size ?? 0) + addSize;
      final candidateMtime = mtime ?? epoch0;
      final nextMtime = (prev == null || candidateMtime.isAfter(prev.mtime))
          ? candidateMtime
          : prev.mtime;
      stats[path] = (size: nextSize, mtime: nextMtime);
    }

    for (final e in all) {
      if (isArchivedVersionPath(e.path)) continue;
      if (e.isDir) {
        registerFolder(e.path, mtime: e.mtime);
      }
      var ancestor = e.parent;
      while (ancestor != '/') {
        registerFolder(
          ancestor,
          addSize: e.isDir ? 0 : e.size,
          mtime: e.isDir ? null : e.mtime,
        );
        final trimmed = ancestor.substring(0, ancestor.length - 1);
        final slash = trimmed.lastIndexOf('/');
        ancestor = slash <= 0 ? '/' : trimmed.substring(0, slash + 1);
      }
    }

    final matches = <FolderSearchMatch>[];
    for (final entry in stats.entries) {
      final path = entry.key;
      if (normalizedPrefix != null) {
        if (!path.startsWith(normalizedPrefix) || path == normalizedPrefix) {
          continue;
        }
        if (directChildrenOnly) {
          final rest = path.substring(normalizedPrefix.length);
          final slash = rest.indexOf('/');
          if (slash != rest.length - 1) continue;
        }
      }
      final trimmed = path.substring(0, path.length - 1);
      final slash = trimmed.lastIndexOf('/');
      final name = trimmed.substring(slash + 1);
      final parentPath = slash <= 0 ? '/' : trimmed.substring(0, slash + 1);

      final tagSet = <String>{};
      var tagFolder = path;
      while (!namesOnly && tagFolder != '/') {
        tagSet.addAll(folderTags[tagFolder] ?? const []);
        final t = tagFolder.substring(0, tagFolder.length - 1);
        final s = t.lastIndexOf('/');
        tagFolder = s <= 0 ? '/' : t.substring(0, s + 1);
      }
      final tags = tagSet.toList()..sort();
      // Match against the folder's own name (and tags), not ancestor path segments.
      if (!entryMatchesSearch(name, tags, trimmedQuery)) continue;

      matches.add(FolderSearchMatch(
        path: path,
        name: name,
        parentPath: parentPath,
        size: entry.value.size,
        mtime: entry.value.mtime,
      ));
    }

    matches.sort((a, b) => a.path.compareTo(b.path));
    return matches;
  }

  Future<List<String>> getSearchHistory() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['search_history']);
    if (rows.isEmpty) return const [];
    try {
      final decoded = jsonDecode(rows.first['value'] as String);
      if (decoded is! List) return const [];
      var cleaned = <String>[];
      for (var i = decoded.length - 1; i >= 0; i--) {
        final item = decoded[i];
        if (item is String) cleaned = addSearchHistory(cleaned, item);
      }
      return cleaned;
    } catch (_) {
      return const [];
    }
  }

  Future<void> setSearchHistory(List<String> items) async {
    var cleaned = <String>[];
    for (var i = items.length - 1; i >= 0; i--) {
      cleaned = addSearchHistory(cleaned, items[i]);
    }
    await _db.insert(
      'kv',
      {'key': 'search_history', 'value': jsonEncode(cleaned)},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Set<int>> getHiddenSharedVaultIds() async {
    final rows = await _db.query(
      'kv',
      where: 'key = ?',
      whereArgs: ['hidden_shared_vault_ids'],
    );
    if (rows.isEmpty) return <int>{};
    try {
      final decoded = jsonDecode(rows.first['value'] as String);
      if (decoded is! List) return <int>{};
      return decoded.whereType<num>().map((n) => n.toInt()).toSet();
    } catch (_) {
      return <int>{};
    }
  }

  Future<void> setHiddenSharedVaultIds(Set<int> ids) async {
    final sorted = ids.toList()..sort();
    await _db.insert(
      'kv',
      {'key': 'hidden_shared_vault_ids', 'value': jsonEncode(sorted)},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Map<String, int>> allTags() async {
    final folderTags = await folderTagsIndex();
    final counts = <String, int>{};
    for (final e in (await getAll()).where(
      (x) => !x.isDir && !isInTrash(x.path) && !isArchivedVersionPath(x.path),
    )) {
      for (final t in effectiveTagsForPath(e.path, folderTags)) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    final sorted = Map.fromEntries(
      counts.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
    return sorted;
  }

  Future<int> folderCountForTag(String tag) async {
    final folderTags = await folderTagsIndex();
    return folderTags.entries.where((e) => e.value.contains(tag)).length;
  }

  Future<VaultEntry?> findBySha(String sha256) async {
    final rows = await _db.query('files', where: 'sha256 = ?', whereArgs: [sha256], limit: 1);
    return rows.isEmpty ? null : _toEntry(rows.first);
  }

  Future<String?> getLocalPath(int messageId) async {
    final rows = await _db.query(
      'files',
      columns: ['local_path'],
      where: 'message_id = ?',
      whereArgs: [messageId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['local_path'] as String?;
  }

  Future<void> setLocalPath(int messageId, String? localPath) async {
    await _db.update('files', {'local_path': localPath},
        where: 'message_id = ?', whereArgs: [messageId]);
  }

  Future<void> touchLastUsed(int messageId) async {
    await _db.update('files', {'last_used': DateTime.now().toUtc().toIso8601String()},
        where: 'message_id = ?', whereArgs: [messageId]);
  }

  Future<void> setTdFileId(int messageId, int tdFileId) async {
    await _db.update('files', {'td_file_id': tdFileId},
        where: 'message_id = ?', whereArgs: [messageId]);
  }

  Future<int> getCacheLimitBytes() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['cache_limit']);
    return rows.isEmpty ? 2 * 1024 * 1024 * 1024 : int.parse(rows.first['value'] as String);
  }

  Future<void> setCacheLimitBytes(int bytes) async {
    await _db.insert('kv', {'key': 'cache_limit', 'value': '$bytes'},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<CachedFile>> getCached() async {
    final rows = await _db.query('files', where: 'local_path IS NOT NULL');
    return [
      for (final r in rows)
        CachedFile(
          messageId: r['message_id'] as int,
          size: r['size'] as int,
          lastUsed: DateTime.tryParse(r['last_used'] as String? ?? '') ?? DateTime.utc(2000),
          tdFileId: r['td_file_id'] as int?,
          localPath: r['local_path'] as String?,
        ),
    ];
  }

  Future<int> journalAdd(String op, Map<String, dynamic> args) =>
      _db.insert('journal', {'op': op, 'args': jsonEncode(args)});

  Future<List<JournalItem>> journalPending() async {
    final rows = await _db.query('journal', orderBy: 'id');
    return rows
        .map((r) => JournalItem(r['id'] as int, r['op'] as String,
            jsonDecode(r['args'] as String) as Map<String, dynamic>))
        .toList();
  }

  Future<void> journalRemove(int id) async {
    await _db.delete('journal', where: 'id = ?', whereArgs: [id]);
  }

  Future<int> getLastMessageId() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['last_message_id']);
    return rows.isEmpty ? 0 : int.parse(rows.first['value'] as String);
  }

  Future<void> setLastMessageId(int id) async {
    await _db.insert('kv', {'key': 'last_message_id', 'value': '$id'},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static const _syncCheckpointCursorKey = 'sync_checkpoint_cursor';
  static const _syncCheckpointMaxIdKey = 'sync_checkpoint_max_id';
  static const _syncCheckpointScannedKey = 'sync_checkpoint_scanned';

  Future<SyncCheckpoint?> getSyncCheckpoint() async {
    final rows = await _db.query(
      'kv',
      where: 'key IN (?, ?, ?)',
      whereArgs: [
        _syncCheckpointCursorKey,
        _syncCheckpointMaxIdKey,
        _syncCheckpointScannedKey,
      ],
    );
    if (rows.isEmpty) return null;
    final map = {for (final r in rows) r['key'] as String: r['value'] as String};
    final cursor = int.tryParse(map[_syncCheckpointCursorKey] ?? '') ?? 0;
    if (cursor <= 0) return null;
    final maxId = int.tryParse(map[_syncCheckpointMaxIdKey] ?? '') ?? 0;
    final scanned = int.tryParse(map[_syncCheckpointScannedKey] ?? '') ?? 0;
    return SyncCheckpoint(
      cursorMessageId: cursor,
      maxMessageId: maxId,
      scannedCount: scanned,
    );
  }

  Future<void> setSyncCheckpoint(SyncCheckpoint cp) async {
    await _db.transaction((tx) async {
      await tx.insert(
        'kv',
        {'key': _syncCheckpointCursorKey, 'value': '${cp.cursorMessageId}'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await tx.insert(
        'kv',
        {'key': _syncCheckpointMaxIdKey, 'value': '${cp.maxMessageId}'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await tx.insert(
        'kv',
        {'key': _syncCheckpointScannedKey, 'value': '${cp.scannedCount}'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<void> clearSyncCheckpoint() async {
    await _db.transaction((tx) async {
      await tx.delete(
        'kv',
        where: 'key IN (?, ?, ?)',
        whereArgs: [
          _syncCheckpointCursorKey,
          _syncCheckpointMaxIdKey,
          _syncCheckpointScannedKey,
        ],
      );
    });
  }

  Future<AppThemePreference> getThemePreference() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['app_theme']);
    if (rows.isEmpty) return AppThemePreference.system;
    return AppThemePreference.values.firstWhere(
      (e) => e.name == rows.first['value'],
      orElse: () => AppThemePreference.system,
    );
  }

  Future<void> setThemePreference(AppThemePreference pref) async {
    await _db.insert('kv', {'key': 'app_theme', 'value': pref.name},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String> getThemePreset() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['theme_preset']);
    if (rows.isEmpty) return kDefaultThemePresetId;
    return normalizeThemePresetId(rows.first['value'] as String?);
  }

  Future<void> setThemePreset(String presetId) async {
    final normalized = normalizeThemePresetId(presetId);
    await _db.insert('kv', {'key': 'theme_preset', 'value': normalized},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<AppLocale> getLocale() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['app_locale']);
    if (rows.isEmpty) return AppLocale.vi;
    return AppLocale.values.firstWhere(
      (e) => e.name == rows.first['value'],
      orElse: () => AppLocale.vi,
    );
  }

  Future<void> setLocale(AppLocale locale) async {
    await _db.insert('kv', {'key': 'app_locale', 'value': locale.name},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<bool> getAutoResumeTransfers() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['auto_resume_transfers']);
    if (rows.isEmpty) return true;
    return rows.first['value'] == '1';
  }

  Future<void> setAutoResumeTransfers(bool enabled) async {
    await _db.insert('kv', {'key': 'auto_resume_transfers', 'value': enabled ? '1' : '0'},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<int> getMaxConcurrentTransfers() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['max_concurrent_transfers']);
    if (rows.isEmpty) return 2;
    final parsed = int.tryParse(rows.first['value'] as String);
    if (parsed == null) return 2;
    return parsed.clamp(1, 20);
  }

  Future<void> setMaxConcurrentTransfers(int value) async {
    final clamped = value.clamp(1, 20);
    await _db.insert('kv', {'key': 'max_concurrent_transfers', 'value': '$clamped'},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getSkippedUpdateVersion() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['skipped_update_version']);
    if (rows.isEmpty) return null;
    final val = (rows.first['value'] as String).trim();
    return val.isEmpty ? null : val;
  }

  Future<void> setSkippedUpdateVersion(String? version) async {
    final trimmed = version?.trim() ?? '';
    if (trimmed.isEmpty) {
      await _db.delete('kv', where: 'key = ?', whereArgs: ['skipped_update_version']);
      return;
    }
    await _db.insert('kv', {'key': 'skipped_update_version', 'value': trimmed},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getAcknowledgedUpdateVersion() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['acknowledged_update_version']);
    if (rows.isEmpty) return null;
    final val = (rows.first['value'] as String).trim();
    return val.isEmpty ? null : val;
  }

  Future<void> setAcknowledgedUpdateVersion(String? version) async {
    final trimmed = version?.trim() ?? '';
    if (trimmed.isEmpty) {
      await _db.delete('kv', where: 'key = ?', whereArgs: ['acknowledged_update_version']);
      return;
    }
    await _db.insert('kv', {'key': 'acknowledged_update_version', 'value': trimmed},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<bool> getAutoCheckUpdates() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['auto_check_updates']);
    if (rows.isEmpty) return true;
    return rows.first['value'] == '1';
  }

  Future<void> setAutoCheckUpdates(bool enabled) async {
    await _db.insert('kv', {'key': 'auto_check_updates', 'value': enabled ? '1' : '0'},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<String>> getVisibleTabIds() async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: ['visible_tab_ids']);
    if (rows.isEmpty) return AppTabSettings.defaultVisibleTabIds;
    try {
      final decoded = jsonDecode(rows.first['value'] as String);
      return AppTabSettings.normalizeVisibleTabIds(decoded);
    } catch (_) {
      return AppTabSettings.defaultVisibleTabIds;
    }
  }

  Future<void> setVisibleTabIds(List<String> tabIds) async {
    final normalized = AppTabSettings.normalizeVisibleTabIds(tabIds);
    await _db.insert(
      'kv',
      {'key': 'visible_tab_ids', 'value': jsonEncode(normalized)},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int> transferAdd({
    required TransferKind kind,
    required String label,
    String? localPath,
    String? destPath,
    int? messageId,
    int size = 0,
  }) async {
    return _db.insert('transfers', {
      'kind': kind.name,
      'label': label,
      'status': 'queued',
      'local_path': localPath,
      'dest_path': destPath,
      'message_id': messageId,
      'size': size,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> transferUpdate(int id, {String? status, String? error}) async {
    final patch = <String, Object?>{};
    if (status != null) patch['status'] = status;
    if (error != null) patch['error'] = error;
    if (patch.isEmpty) return;
    await _db.update('transfers', patch, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> transferRemove(int id) async {
    await _db.delete('transfers', where: 'id = ?', whereArgs: [id]);
  }

  Future<List<PendingTransfer>> transfersPending() async {
    final rows = await _db.query('transfers', orderBy: 'id');
    return rows.map(_toPendingTransfer).toList();
  }

  PendingTransfer _toPendingTransfer(Map<String, Object?> r) {
    return PendingTransfer(
      id: r['id'] as int,
      kind: TransferKind.values.byName(r['kind'] as String),
      label: r['label'] as String,
      status: r['status'] as String,
      localPath: r['local_path'] as String?,
      destPath: r['dest_path'] as String?,
      messageId: r['message_id'] as int?,
      size: r['size'] as int? ?? 0,
      error: r['error'] as String?,
      createdAt: DateTime.parse(r['created_at'] as String),
    );
  }

  /// Inserts or replaces an offline file metadata record keyed by `(chatId, messageId)`.
  Future<void> upsertOfflineFile(OfflineFileRecord record) async {
    await _db.insert(
      'offline_files',
      record.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Returns the offline file metadata for `(chatId, messageId)`, or null if not pinned offline.
  Future<OfflineFileRecord?> getOfflineFile(int chatId, int messageId) async {
    final rows = await _db.query(
      'offline_files',
      where: 'chat_id = ? AND message_id = ?',
      whereArgs: [chatId, messageId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return OfflineFileRecord.fromMap(rows.first);
  }

  /// Lists all offline files joined with optional reading progress, newest activity first.
  Future<List<OfflineFileWithProgress>> listOfflineFilesWithProgress() async {
    final rows = await _db.rawQuery('''
      SELECT
        of.chat_id AS of_chat_id,
        of.message_id AS of_message_id,
        of.vault_title AS of_vault_title,
        of.vault_path AS of_vault_path,
        of.display_name AS of_display_name,
        of.offline_path AS of_offline_path,
        of.size AS of_size,
        of.sha256 AS of_sha256,
        of.kind AS of_kind,
        of.is_encrypted AS of_is_encrypted,
        of.downloaded_at AS of_downloaded_at,
        rp.kind AS rp_kind,
        rp.position_int AS rp_position_int,
        rp.secondary_int AS rp_secondary_int,
        rp.total_int AS rp_total_int,
        rp.progress_fraction AS rp_progress_fraction,
        rp.updated_at AS rp_updated_at
      FROM offline_files of
      LEFT JOIN reading_progress rp
        ON rp.chat_id = of.chat_id AND rp.message_id = of.message_id
      ORDER BY COALESCE(rp.updated_at, of.downloaded_at) DESC
    ''');

    return rows.map((r) {
      final chatId = r['of_chat_id'];
      final messageId = r['of_message_id'];
      final file = OfflineFileRecord.fromMap({
        'chat_id': chatId,
        'message_id': messageId,
        'vault_title': r['of_vault_title'],
        'vault_path': r['of_vault_path'],
        'display_name': r['of_display_name'],
        'offline_path': r['of_offline_path'],
        'size': r['of_size'],
        'sha256': r['of_sha256'],
        'kind': r['of_kind'],
        'is_encrypted': r['of_is_encrypted'],
        'downloaded_at': r['of_downloaded_at'],
      });
      final updatedAt = r['rp_updated_at'];
      final progress = updatedAt == null
          ? null
          : ReadingProgress.fromMap({
              'chat_id': chatId,
              'message_id': messageId,
              'kind': r['rp_kind'],
              'position_int': r['rp_position_int'],
              'secondary_int': r['rp_secondary_int'],
              'total_int': r['rp_total_int'],
              'progress_fraction': r['rp_progress_fraction'],
              'updated_at': updatedAt,
            });
      return OfflineFileWithProgress(file: file, progress: progress);
    }).toList();
  }

  /// Removes an offline file row while preserving any saved reading progress.
  Future<void> removeOfflineFileRecord(int chatId, int messageId) async {
    await _db.delete(
      'offline_files',
      where: 'chat_id = ? AND message_id = ?',
      whereArgs: [chatId, messageId],
    );
  }

  /// Updates only the local friendly `display_name` for an offline file row.
  Future<void> renameOfflineDisplayName(
    int chatId,
    int messageId,
    String newDisplayName,
  ) async {
    await _db.update(
      'offline_files',
      {'display_name': newDisplayName},
      where: 'chat_id = ? AND message_id = ?',
      whereArgs: [chatId, messageId],
    );
  }

  /// Returns the total byte size across all currently pinned offline files.
  Future<int> totalOfflineBytes() async {
    final total = Sqflite.firstIntValue(
      await _db.rawQuery('SELECT COALESCE(SUM(size), 0) FROM offline_files'),
    );
    return total ?? 0;
  }

  /// Inserts or replaces reading/playback progress for `(chatId, messageId)`.
  Future<void> upsertReadingProgress(ReadingProgress progress) async {
    await _db.insert(
      'reading_progress',
      progress.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Returns saved reading/playback progress for `(chatId, messageId)`, if any.
  Future<ReadingProgress?> getReadingProgress(int chatId, int messageId) async {
    final rows = await _db.query(
      'reading_progress',
      where: 'chat_id = ? AND message_id = ?',
      whereArgs: [chatId, messageId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ReadingProgress.fromMap(rows.first);
  }

  /// Returns the persisted reader preferences, defaulting to 16.0pt and system theme.
  Future<ReaderPreferences> getReaderPreferences() async {
    final rows = await _db.query(
      'kv',
      where: 'key IN (?, ?)',
      whereArgs: ['reader_font_size', 'reader_surface_theme'],
    );
    var fontSize = ReaderPreferences.defaultFontSize;
    var theme = ReaderSurfaceTheme.system;
    for (final row in rows) {
      final key = row['key'] as String;
      final value = row['value'] as String;
      if (key == 'reader_font_size') {
        final parsed = double.tryParse(value);
        if (parsed != null && parsed.isFinite) {
          fontSize = parsed
              .clamp(
                ReaderPreferences.minFontSize,
                ReaderPreferences.maxFontSize,
              )
              .toDouble();
        }
      } else if (key == 'reader_surface_theme') {
        theme = parseReaderSurfaceTheme(value);
      }
    }
    return ReaderPreferences(fontSize: fontSize, theme: theme);
  }

  /// Persists reader font size (clamped) and surface theme into `kv`.
  Future<void> setReaderPreferences(ReaderPreferences prefs) async {
    final clampedSize = prefs.fontSize
        .clamp(ReaderPreferences.minFontSize, ReaderPreferences.maxFontSize)
        .toDouble();
    await _db.transaction((tx) async {
      await tx.insert(
        'kv',
        {'key': 'reader_font_size', 'value': '$clampedSize'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await tx.insert(
        'kv',
        {'key': 'reader_surface_theme', 'value': prefs.theme.name},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  /// Returns the persisted pro video player preferences.
  Future<VideoPlayerPreferences> getVideoPlayerPreferences() async {
    final rows = await _db.query(
      'kv',
      where: 'key = ?',
      whereArgs: ['video_player_prefs_v1'],
      limit: 1,
    );
    if (rows.isEmpty) return const VideoPlayerPreferences();
    try {
      final decoded = jsonDecode(rows.first['value'] as String);
      if (decoded is Map<String, dynamic>) {
        return VideoPlayerPreferences.fromJson(decoded);
      }
    } on FormatException {
      // Fall back to defaults on corrupted JSON.
    }
    return const VideoPlayerPreferences();
  }

  /// Persists pro video player preferences into `kv`.
  Future<void> setVideoPlayerPreferences(VideoPlayerPreferences prefs) async {
    await _db.insert(
      'kv',
      {
        'key': 'video_player_prefs_v1',
        'value': jsonEncode(prefs.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Loads persisted YouTube quick-sync preferences along with whether the
  /// stored JSON was corrupted and needs user confirmation.
  Future<({YoutubeQuickPrefs? prefs, bool corrupted})>
      loadYoutubeQuickPrefs() async {
    final rows = await _db.query(
      'kv',
      where: 'key = ?',
      whereArgs: ['youtube_quick_prefs_v1'],
      limit: 1,
    );
    if (rows.isEmpty) return (prefs: null, corrupted: false);
    final raw = rows.first['value'];
    if (raw is! String) return (prefs: null, corrupted: true);
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final parsed = YoutubeQuickPrefs.fromJson(decoded);
        return (prefs: parsed, corrupted: parsed == null);
      }
    } on FormatException {
      return (prefs: null, corrupted: true);
    }
    return (prefs: null, corrupted: true);
  }

  /// Returns the persisted YouTube quick-sync preferences, or `null` if absent/corrupt.
  Future<YoutubeQuickPrefs?> getYoutubeQuickPrefs() async =>
      (await loadYoutubeQuickPrefs()).prefs;

  /// Persists YouTube quick-sync preferences into `kv`.
  Future<void> setYoutubeQuickPrefs(YoutubeQuickPrefs prefs) async {
    await _db.insert(
      'kv',
      {
        'key': 'youtube_quick_prefs_v1',
        'value': jsonEncode(prefs.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Returns the set of YouTube video IDs present as direct children of
  /// [destFolder] matching the exact target encryption suffix (`.mp4` or
  /// `.mp4.tvenc`) using the `idx_files_path` index.
  Future<Set<String>> findYoutubeVideoIdsInFolder(
    String destFolder, {
    required bool encryptEnabled,
  }) async {
    final prefix = normalizeYoutubeDestFolder(destFolder);
    // Range scan on idx_files_path: '/' (0x2F) followed by '0' (0x30).
    final upperBound = '${prefix.substring(0, prefix.length - 1)}0';
    final rows = await _db.query(
      'files',
      columns: ['path'],
      where: 'path >= ? AND path < ?',
      whereArgs: [prefix, upperBound],
    );
    final suffix = encryptEnabled ? '.mp4.tvenc' : '.mp4';
    final idRe = RegExp(r'\[([\w\-]{6,})\]' + RegExp.escape(suffix) + r'$');
    final ids = <String>{};
    for (final row in rows) {
      final path = row['path'];
      if (path is! String || !path.startsWith(prefix)) continue;
      final rest = path.substring(prefix.length);
      if (rest.isEmpty || rest.contains('/')) continue;
      final m = idRe.firstMatch(rest);
      if (m != null) ids.add(m.group(1)!);
    }
    return ids;
  }

  /// Returns the last active owned vault chat ID stored in `kv`, or `null`.
  Future<int?> getLastActiveVaultChatId() async {
    final rows = await _db.query(
      'kv',
      where: 'key = ?',
      whereArgs: ['last_active_vault_chat_id'],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final raw = rows.first['value'];
    if (raw is! String) return null;
    return int.tryParse(raw.trim());
  }

  /// Persists the last active owned vault chat ID into `kv`.
  Future<void> setLastActiveVaultChatId(int chatId) async {
    await _db.insert(
      'kv',
      {
        'key': 'last_active_vault_chat_id',
        'value': '$chatId',
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> upsertYoutubePlaylist(YoutubePlaylistRecord record) async {
    await _db.insert(
      'youtube_playlists',
      record.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<YoutubePlaylistRecord>> listYoutubePlaylists() async {
    final rows = await _db.query(
      'youtube_playlists',
      orderBy: 'created_at DESC',
    );
    return rows.map(YoutubePlaylistRecord.fromRow).toList(growable: false);
  }

  Future<YoutubePlaylistRecord?> getYoutubePlaylist(String playlistId) async {
    final rows = await _db.query(
      'youtube_playlists',
      where: 'playlist_id = ?',
      whereArgs: [playlistId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return YoutubePlaylistRecord.fromRow(rows.first);
  }

  Future<void> deleteYoutubePlaylist(String playlistId) async {
    await _db.transaction((tx) async {
      await tx.delete(
        'youtube_synced_videos',
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
      );
      await tx.delete(
        'youtube_playlists',
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
      );
    });
  }

  Future<void> upsertYoutubeSyncedVideo(YoutubeSyncedVideoRecord record) async {
    await _db.insert(
      'youtube_synced_videos',
      record.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<YoutubeSyncedVideoRecord>> listYoutubeSyncedVideos(
    String playlistId,
  ) async {
    final rows = await _db.query(
      'youtube_synced_videos',
      where: 'playlist_id = ?',
      whereArgs: [playlistId],
      orderBy: 'synced_at DESC, video_id ASC',
    );
    return rows.map(YoutubeSyncedVideoRecord.fromRow).toList(growable: false);
  }

  Future<Set<String>> getSyncedYoutubeVideoIds(String playlistId) async {
    final rows = await _db.query(
      'youtube_synced_videos',
      columns: ['video_id'],
      where: 'playlist_id = ? AND status = ?',
      whereArgs: [playlistId, YoutubeSyncedVideoStatus.synced.name],
    );
    return {for (final r in rows) r['video_id'] as String};
  }

  Future<({int synced, int failed, int skipped})> countYoutubeSyncedVideos(
    String playlistId,
  ) async {
    final rows = await _db.rawQuery(
      '''
      SELECT status, COUNT(*) AS cnt
      FROM youtube_synced_videos
      WHERE playlist_id = ?
      GROUP BY status
      ''',
      [playlistId],
    );
    var synced = 0;
    var failed = 0;
    var skipped = 0;
    for (final r in rows) {
      final cnt = (r['cnt'] as num?)?.toInt() ?? 0;
      switch (r['status'] as String?) {
        case 'synced':
          synced = cnt;
        case 'failed':
          failed = cnt;
        case 'skipped':
          skipped = cnt;
      }
    }
    return (synced: synced, failed: failed, skipped: skipped);
  }

  static const String _kYoutubePendingQueueKey = 'youtube_pending_queue';

  Future<List<YoutubeSyncRequest>> loadYoutubePendingQueue() async {
    final rows = await _db.query(
      'kv',
      where: 'key = ?',
      whereArgs: [_kYoutubePendingQueueKey],
    );
    if (rows.isEmpty) return const [];
    try {
      final decoded = jsonDecode(rows.first['value'] as String);
      if (decoded is! List) {
        await _db.delete(
          'kv',
          where: 'key = ?',
          whereArgs: [_kYoutubePendingQueueKey],
        );
        return const [];
      }
      final out = <YoutubeSyncRequest>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final parsed = YoutubeSyncRequest.fromJson(item);
          if (parsed != null) out.add(parsed);
        }
      }
      return out;
    } catch (_) {
      await _db.delete(
        'kv',
        where: 'key = ?',
        whereArgs: [_kYoutubePendingQueueKey],
      );
      return const [];
    }
  }

  Future<void> saveYoutubePendingQueue(List<YoutubeSyncRequest> requests) async {
    if (requests.isEmpty) {
      await _db.delete(
        'kv',
        where: 'key = ?',
        whereArgs: [_kYoutubePendingQueueKey],
      );
      return;
    }
    await _db.insert(
      'kv',
      {
        'key': _kYoutubePendingQueueKey,
        'value': jsonEncode([for (final r in requests) r.toJson()]),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
