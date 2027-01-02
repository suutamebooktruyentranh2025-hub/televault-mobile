import 'package:flutter/foundation.dart';

import '../models/vault_tree.dart';

enum DriveSection { vault, tags, sharedVaults, transfers, downloads, youtube, settings }

enum YoutubeSectionMode { sync, playlist }

enum TransferSectionMode { upload, download }

enum VaultViewMode { list, grid }

enum VaultSearchScope { allVault, currentFolder }

enum SearchOrder { relevance, nameAscending, nameDescending }

class DriveUiProvider extends ChangeNotifier {
  DriveSection section = DriveSection.vault;
  YoutubeSectionMode youtubeSectionMode = YoutubeSectionMode.sync;
  TransferSectionMode transferSectionMode = TransferSectionMode.upload;
  VaultViewMode viewMode = VaultViewMode.list;
  VaultSortField sortField = VaultSortField.name;
  SortDirection sortDirection = SortDirection.ascending;
  bool uploadPanelExpanded = true;
  bool dragHover = false;
  String searchQuery = '';
  VaultSearchScope searchScope = VaultSearchScope.allVault;
  bool searchFoldersOnly = true;
  // The field keeps its draft while the user browses a search hit.
  bool searchOpen = false;
  bool get isSearching => searchOpen && searchQuery.trim().isNotEmpty;
  SearchOrder searchOrder = SearchOrder.relevance;
  double searchOffset = 0;
  String? resultFolder;
  ({String folder, BrowseScope scope})? searchOrigin;

  final Set<int> selectedMessageIds = {};
  int? lastSelectedMessageId;

  bool isSelected(int messageId) => selectedMessageIds.contains(messageId);

  void selectOnly(int messageId) {
    selectedMessageIds
      ..clear()
      ..add(messageId);
    lastSelectedMessageId = messageId;
    notifyListeners();
  }

  void toggleSelected(int messageId) {
    if (selectedMessageIds.contains(messageId)) {
      selectedMessageIds.remove(messageId);
    } else {
      selectedMessageIds.add(messageId);
    }
    lastSelectedMessageId = messageId;
    notifyListeners();
  }

  void selectRange(List<int> orderedIds, int fromId, int toId) {
    final from = orderedIds.indexOf(fromId);
    final to = orderedIds.indexOf(toId);
    if (from < 0 || to < 0) {
      selectOnly(toId);
      return;
    }
    final lo = from < to ? from : to;
    final hi = from < to ? to : from;
    selectedMessageIds.addAll(orderedIds.sublist(lo, hi + 1));
    lastSelectedMessageId = toId;
    notifyListeners();
  }

  void selectAll(Iterable<int> messageIds) {
    final list = messageIds.toList(growable: false);
    selectedMessageIds
      ..clear()
      ..addAll(list);
    lastSelectedMessageId = list.isEmpty ? null : list.last;
    notifyListeners();
  }

  void _resetSelection() {
    selectedMessageIds.clear();
    lastSelectedMessageId = null;
  }

  void clearSelection() {
    if (selectedMessageIds.isEmpty && lastSelectedMessageId == null) return;
    _resetSelection();
    notifyListeners();
  }

  void setSection(DriveSection value) {
    if (section == value) return;
    section = value;
    _resetSearch();
    searchScope = VaultSearchScope.allVault;
    notifyListeners();
  }

  void setYoutubeSectionMode(YoutubeSectionMode value) {
    if (youtubeSectionMode == value) return;
    youtubeSectionMode = value;
    notifyListeners();
  }

  void setTransferSectionMode(TransferSectionMode value) {
    if (transferSectionMode == value) return;
    transferSectionMode = value;
    notifyListeners();
  }

  void openSearch() {
    if (searchOpen) return;
    searchOpen = true;
    _resetSelection();
    notifyListeners();
  }

  void setSearchQuery(String value) {
    if (searchQuery == value && searchOpen) return;
    if (searchQuery != value) searchOffset = 0;
    searchQuery = value;
    searchOpen = true;
    _resetSelection();
    notifyListeners();
  }

  void _resetSearch() {
    searchQuery = '';
    searchOpen = false;
    searchOffset = 0;
    resultFolder = null;
    searchOrigin = null;
  }

  void resetForVaultSwitch() {
    section = DriveSection.vault;
    searchScope = VaultSearchScope.allVault;
    _resetSearch();
    _resetSelection();
    notifyListeners();
  }

  void clearSearch() {
    if (!searchOpen && searchQuery.isEmpty) return;
    _resetSearch();
    notifyListeners();
  }

  void closeSearch() {
    searchOpen = false;
    resultFolder = null;
    searchOrigin = null;
    _resetSelection();
    notifyListeners();
  }

  void openFolderFromSearch(String path, String origin, BrowseScope scope) {
    searchOrigin ??= (folder: origin, scope: scope);
    resultFolder = path;
    searchOpen = false;
    _resetSelection();
    notifyListeners();
  }

  void setSearchOrder(SearchOrder value) {
    if (searchOrder == value) return;
    searchOrder = value;
    searchOffset = 0;
    notifyListeners();
  }

  void setSearchFoldersOnly(bool value) {
    if (searchFoldersOnly == value) return;
    searchFoldersOnly = value;
    _resetSelection();
    searchOffset = 0;
    notifyListeners();
  }

  void toggleSearchFoldersOnly() => setSearchFoldersOnly(!searchFoldersOnly);

  void setSearchScope(VaultSearchScope value) {
    if (searchScope == value) return;
    searchScope = value;
    notifyListeners();
  }

  void toggleSearchScope() {
    searchScope = searchScope == VaultSearchScope.allVault
        ? VaultSearchScope.currentFolder
        : VaultSearchScope.allVault;
    notifyListeners();
  }

  void setViewMode(VaultViewMode value) {
    if (viewMode == value) return;
    searchOffset = 0;
    viewMode = value;
    notifyListeners();
  }

  void toggleViewMode() {
    setViewMode(viewMode == VaultViewMode.list ? VaultViewMode.grid : VaultViewMode.list);
  }

  void setSort(VaultSortField field) {
    if (sortField == field) {
      sortDirection = sortDirection == SortDirection.ascending
          ? SortDirection.descending
          : SortDirection.ascending;
    } else {
      sortField = field;
      sortDirection = SortDirection.ascending;
    }
    notifyListeners();
  }

  void setSortDirection(SortDirection direction) {
    if (sortDirection == direction) return;
    sortDirection = direction;
    notifyListeners();
  }

  void toggleUploadPanel() {
    uploadPanelExpanded = !uploadPanelExpanded;
    notifyListeners();
  }

  void setDragHover(bool value) {
    if (dragHover == value) return;
    dragHover = value;
    notifyListeners();
  }
}
