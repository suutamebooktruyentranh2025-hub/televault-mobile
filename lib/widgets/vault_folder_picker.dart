import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../services/index_db.dart';
import 'drive_breadcrumb.dart';

/// Chọn thư mục đích trong kho (duyệt cây folder có sẵn). Trả về path kết thúc `/`.
Future<String?> pickVaultFolder(
  BuildContext context, {
  required IndexDb db,
  String initial = '/',
  String? excludeFolder,
}) {
  final start = initial.endsWith('/') ? initial : '$initial/';
  final exclude = excludeFolder != null
      ? (excludeFolder.endsWith('/') ? excludeFolder : '$excludeFolder/')
      : null;
  return showDialog<String>(
    context: context,
    builder: (ctx) => VaultFolderPickerDialog(
      db: db,
      initial: start,
      excludeFolder: exclude,
    ),
  );
}

/// Folder đích bị loại khỏi danh sách (không thể chọn / mở folder đang move).
bool isExcludedMoveDestination(String path, String excludeFolder) {
  final p = path.endsWith('/') ? path : '$path/';
  final ex = excludeFolder.endsWith('/') ? excludeFolder : '$excludeFolder/';
  return p == ex || p.startsWith(ex);
}

/// Có thể đặt folder nguồn [excludeFolder] vào [destParent] hay không.
bool canMoveFolderTo(String destParent, String excludeFolder) {
  final parent = destParent.endsWith('/') ? destParent : '$destParent/';
  final src = excludeFolder.endsWith('/') ? excludeFolder : '$excludeFolder/';
  final name = src.substring(0, src.length - 1).split('/').last;
  final to = '$parent$name/';
  if (to == src) return false;
  if (to.startsWith(src)) return false;
  return true;
}

class VaultFolderPickerDialog extends StatefulWidget {
  final IndexDb db;
  final String initial;
  final String? excludeFolder;

  const VaultFolderPickerDialog({
    super.key,
    required this.db,
    required this.initial,
    this.excludeFolder,
  });

  @override
  State<VaultFolderPickerDialog> createState() => _VaultFolderPickerDialogState();
}

class _VaultFolderPickerDialogState extends State<VaultFolderPickerDialog> {
  late String _current;
  var _all = <VaultEntry>[];
  var _loading = true;

  @override
  void initState() {
    super.initState();
    _current = widget.initial;
    _load();
  }

  Future<void> _load() async {
    final all = await widget.db.getAll();
    if (!mounted) return;
    setState(() {
      _all = all;
      _loading = false;
    });
  }

  void _enter(String name) => setState(() => _current = '$_current$name/');

  void _goTo(String path) => setState(() => _current = path.endsWith('/') ? path : '$path/');

  List<String> _breadcrumbPaths() {
    if (_current == '/') return ['/'];
    final parts = _current.split('/').where((s) => s.isNotEmpty).toList();
    final paths = <String>['/'];
    for (var i = 0; i < parts.length; i++) {
      paths.add('/${parts.sublist(0, i + 1).join('/')}/');
    }
    return paths;
  }

  List<String> _breadcrumbLabels(Map<String, String> s) {
    if (_current == '/') return [s['my_drive']!];
    return [s['my_drive']!, ..._current.split('/').where((p) => p.isNotEmpty)];
  }

  List<String> _visibleSubfolders(FolderListing listing) {
    final exclude = widget.excludeFolder;
    if (exclude == null) return listing.folders;
    return listing.folders.where((name) {
      final child = '$_current$name/';
      return !isExcludedMoveDestination(child, exclude);
    }).toList();
  }

  bool get _canMoveHere {
    final exclude = widget.excludeFolder;
    if (exclude == null) return true;
    return canMoveFolderTo(_current, exclude);
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final isMove = widget.excludeFolder != null;
    final listing = _loading ? const FolderListing([], []) : listFolder(_all, _current);
    final subfolders = _visibleSubfolders(listing);
    final theme = Theme.of(context);
    final paths = _breadcrumbPaths();
    final labels = _breadcrumbLabels(s);
    final contentHeight = math.min(360.0, MediaQuery.sizeOf(context).height * 0.5);

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      title: Text(isMove ? s['pick_folder_move_title']! : s['pick_folder_title']!),
      content: SizedBox(
        width: 400,
        height: contentHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            VaultBreadcrumbBar(
              padding: EdgeInsets.zero,
              compactRootWhenDeep: false,
              backTooltip: s['pick_folder_up'],
              overflowTooltip: s['breadcrumb_more_folders'],
              onGoUp: paths.length > 1 ? () => _goTo(paths[paths.length - 2]) : null,
              items: [
                for (var i = 0; i < labels.length; i++)
                  VaultBreadcrumbItem(
                    label: labels[i],
                    path: paths[i],
                    icon: i == 0 ? Icons.cloud_outlined : null,
                    activeIcon: i == 0 ? Icons.cloud_rounded : null,
                  ),
              ],
              onSelectPath: _goTo,
            ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            const SizedBox(height: 4),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : subfolders.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Text(
                              _current == '/'
                                  ? s['pick_folder_empty_root']!
                                  : s['pick_folder_empty']!,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: subfolders.length,
                          itemBuilder: (context, index) {
                            final name = subfolders[index];
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                              horizontalTitleGap: 12,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              leading: const Icon(Icons.folder_outlined),
                              title: Text(
                                name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => _enter(name),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s['action_cancel']!)),
        FilledButton(
          onPressed: _canMoveHere ? () => Navigator.pop(context, _current) : null,
          child: Text(s['pick_folder_move_here']!),
        ),
      ],
    );
  }
}
