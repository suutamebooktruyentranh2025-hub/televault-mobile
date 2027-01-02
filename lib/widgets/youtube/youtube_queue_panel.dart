import 'package:flutter/material.dart';

import '../../providers/app_settings_provider.dart';
import '../../services/youtube/youtube_sync_service.dart';
import '../app_ui_components.dart';
import 'youtube_thumbnail.dart';

/// Displays queued YouTube sync jobs, bounded prefetch status, and recent job
/// outcomes with per-item cancel, resume, retry, and open-folder actions.
class YoutubeQueuePanel extends StatelessWidget {
  final YoutubeSyncService syncService;
  final AppSettingsProvider settings;
  final String Function(int chatId) vaultTitleFor;
  final void Function(int targetChatId, String folderPath) onOpenFolder;
  final void Function(YoutubeSyncJobSnapshot job) onRetryJob;

  const YoutubeQueuePanel({
    super.key,
    required this.syncService,
    required this.settings,
    required this.vaultTitleFor,
    required this.onOpenFolder,
    required this.onRetryJob,
  });

  String? _resolveJobThumbUrl(YoutubeSyncJobSnapshot job) {
    final fallbackVideoId = job.request.sourceKind == YoutubeSyncSourceKind.video
        ? job.request.canonicalId
        : null;
    final explicit = job.request.preFetchedInfo?.thumbnailUrl;
    final resolvedExplicit = resolveYoutubeThumbnailUrl(explicit, null);
    if (resolvedExplicit != null) return resolvedExplicit;
    if (job.request.sourceKind == YoutubeSyncSourceKind.playlist) {
      final match = syncService.playlists
          .where((p) => p.playlist.playlistId == job.request.canonicalId)
          .firstOrNull;
      return resolveYoutubeThumbnailUrl(match?.playlist.thumbnailUrl, null);
    }
    return resolveYoutubeThumbnailUrl(null, fallbackVideoId);
  }

  @override
  Widget build(BuildContext context) {
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final activeJob = syncService.activeJob;
    final prefetching = syncService.prefetchingItem;
    final queued = syncService.queuedJobs;
    final isPaused = syncService.isPaused;
    final activeRun = syncService.activeRun;
    final activeRunVisible =
        activeRun != null && (activeRun.running || activeRun.items.isNotEmpty);
    final recent = syncService.recentJobs
        .where((j) => !(activeRunVisible &&
            !activeRun.running &&
            j.title == activeRun.playlistTitle &&
            j.destFolder == activeRun.destFolder))
        .toList(growable: false);

    final showInspecting =
        activeJob != null && activeJob.status == YoutubeSyncJobStatus.inspecting;

    if (!showInspecting &&
        prefetching == null &&
        queued.isEmpty &&
        !isPaused &&
        recent.isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showInspecting)
            _PanelCard(
              key: const ValueKey('youtube-inspecting-job-card'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${s['youtube_queue_inspecting']!} · ${activeJob.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('youtube-inspecting-cancel-btn'),
                        onPressed: () => syncService.cancelJob(activeJob.jobId),
                        child: Text(s['youtube_cancel_btn']!),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const LinearProgressIndicator(),
                ],
              ),
            ),
          if (prefetching != null) ...[
            if (showInspecting) const SizedBox(height: 6),
            _PanelCard(
              key: const ValueKey('youtube-prefetch-card'),
              child: Row(
                children: [
                  YoutubeThumbnail(
                    key: const ValueKey('youtube-prefetch-thumb'),
                    url: resolveYoutubeThumbnailUrl(
                      prefetching.thumbnailUrl,
                      prefetching.videoId,
                    ),
                    width: 52,
                    height: 30,
                    radius: 6,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      settings.t('youtube_queue_prefetching', {
                        'title': prefetching.title,
                      }),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${prefetching.stagePercent}%',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (isPaused && queued.isNotEmpty) ...[
            if (showInspecting || prefetching != null)
              const SizedBox(height: 6),
            DecoratedBox(
              key: const ValueKey('youtube-paused-banner'),
              decoration: BoxDecoration(
                color: AppUiTokens.softPrimaryFill(cs, theme.brightness),
                borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
                border: Border.all(
                  color: AppUiTokens.softPrimaryBorder(cs, theme.brightness),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: cs.surface,
                        shape: BoxShape.circle,
                      ),
                      child: SizedBox(
                        width: 34,
                        height: 34,
                        child: Icon(
                          Icons.pause_rounded,
                          size: 18,
                          color: cs.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            s['youtube_queue_paused_status']!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            settings.t('youtube_queue_pending_header', {
                              'count': '${queued.length}',
                            }),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('youtube-resume-btn'),
                      onPressed: syncService.resumeSync,
                      child: Text(s['youtube_queue_resume_btn']!),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (queued.isNotEmpty) ...[
            const SizedBox(height: 6),
            _PanelCard(
              key: const ValueKey('youtube-queued-list-card'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    settings.t('youtube_queue_pending_header', {
                      'count': '${queued.length}',
                    }),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final job in queued)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        key: ValueKey('youtube-queued-item-${job.jobId}'),
                        children: [
                          YoutubeThumbnail(
                            key: ValueKey('youtube-queued-thumb-${job.jobId}'),
                            url: _resolveJobThumbUrl(job),
                            width: 52,
                            height: 30,
                            radius: 6,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${job.title} · ${vaultTitleFor(job.request.targetChatId)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          IconButton(
                            key: ValueKey('youtube-queued-remove-${job.jobId}'),
                            icon: const Icon(Icons.close_rounded, size: 16),
                            visualDensity: VisualDensity.compact,
                            tooltip: s['youtube_cancel_btn']!,
                            onPressed: () => syncService.cancelJob(job.jobId),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (recent.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 10, 2, 2),
              child: Text(
                s['youtube_recent_header']!,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
          for (final job in recent) ...[
            const SizedBox(height: 6),
            _PanelCard(
              key: ValueKey('youtube-recent-job-${job.jobId}'),
              child: Row(
                children: [
                  YoutubeThumbnail(
                    key: ValueKey('youtube-recent-thumb-${job.jobId}'),
                    url: _resolveJobThumbUrl(job),
                    width: 52,
                    height: 30,
                    radius: 6,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          job.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          switch (job.status) {
                            YoutubeSyncJobStatus.failed =>
                              job.error ?? s['youtube_stage_failed']!,
                            YoutubeSyncJobStatus.cancelled =>
                              s['youtube_queue_cancelled_status']!,
                            YoutubeSyncJobStatus.completed
                                when job.failed > 0 =>
                              settings.t('youtube_sync_done_snack', {
                                'done': '${job.completed}',
                                'failed': '${job.failed}',
                              }),
                            YoutubeSyncJobStatus.completed
                                when job.completed == 0 && job.skipped > 0 =>
                              s['youtube_queue_all_synced']!,
                            _ => settings.t('youtube_sync_running_progress', {
                                'done': '${job.completed}',
                                'total': '${job.total}',
                              }),
                          },
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: (job.status == YoutubeSyncJobStatus.failed ||
                                    job.failed > 0)
                                ? cs.error
                                : cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (job.status == YoutubeSyncJobStatus.failed ||
                      job.status == YoutubeSyncJobStatus.cancelled ||
                      job.failed > 0)
                    IconButton(
                      key: ValueKey('youtube-retry-job-${job.jobId}'),
                      icon: const Icon(Icons.refresh_rounded, size: 19),
                      visualDensity: VisualDensity.compact,
                      tooltip: s['transfer_retry'] ?? s['youtube_sync_btn']!,
                      onPressed: () => onRetryJob(job),
                    ),
                  if (job.completed > 0 ||
                      (job.status == YoutubeSyncJobStatus.completed &&
                          job.skipped > 0))
                    IconButton(
                      key: ValueKey('youtube-open-job-${job.jobId}'),
                      icon: const Icon(Icons.folder_open_outlined, size: 19),
                      visualDensity: VisualDensity.compact,
                      tooltip: s['youtube_open_folder']!,
                      onPressed: () =>
                          onOpenFolder(job.request.targetChatId, job.destFolder),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PanelCard extends StatelessWidget {
  final Widget child;

  const _PanelCard({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: child,
      ),
    );
  }
}
