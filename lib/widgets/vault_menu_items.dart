import 'package:flutter/material.dart';

import 'app_breakpoints.dart';
import 'app_ui_components.dart';

/// Shares the same actions between mobile sheets and desktop popups.
class VaultMenuButton<T> extends StatelessWidget {
  const VaultMenuButton({
    super.key,
    required this.title,
    required this.itemBuilder,
    required this.onSelected,
    this.icon,
    this.padding = const EdgeInsets.all(8),
    this.style,
    this.constraints,
    this.tooltip,
    this.position,
    this.borderRadius,
  });

  final String title;
  final List<AppSheetOption<T>> Function(BuildContext) itemBuilder;
  final ValueChanged<T> onSelected;
  final Icon? icon;
  final EdgeInsets padding;
  final ButtonStyle? style;
  final BoxConstraints? constraints;
  final String? tooltip;
  final PopupMenuPosition? position;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    if (AppBreakpoints.isCompact(context)) {
      return IconButton(
        tooltip: tooltip ?? MaterialLocalizations.of(context).showMenuTooltip,
        padding: padding,
        style: style,
        constraints: constraints,
        icon: icon ?? const Icon(Icons.more_vert_rounded),
        onPressed: () => showAppOptionsSheet<T>(
          context,
          title: title,
          options: itemBuilder(context),
          onSelected: onSelected,
        ),
      );
    }
    return PopupMenuButton<T>(
      tooltip: tooltip,
      position: position,
      borderRadius: borderRadius,
      padding: padding,
      icon: icon,
      style: style,
      constraints: constraints,
      onSelected: onSelected,
      itemBuilder: (ctx) => [
        for (final option in itemBuilder(ctx))
          vaultPopupMenuItem(
            key: option.optionKey,
            enabled: option.enabled,
            value: option.value,
            icon: option.icon,
            label: option.label,
          ),
      ],
    );
  }
}

PopupMenuItem<T> vaultPopupMenuItem<T>({
  Key? key,
  bool enabled = true,
  required T value,
  required IconData? icon,
  required String label,
}) {
  return PopupMenuItem(
    key: key,
    enabled: enabled,
    value: value,
    child: ListTile(
      leading: icon == null ? null : Icon(icon, size: 22),
      title: Text(label),
      contentPadding: EdgeInsets.zero,
      dense: true,
      visualDensity: VisualDensity.compact,
    ),
  );
}
