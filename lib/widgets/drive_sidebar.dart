import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/vault_provider.dart';
import '../utils/trash.dart';
import 'account_footer.dart';
import 'app_ui_components.dart';

class DriveSidebar extends StatelessWidget {
  final VoidCallback? onNewPressed;

  const DriveSidebar({super.key, this.onNewPressed});

  @override
  Widget build(BuildContext context) {
    final ui = context.watch<DriveUiProvider>();
    final vp = context.watch<VaultProvider>();
    final session = context.read<SessionProvider>();
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final s = settings.labels;

    return IntrinsicWidth(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 232),
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              right: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            color: cs.surface,
          ),
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 16, 12, 10),
                  child: Row(
                    children: [
                      const AppIconBadge(
                        icon: Icons.inventory_2_outlined,
                        size: 42,
                        iconSize: 22,
                        radius: 13,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s['app_name']!,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              s['app_subtitle']!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (onNewPressed != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
                    child: FilledButton.icon(
                      onPressed: () {
                        _closeDrawerIfOpen(context);
                        onNewPressed!();
                      },
                      icon: const Icon(Icons.add),
                      label: Text(s['nav_new']!),
                    ),
                  ),
                const SizedBox(height: 2),
                _NavTile(
                  icon: Icons.folder_outlined,
                  selectedIcon: Icons.folder_rounded,
                  label: s['nav_vault']!,
                  selected: ui.section == DriveSection.vault &&
                      !ui.isSearching &&
                      !isTrashOrInTrash(vp.currentFolder),
                  onTap: () {
                    ui.clearSearch();
                    ui.clearSelection();
                    ui.setSection(DriveSection.vault);
                    vp.goTo('/');
                    _closeDrawerIfOpen(context);
                  },
                ),
                _NavTile(
                  icon: Icons.label_outline,
                  selectedIcon: Icons.label_rounded,
                  label: s['nav_tags']!,
                  selected: ui.section == DriveSection.tags && !ui.isSearching,
                  onTap: () {
                    ui.clearSearch();
                    ui.clearSelection();
                    ui.setSection(DriveSection.tags);
                    _closeDrawerIfOpen(context);
                  },
                ),
                _NavTile(
                  icon: Icons.swap_vert_rounded,
                  selectedIcon: Icons.swap_vert_rounded,
                  label: s['transfers_title']!,
                  selected: ui.section == DriveSection.transfers &&
                      !ui.isSearching,
                  onTap: () {
                    ui.clearSearch();
                    ui.clearSelection();
                    ui.setSection(DriveSection.transfers);
                    _closeDrawerIfOpen(context);
                  },
                ),
                _NavTile(
                  icon: Icons.delete_outline,
                  selectedIcon: Icons.delete_rounded,
                  label: s['nav_trash']!,
                  selected: ui.section == DriveSection.vault &&
                      !ui.isSearching &&
                      isTrashOrInTrash(vp.currentFolder),
                  onTap: () {
                    ui.clearSearch();
                    ui.clearSelection();
                    ui.setSection(DriveSection.vault);
                    vp.goTo(kTrashFolder);
                    _closeDrawerIfOpen(context);
                  },
                ),
                const Divider(height: 24, indent: 16, endIndent: 16),
                Padding(
                  padding: const EdgeInsets.only(left: 16, bottom: 4),
                  child: Text(
                    s['nav_shared_section']!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.7,
                    ),
                  ),
                ),
                _NavTile(
                  icon: Icons.people_outline,
                  selectedIcon: Icons.people_rounded,
                  label: s['nav_shared_vaults'] ?? 'Shared Vaults',
                  selected:
                      ui.section == DriveSection.sharedVaults && !ui.isSearching,
                  onTap: () {
                    ui.clearSearch();
                    ui.clearSelection();
                    ui.setSection(DriveSection.sharedVaults);
                    _closeDrawerIfOpen(context);
                  },
                ),
                const Spacer(),
                AccountFooter(
                  onBeforeAccountSwitch: () => _closeDrawerIfOpen(context),
                  onSignOut: session.signOutTelegram,
                ),
                _NavTile(
                  icon: Icons.settings_outlined,
                  selectedIcon: Icons.settings_rounded,
                  label: s['nav_settings']!,
                  selected:
                      ui.section == DriveSection.settings && !ui.isSearching,
                  onTap: () {
                    ui.clearSearch();
                    ui.clearSelection();
                    ui.setSection(DriveSection.settings);
                    _closeDrawerIfOpen(context);
                  },
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class DriveSidebarDrawer extends StatelessWidget {
  final VoidCallback? onNewPressed;

  const DriveSidebarDrawer({super.key, this.onNewPressed});

  @override
  Widget build(BuildContext context) {
    return Drawer(child: DriveSidebar(onNewPressed: onNewPressed));
  }
}

void _closeDrawerIfOpen(BuildContext context) {
  final scaffold = Scaffold.maybeOf(context);
  if (scaffold != null && scaffold.isDrawerOpen) {
    Navigator.of(context).pop();
  }
}

class _NavTile extends StatelessWidget {
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _NavTile({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final bg = selected
        ? AppUiTokens.softPrimaryFill(cs, brightness)
        : Colors.transparent;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected
                ? AppUiTokens.softPrimaryBorder(cs, brightness)
                : Colors.transparent,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: Icon(
            selected ? selectedIcon : icon,
            color: selected ? cs.primary : cs.onSurfaceVariant,
          ),
          title: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? cs.primary : cs.onSurface,
            ),
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          visualDensity: VisualDensity.compact,
          minLeadingWidth: 24,
          onTap: onTap,
        ),
      ),
    );
  }
}
