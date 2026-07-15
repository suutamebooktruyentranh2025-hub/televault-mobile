import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../providers/vault_provider.dart';
import 'app_ui_components.dart';

/// Compact pulldown selector replacing [BrowseScopeBar], modeled on
/// TeleVault Desktop's `BrowseScopeDropdown.jsx` and `ui-style.md` Rule #8.
class BrowseScopeDropdown extends StatelessWidget {
  const BrowseScopeDropdown({
    super.key,
    this.compactOverride,
  });

  /// Overrides responsive compact mode (icon + chevron only on narrow screens).
  final bool? compactOverride;

  @override
  Widget build(BuildContext context) {
    final vp = context.watch<VaultProvider>();
    final s = context.watch<AppSettingsProvider>().labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;

    final options = <({
      BrowseScope scope,
      String label,
      String hint,
      IconData icon,
      IconData activeIcon,
    })>[
      (
        scope: BrowseScope.folders,
        label: s['scope_folders'] ?? 'By folders',
        hint: s['scope_folders_hint'] ?? '',
        icon: Icons.folder_outlined,
        activeIcon: Icons.folder_rounded,
      ),
      (
        scope: BrowseScope.stories,
        label: s['scope_stories'] ?? 'All story folders',
        hint: s['scope_stories_hint'] ?? '',
        icon: Icons.auto_stories_outlined,
        activeIcon: Icons.auto_stories_rounded,
      ),
      (
        scope: BrowseScope.files,
        label: s['scope_files'] ?? 'All files',
        hint: s['scope_files_hint'] ?? '',
        icon: Icons.insert_drive_file_outlined,
        activeIcon: Icons.insert_drive_file_rounded,
      ),
    ];

    final current = options.firstWhere(
      (o) => o.scope == vp.scope,
      orElse: () => options.first,
    );
    final isCustomScope = vp.scope != BrowseScope.folders;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final compactTrigger = compactOverride ?? false;
    final isNarrow = screenWidth < 360;
    final double maxLabelWidth =
        screenWidth >= 600 ? 220.0 : (isNarrow ? 120.0 : 156.0);

    final Color bg = isCustomScope
        ? AppUiTokens.softPrimaryFill(cs, brightness)
        : cs.surfaceContainerLow;
    final Color fg = isCustomScope ? cs.primary : cs.onSurface;
    final Color iconColor = cs.primary;

    return PopupMenuButton<BrowseScope>(
      key: const ValueKey<String>('browse-scope-dropdown'),
      tooltip: s['scope_dropdown_tooltip'] ?? current.label,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 6),
      borderRadius: BorderRadius.circular(20),
      constraints: const BoxConstraints(minWidth: 248, maxWidth: 296),
      onSelected: vp.setScope,
      itemBuilder: (BuildContext ctx) {
        final menuTheme = Theme.of(ctx);
        final menuCs = menuTheme.colorScheme;
        final menuBrightness = menuTheme.brightness;
        return <PopupMenuEntry<BrowseScope>>[
          PopupMenuItem<BrowseScope>(
            enabled: false,
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(
              (s['scope_dropdown_title'] ?? 'View mode').toUpperCase(),
              style: menuTheme.textTheme.labelSmall?.copyWith(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
                color: menuCs.onSurfaceVariant,
              ),
            ),
          ),
          const PopupMenuDivider(height: 8),
          for (final opt in options)
            PopupMenuItem<BrowseScope>(
              value: opt.scope,
              height: 0,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: _ScopeMenuRow(
                icon: vp.scope == opt.scope ? opt.activeIcon : opt.icon,
                label: opt.label,
                hint: opt.hint,
                selected: vp.scope == opt.scope,
                cs: menuCs,
                brightness: menuBrightness,
                textTheme: menuTheme.textTheme,
              ),
            ),
        ];
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
          border: isCustomScope
              ? Border.all(
                  color: AppUiTokens.softPrimaryBorder(cs, brightness),
                  width: 1,
                )
              : null,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: (compactTrigger || isNarrow) ? 8 : 11,
              vertical: 6,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  current.activeIcon,
                  size: 16,
                  color: iconColor,
                ),
                if (!compactTrigger) ...[
                  SizedBox(width: isNarrow ? 4 : 6),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxLabelWidth),
                      child: Text(
                        current.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: fg,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 2),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 17,
                  color: cs.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _ScopeMenuRow extends StatelessWidget {
  const _ScopeMenuRow({
    required this.icon,
    required this.label,
    required this.hint,
    required this.selected,
    required this.cs,
    required this.brightness,
    required this.textTheme,
  });

  final IconData icon;
  final String label;
  final String hint;
  final bool selected;
  final ColorScheme cs;
  final Brightness brightness;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    final Color fg = selected ? cs.primary : cs.onSurface;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected
            ? AppUiTokens.softPrimaryFill(cs, brightness)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected
              ? AppUiTokens.softPrimaryBorder(cs, brightness)
              : Colors.transparent,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                icon,
                size: 18,
                color: selected ? cs.primary : cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            fontSize: 12.5,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w600,
                            color: fg,
                          ),
                        ),
                      ),
                      if (selected) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.check_rounded,
                          size: 16,
                          color: cs.primary,
                        ),
                      ],
                    ],
                  ),
                  if (hint.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelSmall?.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w400,
                        color: cs.onSurfaceVariant,
                        height: 1.25,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
