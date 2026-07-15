import 'vault_entry.dart';
import '../utils/trash.dart';

enum VaultSortField { name, mtime, size }

enum SortDirection { ascending, descending }

enum BrowseScope { folders, stories, files }

class FolderListing {
  final List<String> folders; // tên thư mục con, đã sort
  final List<VaultEntry> files; // file trực tiếp, sort theo tên
  const FolderListing(this.folders, this.files);
}

class StoryFolder {
  final String path;
  final String name;
  final String subtext;
  final int size;
  final DateTime mtime;

  const StoryFolder({
    required this.path,
    required this.name,
    required this.subtext,
    required this.size,
    required this.mtime,
  });
}

bool isSubfolderOrFormat(String folderName, [String potentialStoryName = '']) {
  if (folderName.isEmpty) return false;
  final name = folderName.trim();
  final fmtRegex = RegExp(r'\((cbz|cbr|mobi|epub|pdf|azw3?|raw|zip|rar|tar|7z)\)$', caseSensitive: false);
  final fmtBracket = RegExp(r'\[(cbz|cbr|mobi|epub|pdf|azw3?|raw|zip|rar|tar|7z)\]$', caseSensitive: false);
  final fmtOnly = RegExp(r'^(cbz|cbr|mobi|epub|pdf|azw3?|raw|zip|rar|tar|7z)$', caseSensitive: false);

  if (fmtRegex.hasMatch(name) || fmtBracket.hasMatch(name) || fmtOnly.hasMatch(name)) return true;

  final chRegex = RegExp(r'^(sub|subfolder|part|ch|chap|chapter|vol|volume|tập|tap|hồi|phần|phan|cuốn|cuon|book|extra|bonus|omake|side\s*story)\b', caseSensitive: false);
  if (chRegex.hasMatch(name)) return true;

  final numRegex = RegExp(r'\b(chap|chapter|vol|volume|tập|tap|hồi|phần|phan|part)\s*\d+', caseSensitive: false);
  if (numRegex.hasMatch(name)) return true;

  return false;
}

StoryFolder? extractStoryFolder(String filePath) {
  final parts = filePath.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.length <= 1) return null;

  var storyIndex = parts.length - 2;
  if (storyIndex > 0) {
    final parentName = parts[storyIndex];
    final grandParentName = parts[storyIndex - 1];
    if (isSubfolderOrFormat(parentName, grandParentName)) {
      storyIndex -= 1;
      while (storyIndex > 0) {
        final currentName = parts[storyIndex];
        final nextAbove = parts[storyIndex - 1];
        if (isSubfolderOrFormat(currentName, nextAbove)) {
          storyIndex -= 1;
        } else {
          break;
        }
      }
    }
  }

  final storyPathParts = parts.sublist(0, storyIndex + 1);
  final path = '/${storyPathParts.join('/')}/';
  final name = parts[storyIndex];
  final subtextParts = parts.sublist(0, storyIndex);
  final subtext = subtextParts.join(' / ');

  return StoryFolder(path: path, name: name, subtext: subtext, size: 0, mtime: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true));
}

List<StoryFolder> listStoryFolders(List<VaultEntry> all) {
  final folderMap = <String, ({StoryFolder story, int size, DateTime mtime})>{};
  for (final file in all) {
    if (file.isDir || isInTrash(file.path)) continue;
    final story = extractStoryFolder(file.path);
    if (story == null) continue;
    final existing = folderMap[story.path];
    if (existing == null) {
      folderMap[story.path] = (story: story, size: file.size, mtime: file.mtime);
    } else {
      final newMtime = file.mtime.isAfter(existing.mtime) ? file.mtime : existing.mtime;
      folderMap[story.path] = (
        story: existing.story,
        size: existing.size + file.size,
        mtime: newMtime,
      );
    }
  }
  final out = [
    for (final v in folderMap.values)
      StoryFolder(
        path: v.story.path,
        name: v.story.name,
        subtext: v.story.subtext,
        size: v.size,
        mtime: v.mtime,
      ),
  ]..sort((a, b) {
      final byName = a.name.compareTo(b.name);
      return byName != 0 ? byName : a.path.compareTo(b.path);
    });
  return out;
}

List<StoryFolder> sortStoryFolders(
  List<StoryFolder> stories, {
  required VaultSortField field,
  required SortDirection direction,
}) {
  final sorted = [...stories];
  switch (field) {
    case VaultSortField.name:
      sorted.sort((a, b) {
        final c = _compareByDirection(a.name, b.name, direction);
        return c != 0 ? c : _compareByDirection(a.path, b.path, direction);
      });
    case VaultSortField.mtime:
      sorted.sort((a, b) {
        final c = _compareByDirection(a.mtime, b.mtime, direction);
        return c != 0 ? c : _compareByDirection(a.name, b.name, direction);
      });
    case VaultSortField.size:
      sorted.sort((a, b) {
        final c = _compareByDirection(a.size, b.size, direction);
        return c != 0 ? c : _compareByDirection(a.name, b.name, direction);
      });
  }
  return sorted;
}

FolderListing listStories(List<VaultEntry> all) {
  final sortedNames = listStoryFolders(all).map((s) => s.name).toSet().toList()..sort();
  return FolderListing(sortedNames, const []);
}

FolderListing listFlatFiles(List<VaultEntry> all) {
  final files = all.where((e) => !e.isDir && !isInTrash(e.path)).toList();
  return FolderListing(const [], files);
}

/// [folder] luôn kết thúc '/'. Trả về nội dung trực tiếp của thư mục đó.
FolderListing listFolder(List<VaultEntry> all, String folder) {
  assert(folder.endsWith('/'));
  final folders = <String>{};
  final files = <VaultEntry>[];
  for (final e in all) {
    if (!e.path.startsWith(folder) || e.path == folder) continue;
    final rest = e.path.substring(folder.length);
    final slash = rest.indexOf('/');
    if (slash == -1) {
      files.add(e); // file trực tiếp
    } else {
      final name = rest.substring(0, slash);
      if (folder == '/' && name == kTrashFolderName) continue;
      folders.add(name); // con gián tiếp -> chỉ lấy tên thư mục con cấp 1
    }
  }
  final sortedFolders = folders.toList()..sort();
  files.sort((a, b) => a.name.compareTo(b.name));
  return FolderListing(sortedFolders, files);
}

DateTime folderMtime(List<VaultEntry> all, String folderPath) {
  DateTime? latest;
  VaultEntry? marker;
  for (final e in all) {
    if (e.path == folderPath && e.isDir) marker = e;
    if (e.path.startsWith(folderPath) && e.path != folderPath && !e.isDir) {
      if (latest == null || e.mtime.isAfter(latest)) latest = e.mtime;
    }
  }
  return latest ?? marker?.mtime ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
}

int folderSize(List<VaultEntry> all, String folderPath) {
  var total = 0;
  for (final e in all) {
    if (e.path.startsWith(folderPath) && e.path != folderPath && !e.isDir) {
      total += e.size;
    }
  }
  return total;
}

class FolderStats {
  final int size;
  final DateTime mtime;
  const FolderStats({required this.size, required this.mtime});
}

Map<String, FolderStats> computeSubfolderStats(List<VaultEntry> all, String currentFolder) {
  final epoch0 = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  final stats = <String, ({int size, DateTime? latestFileMtime, DateTime? markerMtime})>{};
  for (final e in all) {
    if (!e.path.startsWith(currentFolder) || e.path == currentFolder) continue;
    final rest = e.path.substring(currentFolder.length);
    final slash = rest.indexOf('/');
    if (slash == -1) continue;
    final subName = rest.substring(0, slash);
    if (currentFolder == '/' && subName == kTrashFolderName) continue;

    final cur = stats[subName];
    if (e.isDir) {
      if (e.path == '$currentFolder$subName/') {
        stats[subName] = (
          size: cur?.size ?? 0,
          latestFileMtime: cur?.latestFileMtime,
          markerMtime: e.mtime,
        );
      } else if (cur == null) {
        stats[subName] = (size: 0, latestFileMtime: null, markerMtime: null);
      }
    } else {
      final prevLatest = cur?.latestFileMtime;
      final newLatest = prevLatest == null || e.mtime.isAfter(prevLatest) ? e.mtime : prevLatest;
      stats[subName] = (
        size: (cur?.size ?? 0) + e.size,
        latestFileMtime: newLatest,
        markerMtime: cur?.markerMtime,
      );
    }
  }

  return stats.map((k, v) {
    final mtime = v.latestFileMtime ?? v.markerMtime ?? epoch0;
    return MapEntry(k, FolderStats(size: v.size, mtime: mtime));
  });
}

int _compareByDirection<T extends Comparable<T>>(T a, T b, SortDirection direction) {
  final c = a.compareTo(b);
  return direction == SortDirection.ascending ? c : -c;
}

FolderListing sortFolderListing(
  FolderListing listing,
  List<VaultEntry> all,
  String currentFolder, {
  required VaultSortField field,
  required SortDirection direction,
}) {
  final folders = [...listing.folders];
  final files = [...listing.files];

  switch (field) {
    case VaultSortField.name:
      folders.sort((a, b) => _compareByDirection(a, b, direction));
      files.sort((a, b) => _compareByDirection(a.name, b.name, direction));
    case VaultSortField.mtime:
      final epoch0 = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final stats = computeSubfolderStats(all, currentFolder);
      folders.sort((a, b) => _compareByDirection(
            stats[a]?.mtime ?? epoch0,
            stats[b]?.mtime ?? epoch0,
            direction,
          ));
      files.sort((a, b) => _compareByDirection(a.mtime, b.mtime, direction));
    case VaultSortField.size:
      final stats = computeSubfolderStats(all, currentFolder);
      folders.sort((a, b) => _compareByDirection(
            stats[a]?.size ?? 0,
            stats[b]?.size ?? 0,
            direction,
          ));
      files.sort((a, b) => _compareByDirection(a.size, b.size, direction));
  }

  return FolderListing(folders, files);
}

List<VaultEntry> sortVaultEntries(
  List<VaultEntry> entries, {
  required VaultSortField field,
  required SortDirection direction,
}) {
  final files = [...entries];
  switch (field) {
    case VaultSortField.name:
      files.sort((a, b) => _compareByDirection(a.name, b.name, direction));
    case VaultSortField.mtime:
      files.sort((a, b) => _compareByDirection(a.mtime, b.mtime, direction));
    case VaultSortField.size:
      files.sort((a, b) => _compareByDirection(a.size, b.size, direction));
  }
  return files;
}

/// Một dòng trong cây thư mục (browser expand/collapse).
sealed class VaultTreeRow {
  const VaultTreeRow(this.depth);
  final int depth;
}

class VaultTreeFolderRow extends VaultTreeRow {
  final String path;
  final String name;
  final bool hasChildren;
  final bool expanded;
  const VaultTreeFolderRow({
    required int depth,
    required this.path,
    required this.name,
    required this.hasChildren,
    required this.expanded,
  }) : super(depth);
}

class VaultTreeFileRow extends VaultTreeRow {
  final VaultEntry entry;
  const VaultTreeFileRow({required int depth, required this.entry}) : super(depth);
}

bool folderHasContents(List<VaultEntry> all, String folderPath) {
  final listing = listFolder(all, folderPath);
  return listing.folders.isNotEmpty || listing.files.any((e) => !e.isDir);
}

/// Duyệt cây theo trạng thái [expanded] (path folder đang mở).
List<VaultTreeRow> buildVisibleTreeRows(List<VaultEntry> all, Set<String> expanded) {
  final rows = <VaultTreeRow>[];

  void walk(String folderPath, int depth) {
    final listing = listFolder(all, folderPath);
    for (final name in listing.folders) {
      final path = '$folderPath$name/';
      final hasChildren = folderHasContents(all, path);
      final isExpanded = expanded.contains(path);
      rows.add(VaultTreeFolderRow(
        depth: depth,
        path: path,
        name: name,
        hasChildren: hasChildren,
        expanded: isExpanded,
      ));
      if (isExpanded) walk(path, depth + 1);
    }
    for (final file in listing.files) {
      if (!file.isDir) rows.add(VaultTreeFileRow(depth: depth, entry: file));
    }
  }

  walk('/', 0);
  return rows;
}
