import 'package:flutter/foundation.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../services/index_db.dart';

class VaultProvider extends ChangeNotifier {
  final IndexDb db;
  String currentFolder = '/';
  List<VaultEntry> _all = [];
  FolderListing listing = const FolderListing([], []);
  List<StoryFolder> _stories = const [];
  final expandedFolders = <String>{};

  VaultProvider(this.db);

  List<VaultEntry> get allEntries => _all;

  List<String> get breadcrumbs =>
      ['/', ...currentFolder.split('/').where((s) => s.isNotEmpty)];

  List<VaultTreeRow> get treeRows => buildVisibleTreeRows(_all, expandedFolders);

  void toggleFolderExpanded(String folderPath) {
    if (expandedFolders.contains(folderPath)) {
      expandedFolders.remove(folderPath);
    } else {
      expandedFolders.add(folderPath);
    }
    notifyListeners();
  }

  void expandAll() {
    expandedFolders
      ..clear()
      ..addAll(_allFolderPaths(_all));
    notifyListeners();
  }

  static Set<String> _allFolderPaths(List<VaultEntry> all) {
    final paths = <String>{};
    for (final e in all) {
      if (e.isDir) paths.add(e.path);
      var path = e.parent;
      while (path != '/') {
        paths.add(path);
        final trimmed = path.substring(0, path.length - 1);
        path = trimmed.substring(0, trimmed.lastIndexOf('/') + 1);
      }
    }
    return paths;
  }

  void collapseAll() {
    expandedFolders.clear();
    notifyListeners();
  }

  BrowseScope scope = BrowseScope.folders;
  bool _disposed = false;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void setScope(BrowseScope s) {
    if (scope == s) return;
    scope = s;
    _updateListing();
    _safeNotify();
  }

  void _updateListing() {
    switch (scope) {
      case BrowseScope.folders:
        listing = listFolder(_all, currentFolder);
        _stories = const [];
      case BrowseScope.stories:
        _stories = listStoryFolders(_all);
        listing = listStories(_all);
      case BrowseScope.files:
        listing = listFlatFiles(_all);
        _stories = const [];
    }
  }

  Future<void> refresh() async {
    _all = await db.getAll();
    if (_disposed) return;
    _updateListing();
    _safeNotify();
  }

  List<StoryFolder> sortedStories(VaultSortField field, SortDirection direction) {
    return sortStoryFolders(_stories, field: field, direction: direction);
  }

  FolderListing sortedListing(VaultSortField field, SortDirection direction) {
    if (scope == BrowseScope.files) {
      final sortedFiles = sortVaultEntries(listing.files, field: field, direction: direction);
      return FolderListing(const [], sortedFiles);
    }
    if (scope == BrowseScope.stories) {
      final sortedFolders = [...listing.folders]..sort((a, b) {
        final c = a.compareTo(b);
        return direction == SortDirection.ascending ? c : -c;
      });
      return FolderListing(sortedFolders, const []);
    }
    return sortFolderListing(listing, _all, currentFolder, field: field, direction: direction);
  }

  Future<void> openFolder(String name) async {
    if (scope == BrowseScope.stories) {
      final story = _stories.where((s) => s.name == name).firstOrNull;
      currentFolder = story?.path ?? '/$name/';
      scope = BrowseScope.folders;
    } else {
      currentFolder = '$currentFolder$name/';
    }
    _updateListing();
    _safeNotify();
  }

  Future<void> goUp() async {
    if (currentFolder == '/') return;
    final trimmed = currentFolder.substring(0, currentFolder.length - 1);
    currentFolder = trimmed.substring(0, trimmed.lastIndexOf('/') + 1);
    _updateListing();
    _safeNotify();
  }

  Future<void> goTo(String folder) async {
    currentFolder = folder;
    scope = BrowseScope.folders;
    _updateListing();
    _safeNotify();
  }
}
