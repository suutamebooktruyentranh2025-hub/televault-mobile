import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/session_provider.dart';
import '../services/transfer_service.dart';
import '../services/vault_service.dart';
import '../utils/transfer_format.dart';
import 'app_ui_components.dart';

class TransferTaskTile extends StatelessWidget {
  final TransferTask task;
  final TransferQueue queue;
  final AppSettingsProvider settings;

  const TransferTaskTile({
    super.key,
    required this.task,
    required this.queue,
    required this.settings,
  });

  VaultService? _maybeVault(BuildContext context) {
    try {
      return context.read<SessionProvider>().vault;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final vault = _maybeVault(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final (IconData icon, Color fg, Color bg) = switch (task.status) {
      TransferStatus.done => (
          Icons.check_circle_rounded,
          cs.tertiary,
          cs.tertiary.withValues(alpha: 0.12),
        ),
      TransferStatus.failed => (
          Icons.error_outline_rounded,
          cs.error,
          cs.error.withValues(alpha: 0.12),
        ),
      TransferStatus.cancelled => (
          Icons.cancel_outlined,
          cs.onSurfaceVariant,
          cs.surfaceContainerHighest.withValues(alpha: 0.7),
        ),
      TransferStatus.paused => (
          Icons.pause_circle_outline_rounded,
          cs.onSurfaceVariant,
          cs.surfaceContainerHighest.withValues(alpha: 0.7),
        ),
      TransferStatus.running => (
          Icons.sync_rounded,
          cs.primary,
          cs.primary.withValues(alpha: 0.12),
        ),
      TransferStatus.queued => (
          Icons.schedule_rounded,
          cs.onSurfaceVariant,
          cs.surfaceContainerHighest.withValues(alpha: 0.7),
        ),
    };

    return StreamBuilder<TransferProgressInfo>(
      stream: task.stats,
      initialData: task.lastStats,
      builder: (context, statsSnap) {
        return StreamBuilder<double>(
          stream: task.progress,
          initialData: task.lastProgress,
          builder: (context, progressSnap) {
            final stats = statsSnap.data ?? TransferProgressInfo.empty;
            final fraction = progressSnap.data ?? 0;
            return ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 4,
              ),
              leading: AppIconBadge(
                icon: icon,
                size: 36,
                iconSize: 19,
                radius: 10,
                backgroundColor: bg,
                foregroundColor: fg,
              ),
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      task.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (task.kind == TransferKind.upload &&
                      ((task.uploaderType == 'bot' &&
                              task.uploaderLabel != null &&
                              task.uploaderLabel!.isNotEmpty) ||
                          task.uploaderType == 'account')) ...[
                    const SizedBox(width: 6),
                    _UploaderPill(
                      isBot: task.uploaderType == 'bot',
                      label: task.uploaderType == 'bot'
                          ? task.uploaderLabel!
                          : (task.uploaderLabel?.isNotEmpty == true
                              ? task.uploaderLabel!
                              : settings.t('upload_uploader_main_account')),
                    ),
                  ],
                ],
              ),
              subtitle: _subtitle(theme, cs, task, stats, fraction),
              trailing: _trailing(vault, task),
            );
          },
        );
      },
    );
  }

  Widget? _trailing(VaultService? vault, TransferTask task) {
    if (task.canCancel) {
      final cancel = IconButton(
        icon: const Icon(Icons.close_rounded, size: 20),
        tooltip: settings.t('action_cancel'),
        onPressed: () => queue.cancel(task.id),
      );
      if (task.status != TransferStatus.paused) return cancel;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.play_arrow_rounded, size: 20),
            tooltip: settings.t('transfer_resume'),
            onPressed: task.onResume ?? () => queue.startTask(task),
          ),
          cancel,
        ],
      );
    }
    final onRetry =
        task.onRetry ?? (vault != null ? () => vault.retryTransfer(task) : null);
    if (task.canRetry && onRetry != null) {
      return IconButton(
        icon: const Icon(Icons.refresh, size: 18),
        tooltip: settings.t('transfer_retry'),
        onPressed: onRetry,
      );
    }
    return null;
  }

  Widget _subtitle(
    ThemeData theme,
    ColorScheme cs,
    TransferTask task,
    TransferProgressInfo stats,
    double fraction,
  ) {
    switch (task.status) {
      case TransferStatus.running:
        final pct = (fraction * 100).round();
        final speed = formatTransferSpeed(stats.bytesPerSecond);
        final eta = formatTransferEta(stats.eta);
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  minHeight: 5,
                  value: fraction > 0 ? fraction : null,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                settings.t('transfer_progress_line', {
                  'pct': '$pct',
                  'speed': speed,
                  'eta': eta,
                }),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 11.5,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      case TransferStatus.failed:
        return Text(
          !task.restartable
              ? settings.t('tvenc_upload_restart')
              : task.error?.toString() ?? settings.t('upload_status_failed'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
        );
      case TransferStatus.paused:
        return Text(
          settings.t('upload_status_paused'),
          style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        );
      case TransferStatus.queued:
        return Text(
          settings.t('upload_status_queued'),
          style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        );
      case TransferStatus.done:
        return Text(
          settings.t('upload_status_done'),
          style: theme.textTheme.bodySmall?.copyWith(color: cs.tertiary),
        );
      case TransferStatus.cancelled:
        return Text(
          settings.t('upload_status_cancelled'),
          style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        );
    }
  }
}

class _UploaderPill extends StatelessWidget {
  final bool isBot;
  final String label;

  const _UploaderPill({
    required this.isBot,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final fg = isBot ? cs.primary : cs.onSurfaceVariant;
    final bg = isBot
        ? cs.primary.withValues(alpha: 0.12)
        : cs.surfaceContainerHighest.withValues(alpha: 0.7);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 130),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isBot ? Icons.smart_toy_outlined : Icons.person_outline_rounded,
              size: 11,
              color: fg,
            ),
            const SizedBox(width: 3),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 10.5,
                  color: fg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
