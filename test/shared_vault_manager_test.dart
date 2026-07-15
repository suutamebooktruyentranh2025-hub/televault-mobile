import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:televault/models/caption_codec.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/shared_vault_manager.dart';
import 'package:televault/services/transfer_service.dart';

import 'helpers/scripted_td.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    sqfliteFfiInit();
    tempDir = Directory.systemTemp.createTempSync('shared_vault_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('starts with empty discovered vaults', () {
    final td = ScriptedTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    expect(manager.discoveredVaults, isEmpty);
  });

  test('discover populates vault list', () async {
    final td = ScriptedTd();
    td.responses['getChats'] = [
      {'chat_ids': [200]},
    ];
    td.responses['getChat'] = [
      {'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1 storage'},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();
    expect(manager.discoveredVaults.length, 1);
    expect(manager.discoveredVaults[0].chatId, 200);
    expect(manager.discoveredVaults[0].title, 'Friend Vault');
    await manager.dispose();
  });

  test('scanVault creates per-vault DB directory', () async {
    final td = ScriptedTd();
    td.responses['getChats'] = [
      {'chat_ids': [200]},
    ];
    td.responses['getChat'] = [
      {'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1 storage'},
    ];
    // getChatHistory for scan — return empty to finish immediately
    td.responses['getChatHistory'] = [
      {'@type': 'messages', 'messages': []},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();
    await manager.scanVault(200);

    final dbDir = Directory('${tempDir.path}/shared-vaults/200');
    expect(dbDir.existsSync(), isTrue);
    await manager.dispose();
  });

  test('getListing returns empty for unscanned vault', () async {
    final td = ScriptedTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    final listing = await manager.getListing(999, '/');
    expect(listing.folders, isEmpty);
    expect(listing.files, isEmpty);
    await manager.dispose();
  });

  test('getFileCount returns 0 for unknown vault', () async {
    final td = ScriptedTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    expect(await manager.getFileCount(999), 0);
    await manager.dispose();
  });

  test('dispose cleans up all instances', () async {
    final td = ScriptedTd();
    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.dispose();
    expect(manager.discoveredVaults, isEmpty);
  });

  test('discover retains disk-cached shared vaults even when omitted from getChats', () async {
    // Create a local shared vault folder on disk for chatId 300
    final diskVaultDir = Directory('${tempDir.path}/shared-vaults/300');
    diskVaultDir.createSync(recursive: true);

    final td = ScriptedTd();
    // getChats does not return 300
    td.responses['getChats'] = [
      {'chat_ids': <int>[]},
    ];
    // But getChat verifies it
    td.responses['getChat'] = [
      {'id': 300, 'title': 'Cached Vault 300', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 30}},
    ];
    td.responses['getSupergroupFullInfo'] = [
      {'description': '#televault-v1 storage'},
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.discover();
    expect(manager.discoveredVaults.any((v) => v.chatId == 300), isTrue);
    await manager.dispose();
  });

  test('vaultServiceFor uses shared chatId and saves localPath to shared vault DB', () async {
    final tmp = File('${tempDir.path}/shared_file.bin')..writeAsBytesSync([9, 8, 7]);
    final digest = sha256.convert([9, 8, 7]).toString();
    final entry = VaultEntry(
      messageId: 77,
      path: '/shared.bin',
      size: 3,
      sha256: digest,
      mtime: DateTime.utc(2026),
    );
    final td = ScriptedTd();
    td.responses['getChatHistory'] = [
      {
        '@type': 'messages',
        'messages': [
          {
            '@type': 'message',
            'id': 77,
            'chat_id': 200,
            'content': {
              '@type': 'messageDocument',
              'document': {'document': {'id': 770}},
              'caption': {'text': encodeCaption(entry)},
            },
          },
        ],
      },
      {'@type': 'messages', 'messages': []},
    ];
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 77,
        'chat_id': 200,
        'content': {
          '@type': 'messageDocument',
          'document': {'document': {'id': 770}},
        },
      },
    ];
    td.responses['getFile'] = [
      {
        '@type': 'file',
        'id': 770,
        'size': 3,
        'local': {'is_downloading_completed': true, 'path': tmp.path},
      },
    ];

    final manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
    await manager.scanVault(200);

    final queue = TransferQueue(maxConcurrent: 1);
    final sharedVault = manager.vaultServiceFor(200, queue);
    expect(sharedVault, isNotNull);
    expect(sharedVault!.chatId, 200);

    final (_, done) = sharedVault.enqueueDownload(entry);
    await done;

    final getMsg = td.sent.singleWhere((r) => r['@type'] == 'getMessage');
    expect(getMsg['chat_id'], 200);
    expect(await sharedVault.readLocalPath(77), tmp.path);
    expect(manager.dbFor(200), isNotNull);

    queue.dispose();
    await manager.dispose();
  });
}
