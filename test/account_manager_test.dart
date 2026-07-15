import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/account_manager.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('account_manager_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('AccountManager starts with no accounts, can add and switch', () async {
    final manager = AccountManager(tempDir.path);
    expect(manager.accounts, isEmpty);
    expect(manager.activeAccountId, isNull);

    final acct = manager.addOrUpdateAccount(null, name: 'Test Account');
    expect(acct.id, isNotEmpty);
    expect(manager.activeAccountId, acct.id);
    expect(manager.accounts.length, 1);

    final acct2 = manager.addOrUpdateAccount(null, name: 'Second Account');
    expect(manager.accounts.length, 2);
    expect(manager.activeAccountId, acct.id); // first remains active

    manager.setActiveAccount(acct2.id);
    expect(manager.activeAccountId, acct2.id);

    manager.deleteAccount(acct2.id);
    expect(manager.accounts.length, 1);
    expect(manager.activeAccountId, acct.id); // falls back to first
  });

  test('migrates legacy data to default account', () {
    // Create legacy data
    final tdDir = Directory(p.join(tempDir.path, 'td'))..createSync();
    final dbFile = File(p.join(tempDir.path, 'index.db'))..createSync();
    
    final manager = AccountManager(tempDir.path);
    
    expect(manager.accounts.length, 1);
    expect(manager.activeAccountId, 'default');
    expect(manager.accounts.first.name, 'Legacy Account');
    
    // Verify files were moved
    expect(tdDir.existsSync(), isFalse);
    expect(dbFile.existsSync(), isFalse);
    expect(Directory(p.join(tempDir.path, 'accounts', 'default', 'td')).existsSync(), isTrue);
    expect(File(p.join(tempDir.path, 'accounts', 'default', 'index.db')).existsSync(), isTrue);
  });

  test('saves and loads from JSON', () {
    final manager1 = AccountManager(tempDir.path);
    final acct = manager1.addOrUpdateAccount('user_123', name: 'Saved Account');
    expect(acct.id, 'user_123');
    expect(manager1.activeAccountId, 'user_123');
    
    final manager2 = AccountManager(tempDir.path);
    expect(manager2.accounts.length, 1);
    expect(manager2.activeAccountId, 'user_123');
    expect(manager2.accounts.first.name, 'Saved Account');
  });
}
