import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/youtube_sync_models.dart';
import 'package:televault/services/index_db.dart';

import 'helpers/test_db.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('filename and folder sanitization preserve videoId and strip illegal chars', () {
    expect(sanitizeYoutubeName('A/B:C*D?"E<F>G|H   '), 'A B C D E F G H');
    expect(
      defaultYoutubePlaylistFolder('Series: Tap 1/10'),
      '/YouTube/Series Tap 1 10/',
    );
    expect(normalizeYoutubeDestFolder('YouTube/My List'), '/YouTube/My List/');
    expect(
      buildYoutubeVideoFileName('Video: Demo', 'abc_123'),
      'Video Demo [abc_123].mp4',
    );
  });

  test('v5 to v6 migration adds youtube tables without losing existing data', () async {
    final path = nextTestDbPath();
    addTearDown(() => deleteTestDb(path));

    final v5 = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 5,
        onCreate: (db, _) async {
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
          await db.execute('CREATE TABLE file_tags(message_id INTEGER NOT NULL, tag TEXT NOT NULL, PRIMARY KEY(message_id, tag))');
          await db.execute('CREATE TABLE folder_tags(folder_path TEXT NOT NULL, tag TEXT NOT NULL, PRIMARY KEY(folder_path, tag))');
          await db.execute('CREATE TABLE journal(id INTEGER PRIMARY KEY AUTOINCREMENT, op TEXT NOT NULL, args TEXT NOT NULL)');
          await db.execute('CREATE TABLE kv(key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          await db.execute('CREATE TABLE transfers(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, label TEXT NOT NULL, status TEXT NOT NULL DEFAULT \'queued\', local_path TEXT, dest_path TEXT, message_id INTEGER, size INTEGER NOT NULL DEFAULT 0, error TEXT, created_at TEXT NOT NULL)');
          await db.execute('CREATE TABLE offline_files(chat_id INTEGER NOT NULL, message_id INTEGER NOT NULL, vault_title TEXT NOT NULL, vault_path TEXT NOT NULL, display_name TEXT NOT NULL, offline_path TEXT NOT NULL, size INTEGER NOT NULL, sha256 TEXT NOT NULL, kind TEXT NOT NULL, is_encrypted INTEGER NOT NULL DEFAULT 0, downloaded_at TEXT NOT NULL, PRIMARY KEY(chat_id, message_id))');
          await db.execute('CREATE TABLE reading_progress(chat_id INTEGER NOT NULL, message_id INTEGER NOT NULL, kind TEXT NOT NULL, position_int INTEGER NOT NULL DEFAULT 0, secondary_int INTEGER NOT NULL DEFAULT 0, total_int INTEGER NOT NULL DEFAULT 0, progress_fraction REAL NOT NULL DEFAULT 0.0, updated_at TEXT NOT NULL, PRIMARY KEY(chat_id, message_id))');
          await db.insert('kv', {'key': 'keep', 'value': 'yes'});
        },
      ),
    );
    await v5.close();

    final db = await IndexDb.open(databaseFactoryFfi, path);
    addTearDown(db.close);

    final pl = YoutubePlaylistRecord(
      playlistId: 'PL123',
      url: 'https://www.youtube.com/playlist?list=PL123',
      title: 'My Playlist',
      author: 'Author',
      destFolder: '/YouTube/My Playlist/',
      targetChatId: -1001,
      createdAt: DateTime.utc(2026, 12, 31),
    );
    expect(pl.encryptEnabled, isFalse);
    expect(pl.preferredQuality, 1080);

    await db.upsertYoutubePlaylist(pl);
    final loaded = await db.getYoutubePlaylist('PL123');
    expect(loaded, isNotNull);
    expect(loaded!.title, 'My Playlist');
    expect(loaded.encryptEnabled, isFalse);

    await db.upsertYoutubeSyncedVideo(YoutubeSyncedVideoRecord(
      playlistId: 'PL123',
      videoId: 'vid1',
      title: 'Ep 1',
      vaultPath: '/YouTube/My Playlist/Ep 1 [vid1].mp4',
      messageId: 10,
      status: YoutubeSyncedVideoStatus.synced,
      syncedAt: DateTime.utc(2026, 12, 31),
    ));
    await db.upsertYoutubeSyncedVideo(const YoutubeSyncedVideoRecord(
      playlistId: 'PL123',
      videoId: 'vid2',
      title: 'Ep 2',
      vaultPath: '/YouTube/My Playlist/Ep 2 [vid2].mp4',
      status: YoutubeSyncedVideoStatus.failed,
      error: 'network',
    ));

    expect(await db.getSyncedYoutubeVideoIds('PL123'), {'vid1'});
    final counts = await db.countYoutubeSyncedVideos('PL123');
    expect(counts.synced, 1);
    expect(counts.failed, 1);
    expect(counts.skipped, 0);

    await db.deleteYoutubePlaylist('PL123');
    expect(await db.getYoutubePlaylist('PL123'), isNull);
    expect(await db.listYoutubeSyncedVideos('PL123'), isEmpty);
  });

  test('YoutubeQuickPrefs persists independently per account DB and detects corruption', () async {
    final pathA = nextTestDbPath();
    final pathB = nextTestDbPath();
    addTearDown(() async {
      await deleteTestDb(pathA);
      await deleteTestDb(pathB);
    });

    final dbA = await IndexDb.open(databaseFactoryFfi, pathA);
    final dbB = await IndexDb.open(databaseFactoryFfi, pathB);
    addTearDown(dbA.close);
    addTearDown(dbB.close);

    expect(await dbA.getYoutubeQuickPrefs(), isNull);
    final emptyLoad = await dbA.loadYoutubeQuickPrefs();
    expect(emptyLoad.prefs, isNull);
    expect(emptyLoad.corrupted, isFalse);

    const prefsA = YoutubeQuickPrefs(
      targetChatId: -100111,
      preferredQuality: 720,
      encryptEnabled: true,
      customVideoFolder: '/Custom/Videos/',
    );
    expect(prefsA.resolveVideoFolder(), '/Custom/Videos/');
    expect(prefsA.resolvePlaylistFolder('My Show'), '/YouTube/My Show/');

    const prefsB = YoutubeQuickPrefs(
      targetChatId: -100222,
      preferredQuality: 1080,
      encryptEnabled: false,
      customPlaylistFolder: '/Archive/PL/',
    );
    expect(prefsB.resolveVideoFolder(), kYoutubeSingleVideosFolder);
    expect(prefsB.resolvePlaylistFolder('Any'), '/Archive/PL/');

    await dbA.setYoutubeQuickPrefs(prefsA);
    await dbB.setYoutubeQuickPrefs(prefsB);

    final loadedA = await dbA.getYoutubeQuickPrefs();
    final loadedB = await dbB.getYoutubeQuickPrefs();
    expect(loadedA, prefsA);
    expect(loadedB, prefsB);

    // Corrupt raw kv value directly and re-open IndexDb to confirm corruption flag
    final raw = await databaseFactoryFfi.openDatabase(pathA);
    await raw.insert(
      'kv',
      {'key': 'youtube_quick_prefs_v1', 'value': '{not-json'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await raw.close();

    final reopenedA = await IndexDb.open(databaseFactoryFfi, pathA);
    addTearDown(reopenedA.close);
    final corrupt = await reopenedA.loadYoutubeQuickPrefs();
    expect(corrupt.prefs, isNull);
    expect(corrupt.corrupted, isTrue);
  });

  test('findYoutubeVideoIdsInFolder matches exact parent dir and encryption mode', () async {
    final path = nextTestDbPath();
    addTearDown(() => deleteTestDb(path));
    final db = await IndexDb.open(databaseFactoryFfi, path);
    addTearDown(db.close);

    final t = DateTime.utc(2027, 1, 1);
    for (final e in [
      VaultEntry(messageId: 1, path: '/YouTube/Mix/Clip A [vidA01].mp4', size: 10, sha256: '', mtime: t),
      VaultEntry(messageId: 2, path: '/YouTube/Mix/Clip B [vidB02].mp4.tvenc', size: 10, sha256: '', mtime: t),
      VaultEntry(messageId: 3, path: '/YouTube/Mix2/Clip C [vidC03].mp4', size: 10, sha256: '', mtime: t),
      VaultEntry(messageId: 4, path: '/YouTube/Mix/Sub/Clip D [vidD04].mp4', size: 10, sha256: '', mtime: t),
    ]) {
      await db.upsert(e);
    }

    expect(
      await db.findYoutubeVideoIdsInFolder('/YouTube/Mix/', encryptEnabled: false),
      {'vidA01'},
    );
    expect(
      await db.findYoutubeVideoIdsInFolder('/YouTube/Mix/', encryptEnabled: true),
      {'vidB02'},
    );
    expect(
      await db.findYoutubeVideoIdsInFolder('/YouTube/Mix2/', encryptEnabled: false),
      {'vidC03'},
    );
  });
}
