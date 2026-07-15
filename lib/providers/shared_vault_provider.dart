import 'dart:async';
import 'package:flutter/foundation.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../services/shared_vault_manager.dart';
import '../services/telegram/channel_service.dart';

class SharedVaultProvider extends ChangeNotifier {
  final SharedVaultManager manager;

  int? _activeVaultId;
  String _currentFolder = '/';
  List<String> _folders = [];
  List<VaultEntry> _files = [];
  Map<String, FolderStats> _folderStats = const {};
  bool _loading = false;
  bool _scanning = false;
  String? _error;
  VaultSortField _sortField = VaultSortField.name;
  SortDirection _sortDirection = SortDirection.ascending;
  bool _disposed = false;
  int _loadGeneration = 0;

  StreamSubscription<void>? _changesSub;

  SharedVaultProvider(this.manager) {
    _changesSub = manager.changes.stream.listen((_) {
      if (!_loading && _activeVaultId != null) {
        unawaited(_refreshListingFromDb());
      }
    });
    // Auto-discover on init if not already discovered
    if (manager.discoveredVaults.isEmpty) {
      discover();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _changesSub?.cancel();
    super.dispose();
  }

  List<SharedVaultInfo> get vaults => manager.discoveredVaults;
  int? get activeVaultId => _activeVaultId;
  SharedVaultInfo? get activeVault {
    if (_activeVaultId == null) return null;
    return vaults.cast<SharedVaultInfo?>().firstWhere(
          (v) => v?.chatId == _activeVaultId,
          orElse: () => null,
        );
  }

  String get currentFolder => _currentFolder;
  List<String> get folders => _folders;
  List<VaultEntry> get files => _files;
  Map<String, FolderStats> get folderStats => _folderStats;
  bool get loading => _loading;
  bool get scanning => _scanning;
  String? get error => _error;
  VaultSortField get sortField => _sortField;
  SortDirection get sortDirection => _sortDirection;

  List<Map<String, String>> get breadcrumbs {
    final label = activeVault?.title ?? 'Shared Vault';
    if (_currentFolder == '/') return [{'label': label, 'path': '/'}];
    final parts = _currentFolder.split('/').where((s) => s.isNotEmpty).toList();
    final crumbs = <Map<String, String>>[{'label': label, 'path': '/'}];
    for (var i = 0; i < parts.length; i++) {
      crumbs.add({
        'label': parts[i],
        'path': '/${parts.sublist(0, i + 1).join('/')}/',
      });
    }
    return crumbs;
  }

  Future<void> discover() async {
    _scanning = true;
    _error = null;
    notifyListeners();
    try {
      await manager.discover();
    } catch (e) {
      if (!_disposed) _error = e.toString();
    } finally {
      if (!_disposed) {
        _scanning = false;
        notifyListeners();
      }
    }
  }

  Future<void> openVault(int chatId) async {
    if (_activeVaultId == chatId) return;
    _activeVaultId = chatId;
    _currentFolder = '/';
    _folders = [];
    _files = [];
    _folderStats = const {};
    _error = null;
    notifyListeners();
    await _loadListing();
  }

  void closeVault() {
    _loadGeneration++;
    _activeVaultId = null;
    _currentFolder = '/';
    _folders = [];
    _files = [];
    _folderStats = const {};
    _error = null;
    notifyListeners();
  }

  Future<void> goTo(String folder) async {
    if (_currentFolder == folder) return;
    _currentFolder = folder;
    _error = null;
    notifyListeners();
    await _loadListing();
  }

  Future<void> goUp() async {
    if (_currentFolder == '/') return;
    final trimmed = _currentFolder.substring(0, _currentFolder.length - 1);
    final parent = trimmed.substring(0, trimmed.lastIndexOf('/') + 1);
    await goTo(parent);
  }

  void toggleSort(VaultSortField field) {
    if (_sortField == field) {
      _sortDirection = _sortDirection == SortDirection.ascending
          ? SortDirection.descending
          : SortDirection.ascending;
    } else {
      _sortField = field;
      _sortDirection = SortDirection.ascending;
    }
    _refreshListingFromDb();
  }

  Future<void> _readFromDb(int id, String folder, int gen) async {
    final listing = await manager.getListing(
      id,
      folder,
      sortField: _sortField,
      sortDirection: _sortDirection,
    );
    final allEntries = await manager.getAllEntries(id);
    if (gen != _loadGeneration || _activeVaultId != id || _disposed) return;
    _folders = listing.folders;
    _files = listing.files;
    _folderStats = computeSubfolderStats(allEntries, folder);
  }

  Future<void> _refreshListingFromDb() async {
    final id = _activeVaultId;
    if (id == null || _disposed) return;
    final gen = _loadGeneration;
    try {
      await _readFromDb(id, _currentFolder, gen);
    } catch (e) {
      if (!_disposed) _error = e.toString();
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _loadListing() async {
    final id = _activeVaultId;
    if (id == null) return;
    final gen = ++_loadGeneration;
    final folder = _currentFolder;

    _loading = true;
    _scanning = true;
    _error = null;
    notifyListeners();

    try {
      await manager.scanVault(id);
      if (gen != _loadGeneration || _activeVaultId != id || _disposed) return;
      _scanning = false;
      await _readFromDb(id, folder, gen);
    } catch (e) {
      if (gen == _loadGeneration && !_disposed) {
        _error = e.toString();
      }
    } finally {
      if (gen == _loadGeneration && _activeVaultId == id && !_disposed) {
        _loading = false;
        _scanning = false;
        notifyListeners();
      }
    }
  }

  Future<void> rescanActiveVault({void Function(int scanned)? onProgress}) async {
    final id = _activeVaultId;
    if (id == null) return;
    final gen = ++_loadGeneration;
    final folder = _currentFolder;

    _loading = true;
    _scanning = true;
    _error = null;
    notifyListeners();

    try {
      await manager.forceRescanVault(id, onProgress: onProgress);
      if (gen != _loadGeneration || _activeVaultId != id || _disposed) return;
      await _readFromDb(id, folder, gen);
    } catch (e) {
      if (gen == _loadGeneration && !_disposed) {
        _error = e.toString();
      }
    } finally {
      if (gen == _loadGeneration && _activeVaultId == id && !_disposed) {
        _loading = false;
        _scanning = false;
        notifyListeners();
      }
    }
  }
}
