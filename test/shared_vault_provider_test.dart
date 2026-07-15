import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:televault/models/caption_codec.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/providers/shared_vault_provider.dart';
import 'package:televault/services/shared_vault_manager.dart';

import 'helpers/scripted_td.dart';

void main() {
  late Directory tempDir;
  late SharedVaultManager manager;
  late ScriptedTd td;

  setUp(() {
    sqfliteFfiInit();
    tempDir = Directory.systemTemp.createTempSync('shared_vault_provider_test_');
    td = ScriptedTd();
    manager = SharedVaultManager(
      td: td,
      ownChatId: 100,
      userDataPath: tempDir.path,
      dbFactory: databaseFactoryFfi,
    );
  });

  tearDown(() async {
    await manager.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('discovers on init', () async {
    td.responses['getChats'] = [{'chat_ids': [200]}];
    td.responses['getChat'] = [{'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}}];
    td.responses['getSupergroupFullInfo'] = [{'description': '#televault-v1 storage'}];

    final provider = SharedVaultProvider(manager);
    expect(provider.scanning, isTrue);
    
    await Future.delayed(Duration.zero); // yield for discover
    
    expect(provider.scanning, isFalse);
    expect(provider.vaults.length, 1);
    expect(provider.vaults[0].title, 'Friend Vault');
    
    provider.dispose();
  });

  test('openVault sets active vault and loads listing', () async {
    td.responses['getChats'] = [{'chat_ids': [200]}];
    td.responses['getChat'] = [{'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}}];
    td.responses['getSupergroupFullInfo'] = [{'description': '#televault-v1 storage'}];
    td.responses['getChatHistory'] = [{'@type': 'messages', 'messages': []}];

    final provider = SharedVaultProvider(manager);
    await Future.delayed(Duration.zero);
    
    await provider.openVault(200);
    
    expect(provider.activeVaultId, 200);
    expect(provider.activeVault?.title, 'Friend Vault');
    expect(provider.currentFolder, '/');
    expect(provider.loading, isFalse);
    expect(provider.folders, isEmpty);
    
    provider.dispose();
  });

  test('goTo navigates folders and updates breadcrumbs', () async {
    td.responses['getChats'] = [{'chat_ids': [200]}];
    td.responses['getChat'] = [{'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}}];
    td.responses['getSupergroupFullInfo'] = [{'description': '#televault-v1 storage'}];
    td.responses['getChatHistory'] = [{'@type': 'messages', 'messages': []}];

    final provider = SharedVaultProvider(manager);
    await Future.delayed(Duration.zero);
    await provider.openVault(200);
    
    await provider.goTo('/pictures/');
    expect(provider.currentFolder, '/pictures/');
    
    final crumbs = provider.breadcrumbs;
    expect(crumbs.length, 2);
    expect(crumbs[0]['label'], 'Friend Vault');
    expect(crumbs[0]['path'], '/');
    expect(crumbs[1]['label'], 'pictures');
    expect(crumbs[1]['path'], '/pictures/');
    
    await provider.goUp();
    expect(provider.currentFolder, '/');
    
    provider.dispose();
  });

  test('toggleSort cycles directions and updates list', () async {
    td.responses['getChats'] = [{'chat_ids': [200]}];
    td.responses['getChat'] = [{'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}}];
    td.responses['getSupergroupFullInfo'] = [{'description': '#televault-v1 storage'}];
    td.responses['getChatHistory'] = [{'@type': 'messages', 'messages': []}];

    final provider = SharedVaultProvider(manager);
    await Future.delayed(Duration.zero);
    await provider.openVault(200);
    
    expect(provider.sortField, VaultSortField.name);
    expect(provider.sortDirection, SortDirection.ascending);
    
    provider.toggleSort(VaultSortField.name);
    expect(provider.sortDirection, SortDirection.descending);
    
    provider.toggleSort(VaultSortField.size);
    expect(provider.sortField, VaultSortField.size);
    expect(provider.sortDirection, SortDirection.ascending);
    
    provider.dispose();
  });

  test('exposes folderStats and does not re-enter scanVault on changes emission', () async {
    final mtime = DateTime.utc(2026, 7, 1);
    final e = VaultEntry(
      messageId: 10,
      path: '/Comics/Vol1.cbz',
      size: 4096,
      sha256: 'abc',
      mtime: mtime,
    );
    td.responses['getChats'] = [{'chat_ids': [200]}];
    td.responses['getChat'] = [{'id': 200, 'title': 'Friend Vault', 'type': {'@type': 'chatTypeSupergroup', 'is_channel': true, 'supergroup_id': 20}}];
    td.responses['getSupergroupFullInfo'] = [{'description': '#televault-v1 storage'}];
    td.responses['getChatHistory'] = [
      {
        '@type': 'messages',
        'messages': [
          {
            '@type': 'message',
            'id': 10,
            'chat_id': 200,
            'content': {
              '@type': 'messageDocument',
              'document': {'document': {'id': 99}},
              'caption': {'text': encodeCaption(e)},
            },
          },
        ],
      },
      {'@type': 'messages', 'messages': []},
    ];

    final provider = SharedVaultProvider(manager);
    await Future.delayed(Duration.zero);
    await provider.openVault(200);

    expect(provider.folders, ['Comics']);
    expect(provider.folderStats['Comics']?.size, 4096);
    expect(provider.folderStats['Comics']?.mtime, mtime);
    final historyCountBefore = td.sent.where((r) => r['@type'] == 'getChatHistory').length;

    manager.changes.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final historyCountAfter = td.sent.where((r) => r['@type'] == 'getChatHistory').length;
    expect(historyCountAfter, historyCountBefore);

    provider.dispose();
  });

  test('captures error cleanly when discover fails', () async {
    td.throwOn['getChats'] = Exception('network offline');
    final provider = SharedVaultProvider(manager);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(provider.scanning, isFalse);
    expect(provider.error, contains('network offline'));

    provider.dispose();
  });
}
