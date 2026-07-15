import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/session_provider.dart';
import '../widgets/app_breakpoints.dart';
import '../widgets/app_skeleton.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/tag_name_dialog.dart';
import '../widgets/vault_menu_items.dart';

class TagsScreen extends StatefulWidget {
  final bool showHeader;

  const TagsScreen({super.key, this.showHeader = true});

  @override
  State<TagsScreen> createState() => _TagsScreenState();
}

class _TagsScreenState extends State<TagsScreen> {
  Map<String, int> _tags = {};
  bool _loading = true;

  Future<void> _load() async {
    final session = context.read<SessionProvider>();
    if (!session.hasBoot) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final loaded = await session.boot.db.allTags();
      if (!mounted) return;
      setState(() {
        _tags = loaded;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _showError(e);
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _showError(Object error) {
    if (!mounted) return;
    final settings = context.read<AppSettingsProvider>();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(settings.t('action_failed', {'error': '$error'}))),
    );
  }

  Future<void> _editTag(String oldName) async {
    final vault = context.read<SessionProvider>().vault;
    if (vault == null) return;
    final s = context.read<AppSettingsProvider>().labels;
    final newName = await showTagNameDialog(
      context,
      title: s['tag_edit']!,
      initial: oldName,
    );
    if (newName == null || newName.isEmpty || newName == oldName) return;
    try {
      await vault.renameTag(oldName, newName);
      await _load();
    } catch (e) {
      _showError(e);
    }
  }

  Future<void> _deleteTag(String tag) async {
    final vault = context.read<SessionProvider>().vault;
    if (vault == null) return;
    try {
      await vault.deleteTag(tag);
      await _load();
    } catch (e) {
      _showError(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final entries = _tags.entries.toList();
    final pagePad = AppBreakpoints.pagePadding(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showHeader)
          AppSectionHeader(
            icon: Icons.label_rounded,
            title: s['nav_tags']!,
            badge: !_loading && entries.isNotEmpty
                ? AppStatusBadge(
                    label: settings.t(
                      'tags_count_badge',
                      {'count': '${entries.length}'},
                    ),
                  )
                : null,
          ),
        Expanded(
          child: _loading
              ? const AppListSkeleton()
              : entries.isEmpty
                  ? AppEmptyState(
                      icon: Icons.label_outline_rounded,
                      title: s['tags_empty']!,
                      subtitle: s['tags_empty_hint'],
                    )
                  : ListView.separated(
                      padding: EdgeInsets.fromLTRB(
                        pagePad.left,
                        12,
                        pagePad.right,
                        24,
                      ),
                      itemCount: entries.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, i) {
                        final entry = entries[i];
                        return Card(
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            leading: const AppIconBadge(
                              icon: Icons.label_outline_rounded,
                              size: 40,
                              iconSize: 20,
                              radius: AppUiTokens.badgeRadius,
                            ),
                            title: Text(
                              entry.key,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${entry.value} ${s['tags_file_count']}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            onTap: () => _editTag(entry.key),
                            trailing: PopupMenuButton<String>(
                              onSelected: (a) async {
                                if (a == 'rename') {
                                  await _editTag(entry.key);
                                } else if (a == 'delete') {
                                  await _deleteTag(entry.key);
                                }
                              },
                              itemBuilder: (_) => [
                                vaultPopupMenuItem(
                                  value: 'rename',
                                  icon: Icons.edit_outlined,
                                  label: s['tag_edit']!,
                                ),
                                vaultPopupMenuItem(
                                  value: 'delete',
                                  icon: Icons.label_off_outlined,
                                  label: s['tag_remove_all']!,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}
