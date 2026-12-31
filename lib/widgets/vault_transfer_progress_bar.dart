import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../services/transfer_service.dart';
import '../utils/transfer_format.dart';

/// One pinned row below My Vault search, shared by both transfer directions.
class VaultTransferProgressBar extends StatelessWidget {
  const VaultTransferProgressBar({
    super.key,
    required this.queue,
    required this.onOpen,
  });

  final TransferQueue queue;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final labels = context.watch<AppSettingsProvider>().labels;
    final cs = Theme.of(context).colorScheme;
    return StreamBuilder<void>(
      stream: queue.changes.stream,
      builder: (context, _) {
        final uploads = <TransferTask>[];
        final downloads = <TransferTask>[];
        for (final task in queue.tasks) {
          if (task.status != TransferStatus.running) continue;
          if (task.kind == TransferKind.upload) uploads.add(task);
          if (task.kind == TransferKind.download) downloads.add(task);
        }
        if (uploads.isEmpty && downloads.isEmpty) {
          return const SizedBox.shrink();
        }

        return Semantics(
          button: true,
          label: labels['transfers_title'],
          child: InkWell(
            key: const ValueKey('vault-transfer-progress'),
            onTap: onOpen,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 5, 10, 7),
                child: Row(
                  children: [
                    if (uploads.isNotEmpty)
                      Expanded(
                        child: _DirectionProgress(
                          tasks: uploads,
                          label: labels['upload_action_start']!,
                          icon: Icons.arrow_upward_rounded,
                          color: cs.primary,
                        ),
                      ),
                    if (uploads.isNotEmpty && downloads.isNotEmpty)
                      const SizedBox(width: 20),
                    if (downloads.isNotEmpty)
                      Expanded(
                        child: _DirectionProgress(
                          tasks: downloads,
                          label: labels['action_download']!,
                          icon: Icons.arrow_downward_rounded,
                          color: cs.tertiary,
                        ),
                      ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DirectionProgress extends StatelessWidget {
  const _DirectionProgress({
    required this.tasks,
    required this.label,
    required this.icon,
    required this.color,
  });

  final List<TransferTask> tasks;
  final String label;
  final IconData icon;
  final Color color;

  // Queue changes report status transitions. Frame-by-frame progress belongs
  // to each task, so only this direction rebuilds as its files advance.
  Stream<void> get _updates => Stream<void>.multi((events) {
    final subscriptions = [
      for (final task in tasks) task.progress.listen((_) => events.add(null)),
    ];
    events.onCancel = () {
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
    };
  });

  double? get _fraction {
    int size(TransferTask task) => task.totalBytes ?? task.lastStats.bytesTotal;
    final weighted = tasks.every((t) => size(t) > 0);
    var total = 0;
    var progressed = 0.0;
    for (final task in tasks) {
      final weight = weighted ? size(task) : 1;
      total += weight;
      // Encrypted uploads report overall progress separately from stage bytes.
      progressed += weight * task.lastProgress.clamp(0.0, 1.0);
    }
    if (!weighted && progressed == 0) return null;
    return progressed / total;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w600,
      height: 1.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final title = tasks.length > 1 ? '$label · ${tasks.length}' : label;
    final activeBots = {
      for (final task in tasks)
        if (task.uploaderType == 'bot' &&
            task.uploaderLabel != null &&
            task.uploaderLabel!.isNotEmpty)
          task.uploaderLabel!,
    }.toList(growable: false);
    final botBadgeText = activeBots.isEmpty
        ? null
        : (activeBots.length == 1
            ? activeBots.first
            : '${activeBots.first} +${activeBots.length - 1}');
    return StreamBuilder<void>(
      stream: _updates,
      builder: (context, _) {
        final fraction = _fraction;
        final speed = tasks.fold<double>(
          0,
          (n, t) => n + t.lastStats.bytesPerSecond,
        );
        return Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(icon, size: 16, color: color),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LayoutBuilder(
                    builder: (context, box) {
                      final scale =
                          MediaQuery.textScalerOf(context).scale(12) / 12;
                      final showBotBadge =
                          botBadgeText != null && box.maxWidth >= 150 * scale;
                      return Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: style,
                                  ),
                                ),
                                if (showBotBadge) ...[
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: ConstrainedBox(
                                      constraints:
                                          const BoxConstraints(maxWidth: 110),
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: color.withValues(alpha: 0.12),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1.5,
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.smart_toy_outlined,
                                                size: 11,
                                                color: color,
                                              ),
                                              const SizedBox(width: 3),
                                              Flexible(
                                                child: Text(
                                                  botBadgeText,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: style?.copyWith(
                                                    fontSize: 10.5,
                                                    color: color,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (speed > 0 && box.maxWidth >= 200 * scale) ...[
                            Text(
                              formatTransferSpeed(speed),
                              style: style?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          if (fraction != null)
                            Text(
                              '${(fraction * 100).round()}%',
                              style: style?.copyWith(color: color),
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 5),
                  ExcludeSemantics(
                    child: LinearProgressIndicator(
                      value: fraction,
                      minHeight: 4,
                      borderRadius: BorderRadius.circular(4),
                      color: color,
                      backgroundColor: color.withValues(alpha: 0.14),
                      stopIndicatorRadius: 0,
                      trackGap: 0,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
