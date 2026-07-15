import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/vault_provider.dart';
import '../utils/trash.dart';

/// A single entry displayed inside [VaultBreadcrumbBar].
final class VaultBreadcrumbItem {
  const VaultBreadcrumbItem({
    required this.label,
    required this.path,
    this.icon,
    this.activeIcon,
  });

  final String label;
  final String path;
  final IconData? icon;
  final IconData? activeIcon;
}

/// Responsive breadcrumb bar with:
/// - Soft Primary active segment and Ghost ancestor buttons
/// - Fixed leading Back/Up button when deeper than root
/// - Compact icon-only root on narrow layouts when deep
/// - Smart middle-segment collapsing behind a `•••` popup menu
/// - Conditional truncation tooltips and dynamic edge fade + auto-scroll
class VaultBreadcrumbBar extends StatefulWidget {
  const VaultBreadcrumbBar({
    super.key,
    required this.items,
    required this.onSelectPath,
    this.onGoUp,
    this.backTooltip,
    this.overflowTooltip,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    this.compactRootWhenDeep = true,
    this.collapseThreshold,
  });

  final List<VaultBreadcrumbItem> items;
  final ValueChanged<String> onSelectPath;
  final VoidCallback? onGoUp;
  final String? backTooltip;
  final String? overflowTooltip;
  final EdgeInsetsGeometry padding;
  final bool compactRootWhenDeep;
  final int? collapseThreshold;

  @override
  State<VaultBreadcrumbBar> createState() => _VaultBreadcrumbBarState();
}

class _VaultBreadcrumbBarState extends State<VaultBreadcrumbBar> {
  final ScrollController _scrollController = ScrollController();
  bool _canScrollLeft = false;
  bool _canScrollRight = false;
  String _lastPathSignature = '';

  String get _pathSignature => widget.items.map((e) => e.path).join('|');

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_updateEdgeFades);
    _lastPathSignature = _pathSignature;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScroll(scrollToEnd: true);
    });
  }

  @override
  void didUpdateWidget(VaultBreadcrumbBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextSig = _pathSignature;
    final changed = nextSig != _lastPathSignature;
    if (changed) {
      _lastPathSignature = nextSig;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScroll(scrollToEnd: changed);
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_updateEdgeFades);
    _scrollController.dispose();
    super.dispose();
  }

  void _updateEdgeFades() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final left = pos.pixels > 2.0;
    final right = pos.pixels < pos.maxScrollExtent - 2.0;
    if (left != _canScrollLeft || right != _canScrollRight) {
      setState(() {
        _canScrollLeft = left;
        _canScrollRight = right;
      });
    }
  }

  void _syncScroll({required bool scrollToEnd}) {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (scrollToEnd && pos.maxScrollExtent > 0) {
      _scrollController
          .animateTo(
            pos.maxScrollExtent,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(_updateEdgeFades);
      return;
    }
    _updateEdgeFades();
  }

  Widget _buildEdgeFade({
    required double viewportWidth,
    required Widget child,
  }) {
    if (!_canScrollLeft && !_canScrollRight) return child;
    final fadeStop = viewportWidth > 0
        ? (18.0 / viewportWidth).clamp(0.0, 0.25)
        : 0.08;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        return LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            _canScrollLeft ? Colors.transparent : Colors.black,
            Colors.black,
            Colors.black,
            _canScrollRight ? Colors.transparent : Colors.black,
          ],
          stops: [
            0.0,
            _canScrollLeft ? fadeStop : 0.0,
            _canScrollRight ? 1.0 - fadeStop : 1.0,
            1.0,
          ],
        ).createShader(bounds);
      },
      child: child,
    );
  }

  Widget _buildBackButton(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: widget.backTooltip ?? 'Up',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: cs.primary.withValues(alpha: 0.08),
          splashColor: cs.primary.withValues(alpha: 0.12),
          onTap: widget.onGoUp,
          child: SizedBox(
            width: 32,
            height: 32,
            child: Icon(
              Icons.arrow_back_rounded,
              size: 18,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSeparator(ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: Icon(
        Icons.chevron_right_rounded,
        size: 14,
        color: cs.onSurfaceVariant.withValues(alpha: 0.45),
      ),
    );
  }

  Widget _buildOverflowChip(
    BuildContext context,
    List<VaultBreadcrumbItem> hiddenItems,
  ) {
    final cs = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      tooltip: widget.overflowTooltip ?? '',
      padding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: widget.onSelectPath,
      itemBuilder: (context) => [
        for (final hidden in hiddenItems)
          PopupMenuItem<String>(
            value: hidden.path,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  hidden.icon ?? Icons.folder_outlined,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    hidden.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
      ],
      child: SizedBox(
        width: 30,
        height: 30,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.more_horiz_rounded,
            size: 16,
            color: cs.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildCompactRoot(
    BuildContext context,
    VaultBreadcrumbItem item, {
    required bool isLast,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final bg = isLast
        ? cs.primary.withValues(alpha: isDark ? 0.16 : 0.12)
        : cs.surfaceContainerHighest.withValues(alpha: 0.50);
    final border = isLast
        ? cs.primary.withValues(alpha: isDark ? 0.30 : 0.24)
        : Colors.transparent;
    final fg = isLast ? cs.primary : cs.onSurfaceVariant;

    return Semantics(
      button: !isLast,
      selected: isLast,
      label: item.label,
      child: Tooltip(
        message: item.label,
        child: Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: border, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            hoverColor: cs.primary.withValues(alpha: 0.08),
            splashColor: cs.primary.withValues(alpha: 0.12),
            onTap: isLast ? null : () => widget.onSelectPath(item.path),
            child: SizedBox(
              width: 32,
              height: 32,
              child: Icon(
                isLast ? (item.activeIcon ?? item.icon) : item.icon,
                size: 16,
                color: fg,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSegment(
    BuildContext context,
    VaultBreadcrumbItem item, {
    required bool isLast,
    required double maxWidth,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final iconData = isLast ? (item.activeIcon ?? item.icon) : item.icon;
    final horizontalPad = isLast ? 10.0 : 8.0;
    const iconSize = 15.0;
    const iconGap = 5.0;
    // Subtract padding, border (1px each side), and optional leading icon.
    final maxTextWidth = math.max(
      24.0,
      maxWidth -
          (horizontalPad * 2) -
          2.0 -
          (iconData != null ? iconSize + iconGap : 0.0),
    );

    final bg = isLast
        ? cs.primary.withValues(alpha: isDark ? 0.16 : 0.12)
        : Colors.transparent;
    final border = isLast
        ? cs.primary.withValues(alpha: isDark ? 0.30 : 0.24)
        : Colors.transparent;
    final fg = isLast ? cs.primary : cs.onSurfaceVariant;
    final textStyle = (theme.textTheme.titleSmall ?? const TextStyle()).copyWith(
      fontSize: 13,
      fontWeight: isLast ? FontWeight.w600 : FontWeight.w500,
      letterSpacing: isLast ? -0.1 : 0.0,
      color: fg,
      height: 1.2,
    );

    return Semantics(
      button: !isLast,
      selected: isLast,
      label: item.label,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, minHeight: 32),
        child: Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: border, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            hoverColor: cs.primary.withValues(alpha: 0.08),
            splashColor: cs.primary.withValues(alpha: 0.12),
            onTap: isLast ? null : () => widget.onSelectPath(item.path),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPad,
                vertical: 5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (iconData != null) ...[
                    Icon(iconData, size: iconSize, color: fg),
                    const SizedBox(width: iconGap),
                  ],
                  Flexible(
                    child: _TruncatedBreadcrumbLabel(
                      text: item.label,
                      style: textStyle,
                      maxTextWidth: maxTextWidth,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final showBack = widget.onGoUp != null && items.length > 1;

    return Padding(
      padding: widget.padding,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availableWidth =
              constraints.maxWidth.isFinite ? constraints.maxWidth : 600.0;
          final isNarrow = availableWidth < 460;
          final threshold = widget.collapseThreshold ?? (isNarrow ? 4 : 5);
          final shouldCollapse = items.length >= threshold && items.length >= 4;
          final compactRoot = widget.compactRootWhenDeep &&
              availableWidth < 420 &&
              items.length >= 3 &&
              items.first.icon != null;

          final hiddenItems = shouldCollapse
              ? items.sublist(1, items.length - 2)
              : const <VaultBreadcrumbItem>[];
          final activeMaxWidth = isNarrow
              ? math.min(220.0, availableWidth * 0.56).clamp(80.0, 220.0)
              : 260.0;
          final ancestorMaxWidth = isNarrow ? 136.0 : 176.0;

          final trailChildren = <Widget>[];
          if (shouldCollapse) {
            final root = items.first;
            trailChildren.add(
              compactRoot
                  ? _buildCompactRoot(context, root, isLast: false)
                  : _buildSegment(
                      context,
                      root,
                      isLast: false,
                      maxWidth: ancestorMaxWidth,
                    ),
            );
            trailChildren.add(_buildSeparator(cs));
            trailChildren.add(_buildOverflowChip(context, hiddenItems));
            for (var i = items.length - 2; i < items.length; i++) {
              final isLast = i == items.length - 1;
              trailChildren.add(_buildSeparator(cs));
              trailChildren.add(
                _buildSegment(
                  context,
                  items[i],
                  isLast: isLast,
                  maxWidth: isLast ? activeMaxWidth : ancestorMaxWidth,
                ),
              );
            }
          } else {
            for (var i = 0; i < items.length; i++) {
              if (i > 0) trailChildren.add(_buildSeparator(cs));
              final item = items[i];
              final isLast = i == items.length - 1;
              if (i == 0 && compactRoot) {
                trailChildren.add(
                  _buildCompactRoot(context, item, isLast: isLast),
                );
              } else {
                trailChildren.add(
                  _buildSegment(
                    context,
                    item,
                    isLast: isLast,
                    maxWidth: isLast ? activeMaxWidth : ancestorMaxWidth,
                  ),
                );
              }
            }
          }

          final scrollWidth = math.max(
            0.0,
            availableWidth - (showBack ? 36.0 : 0.0),
          );

          final scrollView = NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _updateEdgeFades();
              });
              return false;
            },
            child: SingleChildScrollView(
              controller: _scrollController,
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: trailChildren,
              ),
            ),
          );

          return Row(
            children: [
              if (showBack) ...[
                _buildBackButton(context),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: _buildEdgeFade(
                  viewportWidth: scrollWidth,
                  child: scrollView,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _TruncatedBreadcrumbLabel extends StatelessWidget {
  const _TruncatedBreadcrumbLabel({
    required this.text,
    required this.style,
    required this.maxTextWidth,
  });

  final String text;
  final TextStyle style;
  final double maxTextWidth;

  @override
  Widget build(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final isOverflowing = painter.width > maxTextWidth;
    painter.dispose();

    final labelWidget = Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );

    if (!isOverflowing) return labelWidget;
    return Tooltip(
      message: text,
      child: labelWidget,
    );
  }
}

/// Vault-connected breadcrumb bound to [VaultProvider] and [AppSettingsProvider].
class DriveBreadcrumb extends StatelessWidget {
  static const rootLabel = 'My Drive';

  const DriveBreadcrumb({super.key});

  @override
  Widget build(BuildContext context) {
    final vp = context.watch<VaultProvider>();
    final s = context.watch<AppSettingsProvider>().labels;
    final inTrash = isTrashOrInTrash(vp.currentFolder);
    final segments = vp.breadcrumbs.where((seg) => seg != '/').toList();

    final labels = inTrash
        ? [s['nav_trash'] ?? 'Trash', ...segments.skip(1)]
        : [s['my_drive'] ?? rootLabel, ...segments];
    final targets = inTrash
        ? [
            kTrashFolder,
            for (var i = 1; i < segments.length; i++)
              '/${segments.sublist(0, i + 1).join('/')}/',
          ]
        : [
            '/',
            for (var i = 0; i < segments.length; i++)
              '/${segments.sublist(0, i + 1).join('/')}/',
          ];

    final items = [
      for (var i = 0; i < labels.length; i++)
        VaultBreadcrumbItem(
          label: labels[i],
          path: targets[i],
          icon: i == 0
              ? (inTrash ? Icons.delete_outline_rounded : Icons.cloud_outlined)
              : null,
          activeIcon: i == 0
              ? (inTrash ? Icons.delete_rounded : Icons.cloud_rounded)
              : null,
        ),
    ];

    return VaultBreadcrumbBar(
      items: items,
      onSelectPath: vp.goTo,
      onGoUp: targets.length > 1
          ? () => vp.goTo(targets[targets.length - 2])
          : null,
      backTooltip: s['pick_folder_up'],
      overflowTooltip: s['breadcrumb_more_folders'],
    );
  }
}
