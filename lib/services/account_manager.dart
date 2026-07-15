import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

class AccountInfo {
  final String id;
  final String name;

  const AccountInfo({required this.id, required this.name});

  factory AccountInfo.fromJson(Map<String, dynamic> json) {
    return AccountInfo(
      id: json['id'] as String,
      name: json['name'] as String,
    );
  }

  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

class AccountManagerState {
  String? activeId;
  final Map<String, AccountInfo> accounts;

  AccountManagerState({this.activeId, required this.accounts});

  factory AccountManagerState.fromJson(Map<String, dynamic> json) {
    final accMap = json['accounts'] as Map<String, dynamic>? ?? {};
    final accounts = accMap.map(
      (k, v) => MapEntry(k, AccountInfo.fromJson(v as Map<String, dynamic>)),
    );
    return AccountManagerState(
      activeId: json['activeId'] as String?,
      accounts: accounts,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'activeId': activeId,
      'accounts': accounts.map((k, v) => MapEntry(k, v.toJson())),
    };
  }
}

class AccountManager {
  final String userDataPath;
  late final String accountsFile;
  late AccountManagerState state;
  final _uuid = const Uuid();

  AccountManager(this.userDataPath) {
    accountsFile = p.join(userDataPath, 'accounts.json');
    state = _load();
  }

  AccountManagerState _load() {
    try {
      final file = File(accountsFile);
      if (!file.existsSync()) {
        _migrateLegacyData();
      }
      if (file.existsSync()) {
        final raw = file.readAsStringSync();
        return AccountManagerState.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (e) {
      // ignore
    }
    return AccountManagerState(accounts: {});
  }

  void _migrateLegacyData() {
    try {
      final oldTd = Directory(p.join(userDataPath, 'td'));
      final oldDb = File(p.join(userDataPath, 'index.db'));
      
      if (oldTd.existsSync() || oldDb.existsSync()) {
        final defaultPath = Directory(p.join(userDataPath, 'accounts', 'default'));
        defaultPath.createSync(recursive: true);
        
        if (oldTd.existsSync()) oldTd.renameSync(p.join(defaultPath.path, 'td'));
        if (oldDb.existsSync()) oldDb.renameSync(p.join(defaultPath.path, 'index.db'));
        
        final migratedState = AccountManagerState(
          activeId: 'default',
          accounts: {
            'default': const AccountInfo(id: 'default', name: 'Legacy Account'),
          },
        );
        File(accountsFile).writeAsStringSync(jsonEncode(migratedState.toJson()));
      }
    } catch (e) {
      // ignore
    }
  }

  void _save() {
    try {
      Directory(userDataPath).createSync(recursive: true);
      File(accountsFile).writeAsStringSync(jsonEncode(state.toJson()));
    } catch (e) {
      // ignore
    }
  }

  String? get activeAccountId => state.activeId;

  List<AccountInfo> get accounts => state.accounts.values.toList();

  AccountInfo addOrUpdateAccount(String? id, {required String name}) {
    final accountId = id ?? _uuid.v4();
    final account = AccountInfo(id: accountId, name: name);
    state.accounts[accountId] = account;
    state.activeId ??= accountId;
    _save();
    return account;
  }

  bool setActiveAccount(String id) {
    if (state.accounts.containsKey(id)) {
      state.activeId = id;
      _save();
      return true;
    }
    return false;
  }

  bool deleteAccount(String id) {
    if (state.accounts.containsKey(id)) {
      state.accounts.remove(id);
      if (state.activeId == id) {
        state.activeId = state.accounts.isNotEmpty ? state.accounts.keys.first : null;
      }
      _save();
      return true;
    }
    return false;
  }
}
