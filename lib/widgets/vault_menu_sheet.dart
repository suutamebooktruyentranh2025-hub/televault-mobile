import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/vault_provider.dart';
import '../services/transfer_service.dart';
import '../settings/app_settings.dart';
import '../utils/trash.dart';
import 'account_footer.dart';
import 'app_ui_components.dart';

/// Slide-from-left compact menu sheet modeled on Crawler Mobile's HomeMenuSheet.
void showVaultMenuSheet(
  BuildContext context, {
  required VoidCallback onOpenTransfers,
  VoidCallback? onNewPressed,
}) {
  final DriveUiProvider ui = context.read<DriveUiProvider>();
  final VaultProvider vp = context.read<VaultProvider>();
  final SessionProvider session = context.read<SessionProvider>();

  var closed = false;
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Menu',
    barrierColor: Colors.black54,
    transitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (
      BuildContext ctx,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
    ) {
      void safeClose() {
        if (closed) return;
        final route = ModalRoute.of(ctx);
        if (!ctx.mounted || (route != null && !route.isCurrent)) return;
        closed = true;
        Navigator.of(ctx).pop();
      }

      return _VaultMenuSheet(
        ui: ui,
        vp: vp,
        session: session,
        onClose: safeClose,
        onOpenTransfers: onOpenTransfers,
        onNewPressed: onNewPressed,
      );
    },
    transitionBuilder: (
      BuildContext ctx,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
      Widget child,
    ) {
      final Tween<Offset> slideTween = Tween<Offset>(
        begin: const Offset(-1.0, 0.0),
        end: Offset.zero,
      );
      return SlideTransition(
        position: slideTween.animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        ),
        child: child,
      );
    },
  );
}

final class _VaultMenuSheet extends StatelessWidget {
  const _VaultMenuSheet({
    required this.ui,
    required this.vp,
    required this.session,
    required this.onClose,
    required this.onOpenTransfers,
    this.onNewPressed,
  });

  final DriveUiProvider ui;
  final VaultProvider vp;
  final SessionProvider session;
  final VoidCallback onClose;
  final VoidCallback onOpenTransfers;
  final VoidCallback? onNewPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final double panelWidth =
        screenWidth <= 400 ? screenWidth * 0.88 : 340.0;

    return Align(
      alignment: Alignment.centerLeft,
      child: Material(
        color: cs.surface,
        elevation: 8,
        shadowColor: Colors.black38,
        child: SizedBox(
          width: panelWidth,
          height: double.infinity,
          child: SafeArea(
            child: _VaultMenuContent(
              ui: ui,
              vp: vp,
              session: session,
              onClose: onClose,
              onOpenTransfers: onOpenTransfers,
              onNewPressed: onNewPressed,
            ),
          ),
        ),
      ),
    );
  }
}

final class _VaultMenuContent extends StatelessWidget {
  const _VaultMenuContent({
    required this.ui,
    required this.vp,
    required this.session,
    required this.onClose,
    required this.onOpenTransfers,
    this.onNewPressed,
  });

  final DriveUiProvider ui;
  final VaultProvider vp;
  final SessionProvider session;
  final VoidCallback onClose;
  final VoidCallback onOpenTransfers;
  final VoidCallback? onNewPressed;

  @override
  Widget build(BuildContext context) {
    final AppSettingsProvider settings = context.watch<AppSettingsProvider>();
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;
    final Map<String, String> s = settings.labels;
    final double scaledLine = MediaQuery.textScalerOf(context).scale(12);
    final double tileExtent = math.max(82.0, 52.0 + scaledLine * 2.8);

    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[ui, vp, session]),
      builder: (BuildContext context, Widget? _) {
        if (session.phase != SessionPhase.ready) {
          WidgetsBinding.instance.addPostFrameCallback((_) => onClose());
          return const SizedBox.shrink();
        }
        final String? accountName = _activeAccountName();
        return ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: <Widget>[
            // Brand header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
              child: Row(
                children: <Widget>[
                  const AppIconBadge(
                    icon: Icons.inventory_2_outlined,
                    size: 46,
                    iconSize: 24,
                    radius: 14,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          s['app_name']!,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          s['app_subtitle']!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (accountName != null) ...<Widget>[
                          const SizedBox(height: 6),
                          AppStatusBadge(label: accountName),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: onClose,
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),

            // Quick Settings card
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: isDark
                      ? cs.surfaceContainer
                      : cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(
                      alpha: isDark ? 0.5 : 0.45,
                    ),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _QuickSettingRow(
                        icon: Icons.language,
                        label: s['settings_language']!,
                        child: SegmentedButton<AppLocale>(
                          segments: const <ButtonSegment<AppLocale>>[
                            ButtonSegment<AppLocale>(
                              value: AppLocale.vi,
                              label: Text(
                                'VI',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                            ButtonSegment<AppLocale>(
                              value: AppLocale.en,
                              label: Text(
                                'EN',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                          selected: <AppLocale>{settings.locale},
                          showSelectedIcon: false,
                          onSelectionChanged: (Set<AppLocale> v) =>
                              settings.setLocale(v.first),
                          style: SegmentedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            minimumSize: const Size(38, 28),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      _QuickSettingRow(
                        icon: Icons.palette_outlined,
                        label: s['settings_theme']!,
                        child: SegmentedButton<AppThemePreference>(
                          segments: <ButtonSegment<AppThemePreference>>[
                            ButtonSegment<AppThemePreference>(
                              value: AppThemePreference.light,
                              label: Text(
                                s['settings_theme_light']!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            ButtonSegment<AppThemePreference>(
                              value: AppThemePreference.dark,
                              label: Text(
                                s['settings_theme_dark']!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                          selected: <AppThemePreference>{
                            settings.themePreference ==
                                    AppThemePreference.system
                                ? (isDark
                                    ? AppThemePreference.dark
                                    : AppThemePreference.light)
                                : settings.themePreference,
                          },
                          showSelectedIcon: false,
                          onSelectionChanged: (Set<AppThemePreference> v) =>
                              settings.setThemePreference(v.first),
                          style: SegmentedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            minimumSize: const Size(38, 28),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            if (onNewPressed != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                child: FilledButton.icon(
                  onPressed: () {
                    onClose();
                    onNewPressed!();
                  },
                  icon: const Icon(Icons.add),
                  label: Text(s['nav_new']!),
                ),
              ),

            Divider(
              height: 1,
              color: cs.outlineVariant.withValues(alpha: 0.35),
            ),

            // Navigation grid
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    (s['menu_navigation'] ?? 'Navigation').toUpperCase(),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 8),
                  StreamBuilder<void>(
                    stream: session.queue.changes.stream,
                    builder: (BuildContext context, _) {
                      final int activeCount = session.queue.tasks
                          .where(
                            (TransferTask t) =>
                                t.status == TransferStatus.queued ||
                                t.status == TransferStatus.running,
                          )
                          .length;
                      final List<_MenuAction> actions = <_MenuAction>[
                        _MenuAction(
                          id: 'vault',
                          label: s['nav_vault']!,
                          icon: Icons.folder_outlined,
                          selectedIcon: Icons.folder_rounded,
                          selected: ui.section == DriveSection.vault &&
                              !ui.isSearching &&
                              !isTrashOrInTrash(vp.currentFolder),
                          onTap: () {
                            onClose();
                            ui.clearSearch();
                            ui.clearSelection();
                            ui.setSection(DriveSection.vault);
                            vp.goTo('/');
                          },
                        ),
                        _MenuAction(
                          id: 'shared',
                          label: s['nav_shared_vaults']!,
                          icon: Icons.people_outline,
                          selectedIcon: Icons.people_rounded,
                          selected: ui.section == DriveSection.sharedVaults &&
                              !ui.isSearching,
                          onTap: () {
                            onClose();
                            ui.clearSearch();
                            ui.clearSelection();
                            ui.setSection(DriveSection.sharedVaults);
                          },
                        ),
                        _MenuAction(
                          id: 'tags',
                          label: s['nav_tags']!,
                          icon: Icons.label_outline,
                          selectedIcon: Icons.label_rounded,
                          selected: ui.section == DriveSection.tags &&
                              !ui.isSearching,
                          onTap: () {
                            onClose();
                            ui.clearSearch();
                            ui.clearSelection();
                            ui.setSection(DriveSection.tags);
                          },
                        ),
                        _MenuAction(
                          id: 'trash',
                          label: s['nav_trash']!,
                          icon: Icons.delete_outline,
                          selectedIcon: Icons.delete_rounded,
                          selected: ui.section == DriveSection.vault &&
                              !ui.isSearching &&
                              isTrashOrInTrash(vp.currentFolder),
                          onTap: () {
                            onClose();
                            ui.clearSearch();
                            ui.clearSelection();
                            ui.setSection(DriveSection.vault);
                            vp.goTo(kTrashFolder);
                          },
                        ),
                        _MenuAction(
                          id: 'transfers',
                          label: s['transfers_title']!,
                          icon: Icons.swap_vert_rounded,
                          selectedIcon: Icons.swap_vert_rounded,
                          selected: ui.section == DriveSection.transfers &&
                              !ui.isSearching,
                          badgeCount: activeCount,
                          onTap: () {
                            onClose();
                            onOpenTransfers();
                          },
                        ),
                        _MenuAction(
                          id: 'settings',
                          label: s['nav_settings']!,
                          icon: Icons.settings_outlined,
                          selectedIcon: Icons.settings_rounded,
                          selected: ui.section == DriveSection.settings &&
                              !ui.isSearching,
                          onTap: () {
                            onClose();
                            ui.clearSearch();
                            ui.clearSelection();
                            ui.setSection(DriveSection.settings);
                          },
                        ),
                      ];

                      return GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: actions.length,
                        gridDelegate:
                            SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisExtent: tileExtent,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                        itemBuilder: (BuildContext context, int i) {
                          final _MenuAction action = actions[i];
                          return _MenuActionCard(action: action);
                        },
                      );
                    },
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: AccountFooter(
                onBeforeAccountSwitch: onClose,
                onSignOut: () {
                  onClose();
                  session.signOutTelegram();
                },
              ),
            ),
          ],
        );
      },
    );
  }

  String? _activeAccountName() {
    if (!session.hasBoot) return null;
    final manager = session.boot.accountManager;
    final activeId = manager.activeAccountId;
    for (final acc in manager.accounts) {
      if (acc.id == activeId) return acc.name;
    }
    return null;
  }
}

final class _QuickSettingRow extends StatelessWidget {
  const _QuickSettingRow({
    required this.icon,
    required this.label,
    required this.child,
  });

  final IconData icon;
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 17, color: cs.onSurfaceVariant),
            const SizedBox(width: 8),
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
          ],
        ),
        child,
      ],
    );
  }
}

final class _MenuAction {
  const _MenuAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.selected,
    required this.onTap,
    this.badgeCount = 0,
  });

  final String id;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final bool selected;
  final VoidCallback onTap;
  final int badgeCount;
}

final class _MenuActionCard extends StatelessWidget {
  const _MenuActionCard({required this.action});

  final _MenuAction action;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final Brightness brightness = theme.brightness;
    return Card(
      margin: EdgeInsets.zero,
      color: action.selected
          ? AppUiTokens.softPrimaryFill(cs, brightness)
          : cs.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: action.selected
              ? AppUiTokens.softPrimaryBorder(cs, brightness)
              : cs.outlineVariant.withValues(alpha: 0.4),
          width: action.selected ? 1.2 : 1,
        ),
      ),
      child: InkWell(
        key: ValueKey<String>('menu-action-${action.id}'),
        borderRadius: BorderRadius.circular(14),
        onTap: action.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Badge(
                isLabelVisible: action.badgeCount > 0,
                label: Text('${action.badgeCount}'),
                child: Icon(
                  action.selected ? action.selectedIcon : action.icon,
                  size: 22,
                  color: cs.primary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                action.label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight:
                      action.selected ? FontWeight.w700 : FontWeight.w600,
                  color: action.selected ? cs.primary : cs.onSurface,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
