import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/app_update_provider.dart';
import 'app_update_modal.dart';

/// Compact Tier-2 Soft Primary strip shown when a newer GitHub Release exists.
final class AppUpdateBannerStrip extends StatelessWidget {
  const AppUpdateBannerStrip({
    super.key,
    required this.updater,
    this.onOpenModal,
  });

  final AppUpdateProvider updater;
  final VoidCallback? onOpenModal;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final version = updater.remoteVersion ?? '';
    final message = settings.t('update_banner_message', {'version': version});

    return Material(
      color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: cs.primary.withValues(alpha: isDark ? 0.30 : 0.24),
            ),
          ),
        ),
        child: InkWell(
          onTap: onOpenModal ??
              () async {
                final snapshot = updater.lastResult;
                if (snapshot == null || !context.mounted || updater.modalOpen) {
                  return;
                }
                updater.setModalOpen(true);
                try {
                  await showAppUpdateModal(
                    context: context,
                    result: snapshot,
                    labels: settings.labels,
                    isVietnamese: settings.locale.name == 'vi',
                    onSkipVersion: updater.skipUpdateVersion,
                    onRemindLater: updater.acknowledgeUpdateAnnouncement,
                  );
                } finally {
                  updater.setModalOpen(false);
                }
              },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
            child: Row(
              children: [
                Icon(
                  Icons.system_update_alt_rounded,
                  size: 18,
                  color: cs.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  constraints: const BoxConstraints.tightFor(
                    width: 32,
                    height: 32,
                  ),
                  padding: EdgeInsets.zero,
                  iconSize: 18,
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: updater.dismissUpdateBanner,
                  icon: Icon(Icons.close_rounded, color: cs.primary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
