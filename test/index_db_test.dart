import 'helpers/test_db.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/settings/app_settings.dart';

VaultEntry f(int id, String path, {List<String> tags = const [], String sha = 'h'}) =>
    VaultEntry(messageId: id, path: path, size: 1, sha256: sha, mtime: DateTime.utc(2026), tags: tags);

void main() {
  late IndexDb db;
  late String dbPath;

  setUp(() async {
    sqfliteFfiInit();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
  });

  tearDown(() async {
    await db.close();
    await deleteTestDb(dbPath);
  });

  test('upsert and getAll', () async {
    await db.upsert(VaultEntry.dirMarker(messageId: 1, path: '/x/', tags: ['t']));
    await db.upsert(f(2, '/b.txt'));
    final all = await db.getAll();
    expect(all.length, 2);
    expect(all.firstWhere((e) => e.messageId == 1).tags, ['t']);
  });

  test('upsert same messageId replaces', () async {
    await db.upsert(f(1, '/a.txt'));
    await db.upsert(f(1, '/renamed.txt'));
    final all = await db.getAll();
    expect(all.single.path, '/renamed.txt');
  });

  test('delete removes entry', () async {
    await db.upsert(f(1, '/a.txt'));
    await db.setFolderTags('/', ['x']);
    await db.delete(1);
    expect(await db.getAll(), isEmpty);
    expect((await db.folderTagsIndex())['/'], ['x']);
  });

  test('search by name matches path segments', () async {
    await db.upsert(f(1, '/Truyện/One Piece/tập-01.pdf'));
    await db.upsert(f(2, '/khác.txt'));
    final r = await db.search(query: 'one piece');
    expect(r.single.messageId, 1);
  });

  test('search matches Vietnamese without diacritics', () async {
    await db.upsert(f(1, '/Truyện/One Piece/tập-01.pdf'));
    await db.upsert(f(2, '/khác.txt'));
    expect((await db.search(query: 'truyen')).single.messageId, 1);
    expect((await db.search(query: 'tap')).single.messageId, 1);
    expect((await db.search(query: 'truyện')).single.messageId, 1);
  });

  test('search matches NFD path and inherited folder tags', () async {
    final dacNfd = 'd${String.fromCharCode(0x103)}${String.fromCharCode(0x301)}c';
    await db.upsert(f(1, '/Sách/$dacNfd Nhân Tâm.pdf'));
    await db.upsert(f(2, '/Sách/other.pdf'));
    await db.setFolderTags('/Sách/', ['Đắc nhân tâm']);
    expect((await db.search(query: 'Dac')).length, 2);
  });

  test('search filters by folder tags with AND', () async {
    await db.upsert(f(1, '/f1/a.pdf'));
    await db.setFolderTags('/f1/', ['manga', 'đã đọc']);
    await db.upsert(f(2, '/f2/b.pdf'));
    await db.setFolderTags('/f2/', ['manga']);
    final r = await db.search(tags: ['manga', 'đã đọc']);
    expect(r.single.messageId, 1);
  });

  test('allTags returns tag with file counts from folder tags', () async {
    await db.upsert(f(1, '/f1/a.pdf'));
    await db.setFolderTags('/f1/', ['manga']);
    await db.upsert(f(2, '/f2/b.pdf'));
    await db.setFolderTags('/f2/', ['manga', 'hay']);
    final tags = await db.allTags();
    expect(tags['manga'], 2);
    expect(tags['hay'], 1);
  });

  test('findBySha finds duplicate', () async {
    await db.upsert(f(1, '/a.pdf', sha: 'dup'));
    final hit = await db.findBySha('dup');
    expect(hit!.messageId, 1);
    expect(await db.findBySha('none'), isNull);
  });

  test('localPath set and cleared', () async {
    await db.upsert(f(1, '/a.pdf'));
    await db.setLocalPath(1, '/tmp/cache/a.pdf');
    expect((await db.getAll()).single.localPath, '/tmp/cache/a.pdf');
    await db.setLocalPath(1, null);
    expect((await db.getAll()).single.localPath, isNull);
  });

  test('touchLastUsed and getCached', () async {
    await db.upsert(f(1, '/a.pdf'));
    await db.setLocalPath(1, '/tmp/a.pdf');
    await db.touchLastUsed(1);
    final cached = await db.getCached();
    expect(cached.single.messageId, 1);
  });

  test('journal add, list, remove', () async {
    final id = await db.journalAdd('editCaption', {'messageId': 9, 'newPath': '/x'});
    final pending = await db.journalPending();
    expect(pending.single.op, 'editCaption');
    expect(pending.single.args['messageId'], 9);
    await db.journalRemove(id);
    expect(await db.journalPending(), isEmpty);
  });

  test('rekeyMessageId moves dir marker row and tags to new message id', () async {
    await db.upsert(VaultEntry.dirMarker(messageId: -100, path: '/a/', tags: ['x']));
    await db.rekeyMessageId(-100, 42);
    final all = await db.getAll();
    expect(all.single.messageId, 42);
    expect(all.single.path, '/a/');
    expect(all.single.tags, ['x']);
    expect((await db.folderTagsIndex())['/a/'], ['x']);
  });

  test('deleteTemporaryMessageIds removes negative ids', () async {
    await db.upsert(f(-999, '/stale.txt'));
    await db.upsert(f(1, '/ok.txt'));
    await db.deleteTemporaryMessageIds();
    final all = await db.getAll();
    expect(all.length, 1);
    expect(all.single.messageId, 1);
  });

  test('purgeStaleJournal removes journal with temp message ids', () async {
    await db.journalAdd('editCaption', {'messageId': -5, 'caption': 'x'});
    await db.journalAdd('editCaption', {'messageId': 9, 'caption': 'y'});
    await db.purgeStaleJournal();
    final pending = await db.journalPending();
    expect(pending.length, 1);
    expect(pending.single.args['messageId'], 9);
  });

  test('reconcileToMessageIds removes stale rows', () async {
    await db.upsert(f(1, '/a.txt'));
    await db.upsert(f(99, '/ghost.txt'));
    await db.reconcileToMessageIds({1, 2, 3});
    final all = await db.getAll();
    expect(all.map((e) => e.messageId), [1]);
  });

  test('vault chat id persists in kv', () async {
    await db.setVaultChatId(-100123);
    expect(await db.getVaultChatId(), -100123);
  });

  test('save as directory and bookmark persist in kv', () async {
    await db.setSaveAsDirectory('/Volumes/Disk/Save', bookmark: 'Ym9vaw==');
    expect(await db.getSaveAsDirectory(), '/Volumes/Disk/Save');
    expect(await db.getSaveAsBookmark(), 'Ym9vaw==');
    await db.clearSaveAsDirectory();
    expect(await db.getSaveAsDirectory(), isNull);
    expect(await db.getSaveAsBookmark(), isNull);
  });

  test('lastMessageId persists', () async {
    expect(await db.getLastMessageId(), 0);
    await db.setLastMessageId(555);
    expect(await db.getLastMessageId(), 555);
  });

  test('allTagNames returns distinct sorted tags', () async {
    await db.setFolderTags('/a/', ['manga', 'Kiếm Hiệp']);
    await db.setFolderTags('/b/', ['manga', 'hay']);
    expect(await db.allTagNames(), ['Kiếm Hiệp', 'hay', 'manga']);
  });

  test('theme and locale persist in kv', () async {
    await db.setThemePreference(AppThemePreference.dark);
    await db.setLocale(AppLocale.en);
    expect(await db.getThemePreference(), AppThemePreference.dark);
    expect(await db.getLocale(), AppLocale.en);
  });

  test('auto resume transfers persists in kv', () async {
    expect(await db.getAutoResumeTransfers(), isTrue);
    await db.setAutoResumeTransfers(false);
    expect(await db.getAutoResumeTransfers(), isFalse);
  });

  test('transfers add list update remove', () async {
    final id = await db.transferAdd(
      kind: TransferKind.upload,
      label: 'a.txt',
      localPath: '/tmp/a.txt',
      destPath: '/a.txt',
      size: 10,
    );
    final pending = await db.transfersPending();
    expect(pending.single.label, 'a.txt');
    await db.transferUpdate(id, status: 'failed', error: 'net');
    expect((await db.transfersPending()).single.status, 'failed');
    await db.transferRemove(id);
    expect(await db.transfersPending(), isEmpty);
  });

  test('setFolderTags and renameFolderTagsPath', () async {
    await db.setFolderTags('/x/', ['a', 'b']);
    await db.setFolderTags('/x/sub/', ['c']);
    await db.renameFolderTagsPath('/x/', '/y/');
    final index = await db.folderTagsIndex();
    expect(index['/y/'], ['a', 'b']);
    expect(index['/y/sub/'], ['c']);
    expect(index.containsKey('/x/'), isFalse);
  });

  test('renameTagName and deleteTagName affect folder_tags', () async {
    await db.setFolderTags('/a/', ['old', 'keep']);
    await db.setFolderTags('/b/', ['old']);
    await db.renameTagName('old', 'new');
    var index = await db.folderTagsIndex();
    expect(index['/a/'], containsAll(['new', 'keep']));
    expect(index['/b/'], ['new']);
    await db.deleteTagName('new');
    index = await db.folderTagsIndex();
    expect(index['/a/'], ['keep']);
    expect(index.containsKey('/b/'), isFalse);
  });

  test('upsert and getAll preserve multi-part parts', () async {
    final entry = VaultEntry(
      messageId: 888,
      path: '/large_video.mp4',
      size: 5000000000,
      sha256: 'abc123hash',
      mtime: DateTime.utc(2026, 9, 1),
      parts: const [
        VaultFilePart(messageId: 888, offset: 0, size: 2500000000),
        VaultFilePart(messageId: 889, offset: 2500000000, size: 2500000000),
      ],
    );
    await db.upsert(entry);
    final all = await db.getAll();
    final retrieved = all.firstWhere((e) => e.messageId == 888);
    expect(retrieved.parts, isNotNull);
    expect(retrieved.parts!.length, 2);
    expect(retrieved.parts![0].messageId, 888);
    expect(retrieved.parts![0].offset, 0);
    expect(retrieved.parts![1].messageId, 889);
    expect(retrieved.parts![1].offset, 2500000000);
  });

  test('upsert preserves existing localPath, lastUsed, and tdFileId when incoming localPath is null', () async {
    await db.upsert(f(50, '/docs/file.pdf'));
    await db.setLocalPath(50, '/tmp/cache/file.pdf');
    await db.touchLastUsed(50);
    await db.setTdFileId(50, 777);

    // Simulate scanHistory or renameFile upserting updated metadata without localPath
    await db.upsert(f(50, '/docs/renamed.pdf'));

    final entry = (await db.getAll()).singleWhere((e) => e.messageId == 50);
    expect(entry.path, '/docs/renamed.pdf');
    expect(entry.localPath, '/tmp/cache/file.pdf');

    final cached = await db.getCached();
    expect(cached.single.messageId, 50);
    expect(cached.single.tdFileId, 777);
    expect(cached.single.lastUsed.year, greaterThanOrEqualTo(2026));
  });

  test('renameFolderTagsPath treats underscore and percent literally', () async {
    await db.setFolderTags('/my_dir/', ['tag1']);
    await db.setFolderTags('/myXdir/', ['tag2']);
    await db.setFolderTags('/100%/', ['tag3']);
    await db.setFolderTags('/100abc/', ['tag4']);

    await db.renameFolderTagsPath('/my_dir/', '/renamed/');
    await db.renameFolderTagsPath('/100%/', '/pct/');

    final index = await db.folderTagsIndex();
    expect(index['/renamed/'], ['tag1']);
    expect(index['/myXdir/'], ['tag2']);
    expect(index['/pct/'], ['tag3']);
    expect(index['/100abc/'], ['tag4']);
  });

  test('maxConcurrentTransfers defaults to 2 and persists clamped 1..20', () async {
    expect(await db.getMaxConcurrentTransfers(), 2);
    await db.setMaxConcurrentTransfers(4);
    expect(await db.getMaxConcurrentTransfers(), 4);
    await db.setMaxConcurrentTransfers(99);
    expect(await db.getMaxConcurrentTransfers(), 20);
    await db.setMaxConcurrentTransfers(0);
    expect(await db.getMaxConcurrentTransfers(), 1);
  });

  test('themePreset defaults to drive and normalizes persisted values', () async {
    expect(await db.getThemePreset(), 'drive');
    await db.setThemePreset('violet');
    expect(await db.getThemePreset(), 'violet');
    await db.setThemePreset('unknown_preset');
    expect(await db.getThemePreset(), 'drive');
  });

  test('v1 to v4 migration migrates root and nested file tags accurately', () async {
    final v1Path = nextTestDbPath();
    final raw = await databaseFactoryFfi.openDatabase(
      v1Path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (rawDb, _) async {
          await rawDb.execute('''
            CREATE TABLE files(
              message_id INTEGER PRIMARY KEY,
              path TEXT NOT NULL,
              size INTEGER NOT NULL,
              sha256 TEXT NOT NULL,
              mtime TEXT NOT NULL,
              local_path TEXT,
              last_used TEXT,
              td_file_id INTEGER
            )''');
          await rawDb.execute('''
            CREATE TABLE file_tags(
              message_id INTEGER NOT NULL,
              tag TEXT NOT NULL,
              PRIMARY KEY(message_id, tag)
            )''');
          await rawDb.execute('CREATE TABLE journal(id INTEGER PRIMARY KEY AUTOINCREMENT, op TEXT NOT NULL, args TEXT NOT NULL)');
          await rawDb.execute('CREATE TABLE kv(key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          await rawDb.insert('files', {
            'message_id': 1,
            'path': '/rootfile.pdf',
            'size': 10,
            'sha256': 'a',
            'mtime': '2026-01-01T00:00:00Z',
          });
          await rawDb.insert('files', {
            'message_id': 2,
            'path': '/Docs/Sub/nested.pdf',
            'size': 10,
            'sha256': 'b',
            'mtime': '2026-01-01T00:00:00Z',
          });
          await rawDb.insert('file_tags', {'message_id': 1, 'tag': 'root_tag'});
          await rawDb.insert('file_tags', {'message_id': 2, 'tag': 'sub_tag'});
        },
      ),
    );
    await raw.close();

    final upgraded = await IndexDb.open(databaseFactoryFfi, v1Path);
    final tags = await upgraded.folderTagsIndex();
    expect(tags['/'], ['root_tag']);
    expect(tags['/Docs/Sub/'], ['sub_tag']);
    await upgraded.close();
    await deleteTestDb(v1Path);
  });

  test('update kv preferences persist and clear cleanly', () async {
    expect(await db.getAutoCheckUpdates(), isTrue);
    expect(await db.getSkippedUpdateVersion(), isNull);
    expect(await db.getAcknowledgedUpdateVersion(), isNull);

    await db.setAutoCheckUpdates(false);
    await db.setSkippedUpdateVersion('1.2.0');
    await db.setAcknowledgedUpdateVersion('1.1.0');
    expect(await db.getAutoCheckUpdates(), isFalse);
    expect(await db.getSkippedUpdateVersion(), '1.2.0');
    expect(await db.getAcknowledgedUpdateVersion(), '1.1.0');

    await db.setSkippedUpdateVersion(null);
    await db.setAcknowledgedUpdateVersion('   ');
    expect(await db.getSkippedUpdateVersion(), isNull);
    expect(await db.getAcknowledgedUpdateVersion(), isNull);
  });

  test('visibleTabIds defaults, persists order, and normalizes invalid lists', () async {
    expect(
      await db.getVisibleTabIds(),
      ['vault', 'downloads', 'shared', 'settings'],
    );
    await db.setVisibleTabIds(['transfers', 'vault', 'unknown', 'vault']);
    expect(await db.getVisibleTabIds(), ['transfers', 'vault']);

    // Lists with fewer than 2 valid IDs fall back to defaultVisibleTabIds.
    await db.setVisibleTabIds(['vault']);
    expect(
      await db.getVisibleTabIds(),
      ['vault', 'downloads', 'shared', 'settings'],
    );
  });

  test('searchFolders finds nested folders, excludes trash and archived versions, and persists search history', () async {
    await db.upsert(VaultEntry(
      messageId: 1,
      path: '/Manga/Wind_Breaker/Vol_01.cbz',
      size: 100,
      sha256: 's1',
      mtime: DateTime.utc(2026, 12, 20),
    ));
    await db.upsert(VaultEntry(
      messageId: 2,
      path: '/Rác/Wind_Breaker_Old/Vol_01.cbz',
      size: 50,
      sha256: 's2',
      mtime: DateTime.utc(2026, 12, 19),
    ));
    await db.upsert(VaultEntry(
      messageId: 3,
      path: '/.televault-versions/v1/gdrive/changed/1-a/Wind_Breaker/Vol_01.cbz',
      size: 200,
      sha256: 's3',
      mtime: DateTime.utc(2026, 12, 21),
    ));

    final matches = await db.searchFolders(query: 'win breaker');
    expect(matches.map((m) => m.path), ['/Manga/Wind_Breaker/']);
    expect(matches.single.name, 'Wind_Breaker');
    expect(matches.single.parentPath, '/Manga/');
    expect(matches.single.size, 100);

    // Searching parent folder name should NOT flood with unrelated child folders.
    final parentOnly = await db.searchFolders(query: 'Manga');
    expect(parentOnly.map((m) => m.path), ['/Manga/']);

    final combined = await db.searchEntriesAndFolders(query: 'win breaker');
    expect(combined.folders.map((m) => m.path), ['/Manga/Wind_Breaker/']);
    expect(combined.files.map((e) => e.messageId), [1]);

    expect(await db.getSearchHistory(), isEmpty);
    await db.setSearchHistory(['Wind Breaker', 'One Piece', 'wind breaker']);
    expect(await db.getSearchHistory(), ['Wind Breaker', 'One Piece']);

    expect(await db.getHiddenSharedVaultIds(), isEmpty);
    await db.setHiddenSharedVaultIds({-100200, -100300});
    expect(await db.getHiddenSharedVaultIds(), {-100200, -100300});
  });

  test('upsertBatch inserts files and dir markers in one transaction and preserves local metadata', () async {
    await db.upsert(f(1, '/a.txt'));
    await db.setLocalPath(1, '/cache/a.txt');
    await db.touchLastUsed(1);
    await db.setTdFileId(1, 777);

    // Empty batch is a safe no-op
    await db.upsertBatch(const []);

    await db.upsertBatch([
      VaultEntry(
        messageId: 1,
        path: '/a-renamed.txt',
        size: 10,
        sha256: 'ha',
        mtime: DateTime.utc(2026, 2),
      ),
      VaultEntry(
        messageId: 2,
        path: '/b.txt',
        size: 20,
        sha256: 'hb',
        mtime: DateTime.utc(2026, 2),
      ),
      VaultEntry.dirMarker(messageId: 3, path: '/docs/', tags: ['work', 'pdf']),
      // Duplicate messageId in the same batch: last wins and preserves metadata
      VaultEntry(
        messageId: 2,
        path: '/b-v2.txt',
        size: 25,
        sha256: 'hb2',
        mtime: DateTime.utc(2026, 3),
        localPath: '/cache/b.txt',
      ),
      VaultEntry(
        messageId: 2,
        path: '/b-v3.txt',
        size: 30,
        sha256: 'hb3',
        mtime: DateTime.utc(2026, 4),
      ),
    ]);

    final all = {for (final e in await db.getAll()) e.messageId: e};
    expect(all.keys, {1, 2, 3});
    expect(all[1]!.path, '/a-renamed.txt');
    expect(all[1]!.localPath, '/cache/a.txt');
    expect(all[2]!.path, '/b-v3.txt');
    expect(all[2]!.size, 30);
    expect(all[2]!.localPath, '/cache/b.txt');
    expect(all[3]!.isDir, isTrue);
    expect(all[3]!.tags.toSet(), {'pdf', 'work'});

    final cached = {for (final c in await db.getCached()) c.messageId: c};
    expect(cached[1]!.tdFileId, 777);
    expect(cached[1]!.localPath, '/cache/a.txt');
    expect(cached[2]!.localPath, '/cache/b.txt');

    final folderTags = await db.folderTagsIndex();
    expect(folderTags['/docs/'], ['pdf', 'work']);
  });

  test('sync checkpoint persists and clears in kv', () async {
    expect(await db.getSyncCheckpoint(), isNull);

    await db.setSyncCheckpoint(const SyncCheckpoint(
      cursorMessageId: 4200,
      maxMessageId: 9900,
      scannedCount: 500,
    ));
    final cp = await db.getSyncCheckpoint();
    expect(cp, isNotNull);
    expect(cp!.cursorMessageId, 4200);
    expect(cp.maxMessageId, 9900);
    expect(cp.scannedCount, 500);

    // cursorMessageId <= 0 is treated as absent
    await db.setSyncCheckpoint(const SyncCheckpoint(
      cursorMessageId: 0,
      maxMessageId: 9900,
      scannedCount: 500,
    ));
    expect(await db.getSyncCheckpoint(), isNull);

    await db.setSyncCheckpoint(const SyncCheckpoint(
      cursorMessageId: 1234,
      maxMessageId: 5678,
      scannedCount: 100,
    ));
    await db.clearSyncCheckpoint();
    expect(await db.getSyncCheckpoint(), isNull);
  });

  test('getLocalPath returns local_path for messageId or null when absent', () async {
    expect(await db.getLocalPath(999), isNull);
    await db.upsert(f(42, '/docs/a.pdf'));
    expect(await db.getLocalPath(42), isNull);
    await db.setLocalPath(42, '/tmp/a.pdf');
    expect(await db.getLocalPath(42), '/tmp/a.pdf');
  });
}
