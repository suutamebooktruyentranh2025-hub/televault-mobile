import 'package:flutter/material.dart';

import '../theme/crawler_theme.dart';
import '../theme/theme_preset_ids.dart';

/// Interactive grid of preset palette cards displaying live swatches, name, and desc.
final class ThemeCardPicker extends StatelessWidget {
  const ThemeCardPicker({
    super.key,
    required this.selectedThemeId,
    required this.localizedStrings,
    required this.onThemeSelected,
  });

  final String selectedThemeId;
  final Map<String, String> localizedStrings;
  final ValueChanged<String> onThemeSelected;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final String normalizedSelectedId = normalizeThemePresetId(selectedThemeId);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final int crossAxisCount = constraints.maxWidth >= 460 ? 3 : 2;
        const double spacing = 10;
        final double itemWidth =
            (constraints.maxWidth - (spacing * (crossAxisCount - 1))) /
                crossAxisCount;

        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: <Widget>[
            for (final ThemePresetDescriptor preset in CrawlerTheme.presets)
              SizedBox(
                width: itemWidth > 0 ? itemWidth : null,
                child: _ThemeCard(
                  preset: preset,
                  isSelected: preset.id == normalizedSelectedId,
                  isDark: isDark,
                  labels: localizedStrings,
                  onTap: () => onThemeSelected(preset.id),
                ),
              ),
          ],
        );
      },
    );
  }
}

final class _ThemeCard extends StatelessWidget {
  const _ThemeCard({
    required this.preset,
    required this.isSelected,
    required this.isDark,
    required this.labels,
    required this.onTap,
  });

  final ThemePresetDescriptor preset;
  final bool isSelected;
  final bool isDark;
  final Map<String, String> labels;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final ColorScheme previewScheme =
        isDark ? preset.darkScheme : preset.lightScheme;
    final List<Color> currentSwatches =
        isDark ? preset.darkSwatches : preset.lightSwatches;

    final String title = labels[preset.nameKey] ?? preset.id;
    final String desc = labels[preset.descKey] ?? '';

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey<String>('theme-card-${preset.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isSelected
                ? cs.primaryContainer.withValues(alpha: isDark ? 0.45 : 0.65)
                : cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isSelected
                  ? cs.primary
                  : cs.outlineVariant.withValues(alpha: isDark ? 0.65 : 0.8),
              width: isSelected ? 2.0 : 1.0,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: previewScheme.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: previewScheme.outlineVariant,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3.5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          for (int i = 0; i < currentSwatches.length; i++)
                            Padding(
                              padding: EdgeInsets.only(left: i == 0 ? 0 : 3),
                              child: SizedBox.square(
                                dimension: 12,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: currentSwatches[i],
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: previewScheme.outline
                                          .withValues(alpha: 0.55),
                                      width: 0.8,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (isSelected)
                    SizedBox.square(
                      dimension: 20,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: cs.primary,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.check,
                          size: 13,
                          color: cs.onPrimary,
                        ),
                      ),
                    )
                  else
                    SizedBox.square(
                      dimension: 20,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: cs.outlineVariant.withValues(alpha: 0.65),
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: isSelected ? cs.onPrimaryContainer : cs.onSurface,
                ),
              ),
              if (desc.isNotEmpty) ...<Widget>[
                const SizedBox(height: 2),
                Text(
                  desc,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11,
                    height: 1.25,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
