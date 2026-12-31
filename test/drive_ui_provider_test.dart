import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/providers/drive_ui_provider.dart';

void main() {
  test('selectOnly replaces selection', () {
    final ui = DriveUiProvider();
    ui.selectOnly(1);
    ui.toggleSelected(2);
    ui.selectOnly(3);
    expect(ui.selectedMessageIds, {3});
    expect(ui.lastSelectedMessageId, 3);
  });

  test('selectRange adds contiguous ids', () {
    final ui = DriveUiProvider();
    ui.selectOnly(10);
    ui.selectRange([10, 11, 12, 13], 10, 12);
    expect(ui.selectedMessageIds, {10, 11, 12});
  });

  test('setSort toggles direction on same field', () {
    final ui = DriveUiProvider();
    expect(ui.sortField, VaultSortField.name);
    expect(ui.sortDirection, SortDirection.ascending);
    ui.setSort(VaultSortField.name);
    expect(ui.sortDirection, SortDirection.descending);
    ui.setSort(VaultSortField.name);
    expect(ui.sortDirection, SortDirection.ascending);
  });

  test('setSort resets direction on new field', () {
    final ui = DriveUiProvider();
    ui.setSort(VaultSortField.size);
    ui.setSort(VaultSortField.size);
    ui.setSort(VaultSortField.mtime);
    expect(ui.sortField, VaultSortField.mtime);
    expect(ui.sortDirection, SortDirection.ascending);
  });

  test('setSortDirection sets direction and avoids redundant notifications', () {
    final ui = DriveUiProvider();
    var calls = 0;
    ui.addListener(() => calls++);

    ui.setSortDirection(SortDirection.ascending);
    expect(calls, 0);

    ui.setSortDirection(SortDirection.descending);
    expect(ui.sortDirection, SortDirection.descending);
    expect(calls, 1);

    ui.setSortDirection(SortDirection.descending);
    expect(calls, 1);
  });

  test('toggleViewMode switches list and grid', () {
    final ui = DriveUiProvider();
    expect(ui.viewMode, VaultViewMode.list);
    ui.toggleViewMode();
    expect(ui.viewMode, VaultViewMode.grid);
    ui.toggleViewMode();
    expect(ui.viewMode, VaultViewMode.list);
  });

  test('clearSelection resets state', () {
    final ui = DriveUiProvider();
    ui.selectOnly(5);
    ui.clearSelection();
    expect(ui.selectedMessageIds, isEmpty);
    expect(ui.lastSelectedMessageId, isNull);
  });

  test('openFolderFromSearch and openSearch preserve query and scope', () {
    final ui = DriveUiProvider();
    ui.setSearchQuery('Naruto');
    ui.setSearchScope(VaultSearchScope.currentFolder);
    ui.selectOnly(7);

    ui.openFolderFromSearch('/Naruto/', '/', BrowseScope.files);
    expect(ui.isSearching, isFalse);
    expect(ui.searchQuery, 'Naruto');
    expect(ui.resultFolder, '/Naruto/');
    expect(ui.searchScope, VaultSearchScope.currentFolder);
    expect(ui.selectedMessageIds, isEmpty);

    ui.openSearch();
    expect(ui.searchQuery, 'Naruto');
    expect(ui.searchScope, VaultSearchScope.currentFolder);
    expect(ui.searchOrigin, (folder: '/', scope: BrowseScope.files));

    ui.openFolderFromSearch('/Naruto/', '/', BrowseScope.files);
    ui.setSection(DriveSection.settings);
    expect(ui.searchOrigin, isNull);
    expect(ui.searchQuery, isEmpty);
  });

  test('searchFoldersOnly defaults to true, toggles cleanly, and persists across openFolderFromSearch', () {
    final ui = DriveUiProvider();
    expect(ui.searchFoldersOnly, isTrue);

    ui.toggleSearchFoldersOnly();
    expect(ui.searchFoldersOnly, isFalse);

    ui.setSearchQuery('Naruto');
    ui.openFolderFromSearch('/Naruto/', '/', BrowseScope.files);
    expect(ui.searchFoldersOnly, isFalse);

    ui.searchOffset = 120;
    ui.openSearch();
    expect(ui.searchFoldersOnly, isFalse);
    expect(ui.searchOffset, 120);

    ui.setSearchQuery('One Piece');
    expect(ui.searchOffset, 0);
    ui.openFolderFromSearch('/Naruto/', '/', BrowseScope.files);
    ui.setSection(DriveSection.tags);
    expect(ui.resultFolder, isNull);
  });
  test('vault activation discards search and selection in one update', () {
    final ui = DriveUiProvider()
      ..setSearchQuery('Naruto')
      ..openFolderFromSearch('/Manga/', '/', BrowseScope.files)
      ..openSearch()
      ..selectOnly(42)
      ..searchOffset = 260;
    var updates = 0;
    ui.addListener(() => updates++);
    ui.resetForVaultSwitch();
    expect(updates, 1);
    expect(ui.searchOpen, isFalse);
    expect(ui.searchQuery, isEmpty);
    expect(ui.searchOrigin, isNull);
    expect(ui.resultFolder, isNull);
    expect(ui.searchOffset, 0);
    expect(ui.selectedMessageIds, isEmpty);
  });

  test('selectAll replaces selection and updates lastSelectedMessageId', () {
    final ui = DriveUiProvider()..selectOnly(99);
    ui.selectAll([1, 2, 3]);
    expect(ui.selectedMessageIds, {1, 2, 3});
    expect(ui.lastSelectedMessageId, 3);

    ui.selectAll(const []);
    expect(ui.selectedMessageIds, isEmpty);
    expect(ui.lastSelectedMessageId, isNull);
  });
}
