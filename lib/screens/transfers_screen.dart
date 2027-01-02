import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../services/transfer_service.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/transfer_task_tile.dart';

enum TransferStatusFilter { all, active, failed, done }

/// Clears completed, cancelled, and failed tasks from [queue] and shows
/// feedback via `ScaffoldMessenger` if present.
void clearFinishedTransfersWithFeedback(
  BuildContext context,
  TransferQueue queue,
  AppSettingsProvider settings,
) {
  final finishedCount = queue.tasks
      .where(
        (t) =>
            t.status == TransferStatus.done ||
            t.status == TransferStatus.cancelled ||
            t.status == TransferStatus.failed,
      )
      .length;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (finishedCount == 0) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(settings.t('transfers_none_to_clear'))),
      );
    return;
  }
  queue.clearFinished();
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          settings.t('transfers_cleared_snack', {'count': '$finishedCount'}),
        ),
      ),
    );
}

class TransfersScreen extends StatefulWidget {
  final bool showAppBar;
  final bool showHeader;

  const TransfersScreen({
    super.key,
    this.showAppBar = true,
    this.showHeader = true,
  });

  @override
  State<TransfersScreen> createState() => _TransfersScreenState();
}

class _TransfersScreenState extends State<TransfersScreen> {
  TransferStatusFilter _filter = TransferStatusFilter.all;
  TransferSectionMode _localMode = TransferSectionMode.upload;
  bool _didAutoSelectInitialMode = false;
  Timer? _floodTickTimer;

  DriveUiProvider? _maybeDriveUi(BuildContext context, {bool listen = false}) {
    try {
      return Provider.of<DriveUiProvider>(context, listen: listen);
    } catch (_) {
      return null;
    }
  }

  void _setMode(TransferSectionMode next) {
    final ui = _maybeDriveUi(context);
    if (ui != null) {
      ui.setTransferSectionMode(next);
    }
    if (mounted) {
      setState(() => _localMode = next);
    }
  }

  void _syncFloodTicker(Duration? remaining) {
    if (remaining != null && _floodTickTimer == null) {
      _floodTickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          _floodTickTimer?.cancel();
          _floodTickTimer = null;
          return;
        }
        setState(() {});
      });
    } else if (remaining == null && _floodTickTimer != null) {
      _floodTickTimer?.cancel();
      _floodTickTimer = null;
    }
  }

  @override
  void dispose() {
    _floodTickTimer?.cancel();
    _floodTickTimer = null;
    super.dispose();
  }

  String _filterLabel(TransferStatusFilter f, Map<String, String> s) =>
      switch (f) {
        TransferStatusFilter.all => s['transfers_filter_all']!,
        TransferStatusFilter.active => s['transfers_filter_active']!,
        TransferStatusFilter.failed => s['transfers_filter_failed']!,
        TransferStatusFilter.done => s['transfers_filter_done']!,
      };

  IconData _filterIcon(TransferStatusFilter f) => switch (f) {
        TransferStatusFilter.all => Icons.all_inclusive_rounded,
        TransferStatusFilter.active => Icons.sync_rounded,
        TransferStatusFilter.failed => Icons.error_outline_rounded,
        TransferStatusFilter.done => Icons.check_circle_outline_rounded,
      };

  bool _matchesFilter(TransferTask t, TransferStatusFilter f) => switch (f) {
        TransferStatusFilter.all => true,
        TransferStatusFilter.active => t.status == TransferStatus.queued ||
            t.status == TransferStatus.running ||
            t.status == TransferStatus.paused,
        TransferStatusFilter.failed => t.status == TransferStatus.failed,
        TransferStatusFilter.done => t.status == TransferStatus.done ||
            t.status == TransferStatus.cancelled,
      };

  List<TransferTask> _applyFilter(List<TransferTask> tasks) =>
      tasks.where((t) => _matchesFilter(t, _filter)).toList();

  void _clearFinished(TransferQueue queue, AppSettingsProvider settings) {
    clearFinishedTransfersWithFeedback(context, queue, settings);
  }

  Future<void> _openFilterSheet(
    List<TransferTask> allKindTasks,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final picked = await showAppOptionsSheet<TransferStatusFilter>(
      context,
      sheetKey: const ValueKey('transfers-filter-sheet'),
      title: s['transfers_filter_title']!,
      options: [
        for (final f in TransferStatusFilter.values)
          AppSheetOption<TransferStatusFilter>(
            optionKey: ValueKey('transfers-filter-opt-${f.name}'),
            value: f,
            icon: _filterIcon(f),
            label: _filterLabel(f, s),
            subtitle:
                '${allKindTasks.where((t) => _matchesFilter(t, f)).length}',
            selected: _filter == f,
          ),
      ],
    );
    if (picked != null && mounted) {
      setState(() => _filter = picked);
    }
  }

  Widget _buildStandaloneModePill(
    BuildContext context,
    TransferSectionMode mode,
    int uploadCount,
    int downloadCount,
    AppSettingsProvider settings,
  ) {
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isUpload = mode == TransferSectionMode.upload;
    final uploadLabel = '${s['upload_tab_upload']!} ($uploadCount)';
    final downloadLabel = '${s['upload_tab_download']!} ($downloadCount)';

    return Material(
      color: AppUiTokens.softPrimaryFill(cs, theme.brightness),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: AppUiTokens.softPrimaryBorder(cs, theme.brightness),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('transfers-section-dropdown'),
        onTap: () => showAppOptionsSheet<TransferSectionMode>(
          context,
          sheetKey: const ValueKey('transfers-section-sheet'),
          title: settings.t('transfers_title'),
          options: [
            AppSheetOption<TransferSectionMode>(
              optionKey: const ValueKey('transfers-section-opt-upload'),
              value: TransferSectionMode.upload,
              icon: Icons.upload_rounded,
              label: uploadLabel,
              selected: isUpload,
            ),
            AppSheetOption<TransferSectionMode>(
              optionKey: const ValueKey('transfers-section-opt-download'),
              value: TransferSectionMode.download,
              icon: Icons.download_rounded,
              label: downloadLabel,
              selected: !isUpload,
            ),
          ],
          onSelected: _setMode,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isUpload ? Icons.upload_rounded : Icons.download_rounded,
                size: 16,
                color: cs.primary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  isUpload ? uploadLabel : downloadLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: cs.primary,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: cs.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final queue = context.read<SessionProvider>().queue;
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final ui = _maybeDriveUi(context, listen: true);

    return StreamBuilder<void>(
      stream: queue.changes.stream,
      builder: (context, _) {
        final uploads =
            queue.tasks.where((t) => t.kind == TransferKind.upload).toList();
        final downloads =
            queue.tasks.where((t) => t.kind == TransferKind.download).toList();
        final floodRem = queue.floodWaitRemaining;
        _syncFloodTicker(floodRem);

        if (!_didAutoSelectInitialMode) {
          _didAutoSelectInitialMode = true;
          final preferDownload = downloads.any((t) => t.canCancel) &&
              !uploads.any((t) => t.canCancel);
          if (preferDownload) {
            if (ui == null) {
              _localMode = TransferSectionMode.download;
            } else {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  ui.setTransferSectionMode(TransferSectionMode.download);
                }
              });
            }
          }
        }

        final activeMode = ui?.transferSectionMode ?? _localMode;
        final activeKind = activeMode == TransferSectionMode.upload
            ? TransferKind.upload
            : TransferKind.download;
        final allKindTasks =
            activeKind == TransferKind.upload ? uploads : downloads;
        final filteredTasks = _applyFilter(allKindTasks);

        final body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (floodRem != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
                    border: Border.all(
                      color: cs.error.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: cs.error,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            settings.t('transfers_flood_wait', {
                              'seconds': '${floodRem.inSeconds}',
                            }),
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Expanded(
              child: _TaskList(
                kind: activeKind,
                allKindTasks: allKindTasks,
                tasks: filteredTasks,
                filter: _filter,
                filterLabel: _filterLabel(_filter, s),
                onOpenFilter: () =>
                    unawaited(_openFilterSheet(allKindTasks, settings)),
                queue: queue,
                settings: settings,
              ),
            ),
          ],
        );

        if (widget.showAppBar) {
          return Scaffold(
            appBar: AppBar(
              title: _buildStandaloneModePill(
                context,
                activeMode,
                uploads.length,
                downloads.length,
                settings,
              ),
              actions: [
                IconButton(
                  key: const ValueKey<String>('transfers_clear_finished_btn'),
                  tooltip: s['upload_clear_finished'],
                  icon: const Icon(Icons.cleaning_services_outlined),
                  onPressed: () => _clearFinished(queue, settings),
                ),
              ],
            ),
            body: body,
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.showHeader) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _buildStandaloneModePill(
                          context,
                          activeMode,
                          uploads.length,
                          downloads.length,
                          settings,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      key: const ValueKey<String>(
                        'transfers_clear_finished_btn',
                      ),
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                      padding: EdgeInsets.zero,
                      iconSize: 20,
                      tooltip: s['upload_clear_finished'],
                      icon: const Icon(Icons.cleaning_services_outlined),
                      onPressed: () => _clearFinished(queue, settings),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
            ],
            Expanded(child: body),
          ],
        );
      },
    );
  }
}

class _TaskList extends StatelessWidget {
  final TransferKind kind;
  final List<TransferTask> allKindTasks;
  final List<TransferTask> tasks;
  final TransferStatusFilter filter;
  final String filterLabel;
  final VoidCallback onOpenFilter;
  final TransferQueue queue;
  final AppSettingsProvider settings;

  const _TaskList({
    required this.kind,
    required this.allKindTasks,
    required this.tasks,
    required this.filter,
    required this.filterLabel,
    required this.onOpenFilter,
    required this.queue,
    required this.settings,
  });

  @override
  Widget build(BuildContext context) {
    final s = settings.labels;
    final hasActive = allKindTasks.any((t) => t.canCancel);
    final hasFailed = allKindTasks.any((t) => t.canRetry);
    final paused = queue.isKindPaused(kind);
    final activeBotCounts = <String, int>{};
    if (kind == TransferKind.upload) {
      for (final t in allKindTasks) {
        if (t.status == TransferStatus.running &&
            t.uploaderType == 'bot' &&
            t.uploaderLabel != null &&
            t.uploaderLabel!.isNotEmpty) {
          activeBotCounts[t.uploaderLabel!] =
              (activeBotCounts[t.uploaderLabel!] ?? 0) + 1;
        }
      }
    }
    final cs = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final filterActive = filter != TransferStatusFilter.all;

    final listContent = tasks.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Material(
                color: cs.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
                  side: BorderSide(
                    color: cs.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 24,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Icon(
                            kind == TransferKind.upload
                                ? Icons.upload_rounded
                                : Icons.download_rounded,
                            size: 24,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        settings.t('transfers_empty'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          )
        : ListView.separated(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
            itemCount: tasks.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, i) {
              final t = tasks[tasks.length - 1 - i];
              final isRunning = t.status == TransferStatus.running;
              return Material(
                color: cs.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
                  side: BorderSide(
                    color: isRunning
                        ? AppUiTokens.softPrimaryBorder(cs, theme.brightness)
                        : cs.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: TransferTaskTile(
                  task: t,
                  queue: queue,
                  settings: settings,
                ),
              );
            },
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Material(
                color: filterActive
                    ? AppUiTokens.softPrimaryFill(cs, theme.brightness)
                    : cs.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: filterActive
                        ? AppUiTokens.softPrimaryBorder(cs, theme.brightness)
                        : cs.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('transfers-filter-btn'),
                  onTap: onOpenFilter,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.filter_list_rounded,
                          size: 16,
                          color:
                              filterActive ? cs.primary : cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            filterLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: filterActive ? cs.primary : cs.onSurface,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color:
                              filterActive ? cs.primary : cs.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (hasActive)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    size: 16,
                  ),
                  label: Text(
                    paused
                        ? (s['transfers_resume_all'] ?? 'Resume')
                        : (s['transfers_pause_all'] ?? 'Pause'),
                  ),
                  onPressed: () =>
                      paused ? queue.resumeKind(kind) : queue.pauseKind(kind),
                ),
              if (hasActive)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.close_rounded, size: 16),
                  label: Text(settings.t('transfers_cancel_all')),
                  onPressed: () => queue.cancelKind(kind),
                ),
              if (hasFailed)
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(s['transfers_retry_failed'] ?? 'Retry failed'),
                  onPressed: () => queue.retryFailedKind(kind),
                ),
            ],
          ),
        ),
        if (activeBotCounts.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  settings.t('upload_active_bots_label'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                for (final entry in activeBotCounts.entries)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.smart_toy_outlined,
                          size: 12,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            entry.value > 1
                                ? '${entry.key} ×${entry.value}'
                                : entry.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        Expanded(child: listContent),
      ],
    );
  }
}
