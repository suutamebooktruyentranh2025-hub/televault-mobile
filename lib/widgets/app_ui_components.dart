import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Shared spacing, corner radii, and bar heights matching Crawler Mobile.
final class AppUiTokens {
  const AppUiTokens._();

  static const double cardRadius = 16.0;
  static const double controlRadius = 12.0;
  static const double badgeRadius = 10.0;
  static const double skeletonRadius = 8.0;
  static const double sheetRadius = 24.0;
  static const double shellToolbarHeight = 48.0;
  static const double subHeaderHeight = 40.0;
  static const double sectionGap = 16.0;
  static const double cardGap = 12.0;
  static const double compactGap = 8.0;
  static const double hairlineAlpha = 0.35;

  /// Tier-2 Soft Primary tint matching VaultBreadcrumbBar and ui-style.md.
  static Color softPrimaryFill(ColorScheme cs, Brightness brightness) =>
      cs.primary.withValues(alpha: brightness == Brightness.dark ? 0.16 : 0.12);

  /// Tier-2 Soft Primary border matching VaultBreadcrumbBar and ui-style.md.
  static Color softPrimaryBorder(ColorScheme cs, Brightness brightness) =>
      cs.primary.withValues(alpha: brightness == Brightness.dark ? 0.30 : 0.24);
}

/// Unified pinned 46px tab sub-header matching DriveBreadcrumb's height,
/// Soft Primary active root pill, horizontal alignment, and hairline divider.
final class AppSectionHeader extends StatelessWidget {
  const AppSectionHeader({
    super.key,
    required this.icon,
    required this.title,
    this.badge,
    this.trailing,
    this.showBottomDivider = true,
  });

  final IconData icon;
  final String title;
  final Widget? badge;
  final Widget? trailing;
  final bool showBottomDivider;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final Brightness brightness = theme.brightness;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Material(
          color: cs.surface,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: AppUiTokens.subHeaderHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 32),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: AppUiTokens.softPrimaryFill(cs, brightness),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color:
                                  AppUiTokens.softPrimaryBorder(cs, brightness),
                              width: 1,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(icon, size: 15, color: cs.primary),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: (theme.textTheme.titleSmall ??
                                            const TextStyle())
                                        .copyWith(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.1,
                                      color: cs.primary,
                                      height: 1.2,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (badge != null) ...<Widget>[
                    const SizedBox(width: 8),
                    badge!,
                  ],
                  if (trailing != null) ...<Widget>[
                    const SizedBox(width: 8),
                    trailing!,
                  ],
                ],
              ),
            ),
          ),
        ),
        if (showBottomDivider) const Divider(height: 1),
      ],
    );
  }
}

/// Rounded tinted icon container built with DecoratedBox/SizedBox so list
/// rows keep their outer Container intact for layout and test invariants.
final class AppIconBadge extends StatelessWidget {
  const AppIconBadge({
    super.key,
    required this.icon,
    this.size = 38.0,
    this.iconSize = 20.0,
    this.radius = AppUiTokens.badgeRadius,
    this.backgroundColor,
    this.foregroundColor,
  });

  final IconData icon;
  final double size;
  final double iconSize;
  final double radius;
  final Color? backgroundColor;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: backgroundColor ?? cs.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Center(
          child: Icon(
            icon,
            size: iconSize,
            color: foregroundColor ?? cs.primary,
          ),
        ),
      ),
    );
  }
}

/// Unified 16px hairline-bordered card with optional icon/title header.
final class AppSurfaceCard extends StatelessWidget {
  const AppSurfaceCard({
    super.key,
    required this.child,
    this.icon,
    this.title,
    this.subtitle,
    this.trailing,
    this.padding = const EdgeInsets.all(16),
    this.margin = EdgeInsets.zero,
    this.backgroundColor,
    this.onTap,
    this.expanded = true,
    this.onHeaderTap,
    this.headerKey,
  });

  final Widget child;
  final IconData? icon;
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;
  final Color? backgroundColor;
  final VoidCallback? onTap;
  final bool expanded;
  final VoidCallback? onHeaderTap;
  final Key? headerKey;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final bool hasHeader =
        icon != null || title != null || subtitle != null || trailing != null;
    final bool collapsible = onHeaderTap != null;

    final Widget headerContent = Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Row(
        children: <Widget>[
          if (icon != null) ...<Widget>[
            AppIconBadge(icon: icon!),
            const SizedBox(width: 12),
          ],
          if (title != null || subtitle != null)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (title != null)
                    Text(
                      title!,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            )
          else
            const Spacer(),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: 8),
            trailing!,
          ],
          if (collapsible) ...<Widget>[
            const SizedBox(width: 8),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0.0,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              child: Icon(
                Icons.expand_more_rounded,
                size: 22,
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );

    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (hasHeader)
          collapsible
              ? Semantics(
                  button: true,
                  expanded: expanded,
                  child: InkWell(
                    key: headerKey,
                    onTap: onHeaderTap,
                    child: headerContent,
                  ),
                )
              : headerContent,
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: expanded
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (hasHeader)
                      Divider(
                        height: 1,
                        color: cs.outlineVariant.withValues(alpha: 0.3),
                      ),
                    Padding(padding: padding, child: child),
                  ],
                )
              : const SizedBox.shrink(),
        ),
      ],
    );

    return Card(
      margin: margin,
      color: backgroundColor,
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? body : InkWell(onTap: onTap, child: body),
    );
  }
}

/// Centered empty-state view with tinted badge, title, subtitle, and optional CTA.
final class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AppIconBadge(
                icon: icon,
                size: 60,
                iconSize: 28,
                radius: 18,
                backgroundColor: cs.primary.withValues(alpha: 0.10),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ],
              if (action != null) ...<Widget>[
                const SizedBox(height: 16),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact pill status badge.
final class AppStatusBadge extends StatelessWidget {
  const AppStatusBadge({
    super.key,
    required this.label,
    this.backgroundColor,
    this.foregroundColor,
  });

  final String label;
  final Color? backgroundColor;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundColor ??
            AppUiTokens.softPrimaryFill(cs, theme.brightness),
        borderRadius: BorderRadius.circular(AppUiTokens.skeletonRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: foregroundColor ?? cs.primary,
            letterSpacing: 0.3,
          ),
        ),
      ),
    );
  }
}

/// Tonal pill button / filter chip using Soft Primary hierarchy when active.
final class AppCapsulePill extends StatelessWidget {
  const AppCapsulePill({
    super.key,
    required this.icon,
    required this.label,
    this.trailingIcon,
    this.tooltip,
    this.active = false,
    this.enabled = true,
    this.maxWidth = 180,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final IconData? trailingIcon;
  final String? tooltip;
  final bool active;
  final bool enabled;
  final double maxWidth;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final Brightness brightness = theme.brightness;
    final Color activeFg = cs.primary;
    final Widget content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            icon,
            size: 15,
            color: active ? activeFg : cs.onSurfaceVariant,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                fontSize: 12,
                color: active ? activeFg : cs.onSurface,
              ),
            ),
          ),
          if (trailingIcon != null) ...<Widget>[
            const SizedBox(width: 4),
            Icon(
              trailingIcon,
              size: 14,
              color: active ? activeFg : cs.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );

    Widget pill = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxWidth,
        minHeight: 34,
      ),
      child: Material(
        color: active
            ? AppUiTokens.softPrimaryFill(cs, brightness)
            : cs.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: active
                ? AppUiTokens.softPrimaryBorder(cs, brightness)
                : cs.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: (!enabled || onTap == null)
            ? content
            : InkWell(onTap: onTap, child: content),
      ),
    );

    if (tooltip != null && tooltip!.isNotEmpty) {
      pill = Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: pill,
      );
    }

    if (!enabled) {
      pill = Opacity(opacity: 0.45, child: pill);
    }

    return Semantics(
      button: onTap != null,
      selected: active,
      enabled: enabled,
      label: tooltip ?? label,
      child: pill,
    );
  }
}

/// Borderless 24px rounded search capsule matching Crawler Mobile.
final class AppSearchCapsule extends StatelessWidget {
  const AppSearchCapsule({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hintText,
    this.fieldKey,
    this.clearTooltip,
    this.onChanged,
    this.onSubmitted,
    this.onCleared,
    this.onTap,
    this.leading,
    this.trailing,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final Key? fieldKey;
  final String? clearTooltip;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onCleared;
  final VoidCallback? onTap;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final TextScaler textScaler = MediaQuery.textScalerOf(context);
    final double scaled = textScaler.scale(18) + 26;
    final double minHeight = scaled < 46.0 ? 46.0 : scaled;

    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[focusNode, controller]),
      builder: (BuildContext context, Widget? _) {
        final bool focused = focusNode.hasFocus;
        final bool hasQuery = controller.text.isNotEmpty;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: leading == null ? cs.surfaceContainerLow : cs.surfaceContainer,
            borderRadius: BorderRadius.circular(24),
            border: focused
                ? Border.all(color: cs.primary, width: leading == null ? 1.5 : 1)
                : null,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                leading == null ? 14 : 4,
                4,
                trailing != null ? 5 : (hasQuery ? 4 : 14),
                4,
              ),
              child: Row(
                children: <Widget>[
                  if (leading != null) leading!,
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        onTap?.call();
                        focusNode.requestFocus();
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: <Widget>[
                            if (leading == null) ...[
                              Icon(
                                Icons.search_rounded,
                                size: 19,
                                color: focused ? cs.primary : cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 8),
                            ] else
                              const SizedBox(width: 4),
                            Expanded(
                              child: TextField(
                                key: fieldKey,
                                controller: controller,
                                focusNode: focusNode,
                                onTap: onTap,
                                onChanged: onChanged,
                                onSubmitted: onSubmitted,
                                textInputAction: TextInputAction.search,
                                style: theme.textTheme.bodyMedium,
                                decoration: InputDecoration(
                                  hintText: hintText,
                                  hintStyle:
                                      theme.textTheme.bodyMedium?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  filled: false,
                                  isCollapsed: true,
                                  contentPadding: EdgeInsets.zero,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (hasQuery)
                    IconButton(
                      tooltip: clearTooltip,
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      constraints: const BoxConstraints(
                        minWidth: 34,
                        minHeight: 34,
                      ),
                      onPressed: () {
                        controller.clear();
                        if (onCleared != null) {
                          onCleared!();
                        } else {
                          onChanged?.call('');
                        }
                      },
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  if (trailing != null) ...<Widget>[
                    const SizedBox(width: 4),
                    trailing!,
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Option descriptor for [showAppOptionsSheet].
final class AppSheetOption<T> {
  const AppSheetOption({
    required this.value,
    required this.label,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.enabled = true,
    this.destructive = false,
    this.selected = false,
    this.dividerBefore = false,
    this.optionKey,
  });

  final T value;
  final String label;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final bool enabled;
  final bool destructive;
  final bool selected;
  final bool dividerBefore;
  final Key? optionKey;
}

final class _AppSheetChoice<T> {
  const _AppSheetChoice(this.value);
  final T value;
}

/// Presents a bottom-up auto-fit option sheet capped at 2/3 of viewport height.
Future<T?> showAppOptionsSheet<T>(
  BuildContext context, {
  required String title,
  String? subtitle,
  required List<AppSheetOption<T>> options,
  ValueChanged<T>? onSelected,
  Key? sheetKey,
}) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final double screenHeight = MediaQuery.sizeOf(context).height;
  final double viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
  final double maxSheetHeight =
      math.max(120.0, screenHeight * 2 / 3 - viewInsetsBottom);
  final _AppSheetChoice<T>? picked =
      await showModalBottomSheet<_AppSheetChoice<T>>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxWidth: 640,
      maxHeight: maxSheetHeight,
    ),
    builder: (BuildContext ctx) {
      final ThemeData theme = Theme.of(ctx);
      final ColorScheme cs = theme.colorScheme;
      final Color disabledColor = cs.onSurface.withValues(alpha: 0.38);
      return SafeArea(
        key: sheetKey,
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle != null &&
                        subtitle.trim().isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        subtitle.trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              for (final AppSheetOption<T> option in options) ...<Widget>[
                if (option.dividerBefore)
                  Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: cs.outlineVariant.withValues(alpha: 0.35),
                  ),
                ListTile(
                  key: option.optionKey,
                  enabled: option.enabled,
                  leading: option.icon == null
                      ? null
                      : Icon(
                          option.icon,
                          color: !option.enabled
                              ? disabledColor
                              : (option.destructive
                                  ? cs.error
                                  : (option.selected
                                      ? cs.primary
                                      : (option.iconColor ??
                                          cs.onSurfaceVariant))),
                        ),
                  title: Text(
                    option.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: !option.enabled
                        ? null
                        : (option.destructive
                            ? TextStyle(
                                color: cs.error,
                                fontWeight: FontWeight.w600,
                              )
                            : (option.selected
                                ? TextStyle(
                                    color: cs.primary,
                                    fontWeight: FontWeight.w600,
                                  )
                                : null)),
                  ),
                  subtitle:
                      option.subtitle != null && option.subtitle!.isNotEmpty
                          ? Text(
                              option.subtitle!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            )
                          : null,
                  trailing: option.selected
                      ? Icon(Icons.check_circle, color: cs.primary)
                      : null,
                  onTap: option.enabled
                      ? () =>
                          Navigator.of(ctx).pop(_AppSheetChoice<T>(option.value))
                      : null,
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );
  if (picked == null || !context.mounted) return null;
  onSelected?.call(picked.value);
  return picked.value;
}
