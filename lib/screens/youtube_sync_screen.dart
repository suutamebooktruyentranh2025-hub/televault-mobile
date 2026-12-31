import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/youtube_sync_models.dart';
import '../providers/app_settings_provider.dart';
import '../services/youtube/native_yt_dlp_engine.dart';
import '../services/youtube/youtube_engine.dart';
import '../services/youtube/youtube_sync_service.dart';
import '../utils/transfer_format.dart';
import '../widgets/app_ui_components.dart';

const List<int> _kQualityOptions = [1080, 720, 480, 360];

String? _resolveYoutubeThumbnailUrl(String? explicitUrl, String? videoId) {
  final trimmed = explicitUrl?.trim() ?? '';
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  final id = videoId?.trim() ?? '';
  if (id.isNotEmpty) {
    return 'https://i.ytimg.com/vi/$id/hqdefault.jpg';
  }
  return null;
}

String? _formatDuration(Duration? d) {
  if (d == null || d.inSeconds <= 0) return null;
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

BoxConstraints _sheetConstraints(BuildContext context) {
  final h = MediaQuery.sizeOf(context).height;
  return BoxConstraints(
    maxWidth: 640,
    maxHeight: math.max(240.0, h * 2 / 3),
  );
}

class _YoutubeThumbnail extends StatelessWidget {
  final String? url;
  final double width;
  final double height;
  final double radius;

  const _YoutubeThumbnail({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    this.radius = 10,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: SizedBox(
        width: width,
        height: height,
        child: Center(
          child: Icon(
            Icons.ondemand_video_rounded,
            size: math.min(width, height) * 0.42,
            color: cs.onSurfaceVariant,
          ),
        ),
      ),
    );

    final resolved = url;
    if (resolved == null || resolved.isEmpty) return placeholder;

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.network(
        resolved,
        width: width,
        height: height,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => placeholder,
        loadingBuilder: (_, child, progress) =>
            progress == null ? child : placeholder,
      ),
    );
  }
}

Future<int?> _showVaultPickerSheet(
  BuildContext context, {
  required AppSettingsProvider settings,
  required List<YoutubeVaultOption> options,
  required int selectedChatId,
}) {
  return showAppOptionsSheet<int>(
    context,
    sheetKey: const ValueKey('youtube-vault-picker-sheet'),
    title: settings.t('youtube_vault_label'),
    options: [
      for (final opt in options)
        AppSheetOption<int>(
          value: opt.chatId,
          label: opt.title,
          icon: opt.isShared
              ? Icons.folder_shared_outlined
              : Icons.cloud_outlined,
          selected: opt.chatId == selectedChatId,
        ),
    ],
  );
}

class _VaultPickerField extends StatelessWidget {
  final Key? fieldKey;
  final String label;
  final String valueLabel;
  final bool isShared;
  final VoidCallback? onTap;

  const _VaultPickerField({
    this.fieldKey,
    required this.label,
    required this.valueLabel,
    this.isShared = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final radius = BorderRadius.circular(AppUiTokens.controlRadius);

    return Material(
      color: cs.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(
          color: cs.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: fieldKey,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Icon(
                isShared
                    ? Icons.folder_shared_outlined
                    : Icons.folder_special_outlined,
                size: 19,
                color: cs.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      valueLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.expand_more_rounded,
                size: 20,
                color: cs.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class YoutubeVaultOption {
  final int chatId;
  final String title;
  final bool isShared;

  const YoutubeVaultOption({
    required this.chatId,
    required this.title,
    this.isShared = false,
  });
}

class YoutubeSyncScreen extends StatefulWidget {
  final YoutubeSyncService syncService;
  final List<YoutubeVaultOption> vaultOptions;
  final int defaultChatId;
  final void Function(int targetChatId, String folderPath) onOpenFolder;
  final bool showHeader;

  const YoutubeSyncScreen({
    super.key,
    required this.syncService,
    required this.vaultOptions,
    required this.defaultChatId,
    required this.onOpenFolder,
    this.showHeader = true,
  });

  @override
  State<YoutubeSyncScreen> createState() => _YoutubeSyncScreenState();
}

class _YoutubeSyncScreenState extends State<YoutubeSyncScreen> {
  static const Duration _inspectCacheTtl = Duration(minutes: 10);
  static const int _inspectCacheMaxEntries = 10;

  final _urlCtrl = TextEditingController();
  final Map<String, ({YoutubeSourceInfo info, DateTime cachedAt})>
      _inspectCache = {};
  late int _selectedChatId;
  bool _inspecting = false;
  bool _updatingYtDlp = false;

  @override
  void initState() {
    super.initState();
    _selectedChatId = _resolveValidChatId(widget.defaultChatId);
  }

  @override
  void didUpdateWidget(covariant YoutubeSyncScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final valid = _resolveValidChatId(_selectedChatId);
    if (valid != _selectedChatId) {
      _selectedChatId = valid;
    }
  }

  int _resolveValidChatId(int preferred) {
    if (widget.vaultOptions.isEmpty) return preferred;
    if (widget.vaultOptions.any((v) => v.chatId == preferred)) return preferred;
    if (widget.vaultOptions.any((v) => v.chatId == widget.defaultChatId)) {
      return widget.defaultChatId;
    }
    return widget.vaultOptions.first.chatId;
  }

  String _vaultTitle(int chatId, AppSettingsProvider settings) {
    final match = widget.vaultOptions
        .where((v) => v.chatId == chatId)
        .firstOrNull;
    return match?.title ?? settings.t('youtube_vault_unknown', {'id': '$chatId'});
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _onAddPressed() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final settings = context.read<AppSettingsProvider>();
    final raw = _urlCtrl.text.trim();
    if (raw.isEmpty || _inspecting) return;

    final ParsedYoutubeUrl parsed;
    try {
      parsed = widget.syncService.engine.parseUrl(raw);
    } on FormatException {
      _showSnack(settings.t('youtube_invalid_url'));
      return;
    }

    final cacheKey =
        '${parsed.kind.name}:${parsed.playlistId ?? ''}:${parsed.videoId ?? ''}';
    final cached = _inspectCache[cacheKey];
    final YoutubeSourceInfo info;
    if (cached != null &&
        DateTime.now().difference(cached.cachedAt) < _inspectCacheTtl) {
      info = cached.info;
    } else {
      setState(() => _inspecting = true);
      try {
        info = await widget.syncService.engine.inspectUrl(raw);
        if (_inspectCache.length >= _inspectCacheMaxEntries) {
          _inspectCache.remove(_inspectCache.keys.first);
        }
        _inspectCache[cacheKey] = (info: info, cachedAt: DateTime.now());
      } catch (e) {
        if (mounted) {
          _showSnack(settings.t('youtube_inspect_failed', {'error': '$e'}));
        }
        return;
      } finally {
        if (mounted) setState(() => _inspecting = false);
      }
    }
    if (!mounted) return;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: _sheetConstraints(context),
      builder: (_) => _ConfigureYoutubeSheet(
        source: info,
        rawUrl: raw,
        syncService: widget.syncService,
        vaultOptions: widget.vaultOptions,
        initialChatId: _selectedChatId,
        settings: settings,
      ),
    );
    if (saved == true && mounted) {
      _urlCtrl.clear();
    }
  }

  Future<void> _onEditPlaylist(YoutubePlaylistRecord playlist) async {
    final settings = context.read<AppSettingsProvider>();
    await showModalBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: _sheetConstraints(context),
      builder: (_) => _EditPlaylistSheet(
        playlist: playlist,
        syncService: widget.syncService,
        vaultOptions: widget.vaultOptions,
        settings: settings,
      ),
    );
  }

  Future<void> _onSyncPlaylist(
    YoutubePlaylistRecord playlist, {
    bool retryFailedOnly = false,
  }) async {
    final settings = context.read<AppSettingsProvider>();
    if (widget.syncService.isRunning) {
      _showSnack(settings.t('youtube_already_running'));
      return;
    }
    try {
      await widget.syncService.syncPlaylist(
        playlist.playlistId,
        retryFailedOnly: retryFailedOnly,
      );
      final run = widget.syncService.activeRun;
      if (mounted && run != null && !run.cancelled) {
        final firstErr =
            run.items.where((i) => i.error != null).firstOrNull?.error;
        final msg = (run.completed == 0 && run.failed > 0)
            ? settings.t(
                'youtube_sync_failed_snack',
                {'error': firstErr ?? settings.t('youtube_stage_failed')},
              )
            : settings.t('youtube_sync_done_snack', {
                'done': '${run.completed}',
                'failed': '${run.failed}',
              });
        _showSnack(msg);
      }
    } catch (e) {
      if (mounted) {
        _showSnack(settings.t('action_failed', {'error': '$e'}));
      }
    }
  }

  Future<void> _onUpdateYtDlp() async {
    if (_updatingYtDlp) return;
    final settings = context.read<AppSettingsProvider>();
    setState(() => _updatingYtDlp = true);
    try {
      final res = await NativeYtDlpEngine.updateAndroidYtDlp();
      if (!mounted) return;
      _showSnack(res.status == 'done'
          ? settings.t('youtube_ytdlp_updated', {'version': res.version})
          : settings.t('youtube_ytdlp_up_to_date', {'version': res.version}));
    } catch (e) {
      if (mounted) {
        _showSnack(settings.t('action_failed', {'error': '$e'}));
      }
    } finally {
      if (mounted) setState(() => _updatingYtDlp = false);
    }
  }

  Future<void> _onOpenMoreOptions(AppSettingsProvider settings) async {
    final s = settings.labels;
    final options = <AppSheetOption<String>>[
      if (widget.vaultOptions.isNotEmpty)
        AppSheetOption<String>(
          value: 'vault',
          label: s['youtube_vault_label']!,
          subtitle: _vaultTitle(_selectedChatId, settings),
          icon: Icons.folder_special_outlined,
          optionKey: const ValueKey('youtube-more-vault-option'),
        ),
      if (Platform.isAndroid)
        AppSheetOption<String>(
          value: 'update_ytdlp',
          label: s['youtube_ytdlp_update_btn']!,
          icon: Icons.system_update_alt_rounded,
          enabled: !_updatingYtDlp,
          optionKey: const ValueKey('youtube-more-update-ytdlp-option'),
        ),
    ];
    if (options.isEmpty) return;
    final action = await showAppOptionsSheet<String>(
      context,
      sheetKey: const ValueKey('youtube-more-options-sheet'),
      title: s['youtube_more_options']!,
      options: options,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'vault':
        final picked = await _showVaultPickerSheet(
          context,
          settings: settings,
          options: widget.vaultOptions,
          selectedChatId: _selectedChatId,
        );
        if (picked != null && mounted) {
          setState(() => _selectedChatId = picked);
        }
      case 'update_ytdlp':
        unawaited(_onUpdateYtDlp());
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return ListenableBuilder(
      listenable: widget.syncService,
      builder: (context, _) {
        final playlists = widget.syncService.playlists;
        final activeRun = widget.syncService.activeRun;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.showHeader)
              AppSectionHeader(
                icon: Icons.ondemand_video_rounded,
                title: s['youtube_title']!,
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('youtube-url-field'),
                      controller: _urlCtrl,
                      decoration: InputDecoration(
                        labelText: s['youtube_url_label']!,
                        hintText: s['youtube_url_hint']!,
                        isDense: true,
                        prefixIcon: const Icon(Icons.link_rounded, size: 19),
                      ),
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => unawaited(_onAddPressed()),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('youtube-add-btn'),
                    onPressed: _inspecting ? null : () => unawaited(_onAddPressed()),
                    child: _inspecting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(s['youtube_add_btn']!),
                  ),
                  IconButton(
                    key: const ValueKey('youtube-more-btn'),
                    tooltip: s['youtube_more_options']!,
                    icon: const Icon(Icons.more_vert_rounded),
                    onPressed: () => unawaited(_onOpenMoreOptions(settings)),
                  ),
                ],
              ),
            ),
            if (activeRun != null && (activeRun.running || activeRun.items.isNotEmpty))
              _ActiveSyncCard(
                run: activeRun,
                vaultName: _vaultTitle(activeRun.targetChatId, settings),
                settings: settings,
                onOpenFolder: () =>
                    widget.onOpenFolder(activeRun.targetChatId, activeRun.destFolder),
                onPause: widget.syncService.pauseSync,
                onCancel: widget.syncService.cancelSync,
              ),
            const Divider(height: 1),
            Expanded(
              child: playlists.isEmpty
                  ? LayoutBuilder(
                      builder: (context, constraints) => SingleChildScrollView(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: constraints.maxHeight,
                          ),
                          child: Center(
                            child: AppEmptyState(
                              icon: Icons.ondemand_video_rounded,
                              title: s['youtube_empty']!,
                            ),
                          ),
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                      itemCount: playlists.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final item = playlists[index];
                        final pl = item.playlist;
                        final isThisRunning = activeRun?.running == true &&
                            activeRun?.playlistId == pl.playlistId;
                        final destLabel =
                            '${_vaultTitle(pl.targetChatId, settings)} · ${pl.destFolder}';
                        return AppSurfaceCard(
                          icon: Icons.playlist_play_rounded,
                          title: pl.title,
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => widget.onOpenFolder(
                                  pl.targetChatId,
                                  pl.destFolder,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 4),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      if (pl.thumbnailUrl != null &&
                                          pl.thumbnailUrl!.isNotEmpty) ...[
                                        _YoutubeThumbnail(
                                          url: pl.thumbnailUrl,
                                          width: 76,
                                          height: 44,
                                          radius: 8,
                                        ),
                                        const SizedBox(width: 10),
                                      ],
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              destLabel,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                color: cs.onSurfaceVariant,
                                              ),
                                            ),
                                            const SizedBox(height: 8),
                                            Wrap(
                                              spacing: 6,
                                              runSpacing: 6,
                                              children: [
                                                if (isThisRunning)
                                                  AppStatusBadge(
                                                    label:
                                                        '${activeRun!.overallPercent}%',
                                                    backgroundColor: cs.primary
                                                        .withValues(alpha: 0.14),
                                                    foregroundColor: cs.primary,
                                                  ),
                                                AppStatusBadge(
                                                  label:
                                                      '${pl.preferredQuality}p',
                                                  backgroundColor: cs
                                                      .surfaceContainerHighest,
                                                  foregroundColor:
                                                      cs.onSurfaceVariant,
                                                ),
                                                AppStatusBadge(
                                                  label: settings.t(
                                                      'youtube_synced_badge', {
                                                    'synced':
                                                        '${item.syncedCount}',
                                                  }),
                                                  backgroundColor: cs.tertiary
                                                      .withValues(alpha: 0.14),
                                                  foregroundColor: cs.tertiary,
                                                ),
                                                if (item.failedCount > 0)
                                                  AppStatusBadge(
                                                    label: settings.t(
                                                        'youtube_failed_badge', {
                                                      'failed':
                                                          '${item.failedCount}',
                                                    }),
                                                    backgroundColor: cs.error
                                                        .withValues(alpha: 0.14),
                                                    foregroundColor: cs.error,
                                                  ),
                                                if (pl.encryptEnabled)
                                                  AppStatusBadge(
                                                    label: s[
                                                        'youtube_encrypted_badge']!,
                                                    backgroundColor: cs.primary
                                                        .withValues(alpha: 0.14),
                                                    foregroundColor: cs.primary,
                                                  ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  FilledButton.tonalIcon(
                                    onPressed: isThisRunning
                                        ? null
                                        : () => unawaited(_onSyncPlaylist(pl)),
                                    icon: const Icon(Icons.sync_rounded, size: 17),
                                    label: Text(s['youtube_sync_btn']!),
                                  ),
                                  const Spacer(),
                                  IconButton(
                                    tooltip: s['youtube_open_folder']!,
                                    icon: const Icon(
                                      Icons.folder_open_outlined,
                                      size: 20,
                                    ),
                                    onPressed: () => widget.onOpenFolder(
                                      pl.targetChatId,
                                      pl.destFolder,
                                    ),
                                  ),
                                  PopupMenuButton<String>(
                                    onSelected: (action) {
                                      switch (action) {
                                        case 'edit':
                                          unawaited(_onEditPlaylist(pl));
                                        case 'retry':
                                          unawaited(_onSyncPlaylist(
                                            pl,
                                            retryFailedOnly: true,
                                          ));
                                        case 'remove':
                                          unawaited(widget.syncService
                                              .removePlaylist(pl.playlistId));
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      PopupMenuItem(
                                        value: 'edit',
                                        child: Text(s['youtube_edit_title']!),
                                      ),
                                      if (item.failedCount > 0)
                                        PopupMenuItem(
                                          value: 'retry',
                                          child: Text(s['youtube_retry_failed']!),
                                        ),
                                      PopupMenuItem(
                                        value: 'remove',
                                        child: Text(s['youtube_remove']!),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _ActiveSyncCard extends StatelessWidget {
  final YoutubeSyncRunState run;
  final String vaultName;
  final AppSettingsProvider settings;
  final VoidCallback onOpenFolder;
  final VoidCallback onPause;
  final VoidCallback onCancel;

  const _ActiveSyncCard({
    required this.run,
    required this.vaultName,
    required this.settings,
    required this.onOpenFolder,
    required this.onPause,
    required this.onCancel,
  });

  String _stageLabel(YoutubeVideoStage stage) => switch (stage) {
        YoutubeVideoStage.queued => settings.t('youtube_stage_queued'),
        YoutubeVideoStage.downloading =>
          settings.t('youtube_stage_downloading'),
        YoutubeVideoStage.muxing => settings.t('youtube_stage_muxing'),
        YoutubeVideoStage.uploading => settings.t('youtube_stage_uploading'),
        YoutubeVideoStage.synced => settings.t('youtube_stage_synced'),
        YoutubeVideoStage.failed => settings.t('youtube_stage_failed'),
        YoutubeVideoStage.skipped => settings.t('youtube_stage_skipped'),
      };

  @override
  Widget build(BuildContext context) {
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final activeItem = run.items
        .where((i) =>
            i.stage == YoutubeVideoStage.downloading ||
            i.stage == YoutubeVideoStage.muxing ||
            i.stage == YoutubeVideoStage.uploading)
        .firstOrNull;
    final failedItem = run.items
        .where((i) => i.stage == YoutubeVideoStage.failed)
        .firstOrNull;
    final doneCount = run.completed + run.failed + run.skipped;

    final canOpen = run.completed > 0;
    final showOpenButton = !run.running && run.completed > 0;
    final radius = BorderRadius.circular(AppUiTokens.controlRadius);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
      child: Material(
        color: cs.surfaceContainerHigh,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: canOpen ? onOpenFolder : null,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        run.playlistTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '${run.overallPercent}% · ${settings.t('youtube_sync_running_progress', {
                        'done': '$doneCount',
                        'total': '${run.total}',
                      })}',
                      key: const ValueKey('youtube-active-percent'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '$vaultName · ${run.destFolder}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                if (run.total > 1) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      minHeight: 5,
                      value: run.overallFraction,
                    ),
                  ),
                ],
                if (activeItem != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    activeItem.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      _stageLabel(activeItem.stage),
                      if (activeItem.stage != YoutubeVideoStage.muxing)
                        '${activeItem.stagePercent}%',
                      if (activeItem.bytesDone != null &&
                          activeItem.bytesTotal != null &&
                          activeItem.bytesTotal! > 0)
                        '${formatTransferBytes(activeItem.bytesDone!)} / ${formatTransferBytes(activeItem.bytesTotal!)}',
                      if (activeItem.uploaderType == 'bot' &&
                          activeItem.uploaderLabel != null)
                        activeItem.uploaderLabel!,
                    ].join(' · '),
                    key: const ValueKey('youtube-active-stage-detail'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      minHeight: 5,
                      value: activeItem.stage == YoutubeVideoStage.muxing
                          ? null
                          : activeItem.stageFraction,
                    ),
                  ),
                  const SizedBox(height: 6),
                  _StageStepsRow(
                    stage: activeItem.stage,
                    settings: settings,
                  ),
                ],
                if (run.running) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: run.paused ? null : onPause,
                        child: Text(s['youtube_pause_btn']!),
                      ),
                      TextButton(
                        onPressed: onCancel,
                        child: Text(s['youtube_cancel_btn']!),
                      ),
                    ],
                  ),
                ] else if (!run.running && failedItem != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    failedItem.error ?? settings.t('youtube_stage_failed'),
                    key: const ValueKey('youtube-active-error'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.error,
                    ),
                  ),
                ],
                if (!run.running && showOpenButton) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                      key: const ValueKey('youtube-active-open-folder-btn'),
                      onPressed: onOpenFolder,
                      icon: const Icon(Icons.folder_open_outlined, size: 17),
                      label: Text(s['youtube_open_folder']!),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StageStepsRow extends StatelessWidget {
  final YoutubeVideoStage stage;
  final AppSettingsProvider settings;

  const _StageStepsRow({
    required this.stage,
    required this.settings,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final labelStyle = Theme.of(context).textTheme.labelSmall;

    final stepIndex = switch (stage) {
      YoutubeVideoStage.queued => -1,
      YoutubeVideoStage.downloading => 0,
      YoutubeVideoStage.muxing => 1,
      YoutubeVideoStage.uploading => 2,
      YoutubeVideoStage.synced ||
      YoutubeVideoStage.failed ||
      YoutubeVideoStage.skipped =>
        3,
    };

    Widget buildStep(int index, String label) {
      final isDone = stepIndex > index;
      final isActive = stepIndex == index;
      final color = isDone
          ? cs.tertiary
          : (isActive ? cs.primary : cs.onSurfaceVariant);
      final icon = isDone
          ? Icons.check_circle_rounded
          : (isActive
              ? Icons.radio_button_checked_rounded
              : Icons.radio_button_unchecked_rounded);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: labelStyle?.copyWith(
              color: color,
              fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      );
    }

    return Wrap(
      spacing: 10,
      runSpacing: 4,
      children: [
        buildStep(0, settings.t('youtube_step_download')),
        buildStep(1, settings.t('youtube_step_mux')),
        buildStep(2, settings.t('youtube_step_upload')),
      ],
    );
  }
}

class _ConfigureYoutubeSheet extends StatefulWidget {
  final YoutubeSourceInfo source;
  final String rawUrl;
  final YoutubeSyncService syncService;
  final List<YoutubeVaultOption> vaultOptions;
  final int initialChatId;
  final AppSettingsProvider settings;

  const _ConfigureYoutubeSheet({
    required this.source,
    required this.rawUrl,
    required this.syncService,
    required this.vaultOptions,
    required this.initialChatId,
    required this.settings,
  });

  @override
  State<_ConfigureYoutubeSheet> createState() => _ConfigureYoutubeSheetState();
}

class _ConfigureYoutubeSheetState extends State<_ConfigureYoutubeSheet> {
  late final TextEditingController _folderCtrl;
  late int _targetChatId;
  late bool _asPlaylist;
  int _quality = 1080;
  // Encryption is explicitly OFF by default for YouTube sync per spec.
  bool _encrypt = false;
  bool _busy = false;

  String _defaultFolder() => _asPlaylist
      ? defaultYoutubePlaylistFolder(widget.source.title)
      : kYoutubeSingleVideosFolder;

  @override
  void initState() {
    super.initState();
    _targetChatId = widget.initialChatId;
    _asPlaylist = widget.source.kind == YoutubeUrlKind.playlist ||
        widget.source.kind == YoutubeUrlKind.mixed;
    // Start blank so the placeholder example guides the user without extra deleting.
    _folderCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _folderCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit({required bool syncNow}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final rawFolder = _folderCtrl.text.trim();
      final destFolder = normalizeYoutubeDestFolder(
        rawFolder.isEmpty ? _defaultFolder() : rawFolder,
      );
      if (_asPlaylist && widget.source.playlistId != null) {
        final record = YoutubePlaylistRecord(
          playlistId: widget.source.playlistId!,
          url: widget.rawUrl,
          title: widget.source.title,
          author: widget.source.author,
          thumbnailUrl: widget.source.thumbnailUrl,
          destFolder: destFolder,
          targetChatId: _targetChatId,
          preferredQuality: _quality,
          encryptEnabled: _encrypt,
          createdAt: DateTime.now().toUtc(),
        );
        final messenger = ScaffoldMessenger.maybeOf(context);
        void safeSnack(String message) {
          if (messenger == null || !messenger.mounted) return;
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message)));
        }
        await widget.syncService.savePlaylist(record);
        if (mounted) Navigator.pop(context, true);
        if (syncNow) {
          unawaited(
            widget.syncService.syncPlaylist(record.playlistId).then((_) {
              final run = widget.syncService.activeRun;
              if (run == null || run.cancelled) return;
              final firstErr =
                  run.items.where((i) => i.error != null).firstOrNull?.error;
              final msg = (run.completed == 0 && run.failed > 0)
                  ? widget.settings.t(
                      'youtube_sync_failed_snack',
                      {'error': firstErr ?? widget.settings.t('youtube_stage_failed')},
                    )
                  : widget.settings.t('youtube_sync_done_snack', {
                      'done': '${run.completed}',
                      'failed': '${run.failed}',
                    });
              safeSnack(msg);
            }).catchError((e) {
              safeSnack(widget.settings.t('action_failed', {'error': '$e'}));
            }),
          );
        }
      } else {
        final video = widget.source.videos
                .where((v) => v.videoId == widget.source.videoId)
                .firstOrNull ??
            widget.source.videos.firstOrNull ??
            YoutubeVideoItem(
              videoId: widget.source.videoId ?? '',
              title: widget.source.title,
              author: widget.source.author,
              thumbnailUrl: widget.source.thumbnailUrl,
            );
        final messenger = ScaffoldMessenger.maybeOf(context);
        void safeSnack(String message) {
          if (messenger == null || !messenger.mounted) return;
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message)));
        }
        if (mounted) Navigator.pop(context, true);
        unawaited(
          widget.syncService
              .importSingleVideo(
                video: video,
                destFolder: destFolder,
                targetChatId: _targetChatId,
                preferredQuality: _quality,
                encryptEnabled: _encrypt,
              )
              .then((_) {
            final run = widget.syncService.activeRun;
            if (run == null || run.cancelled) return;
            final firstErr =
                run.items.where((i) => i.error != null).firstOrNull?.error;
            final msg = (run.failed > 0 && run.completed == 0)
                ? widget.settings.t(
                    'youtube_sync_failed_snack',
                    {'error': firstErr ?? widget.settings.t('youtube_stage_failed')},
                  )
                : widget.settings.t('youtube_single_imported_snack');
            safeSnack(msg);
          }).catchError((e) {
            safeSnack(widget.settings.t('action_failed', {'error': '$e'}));
          }),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final firstVideo = widget.source.videos.firstOrNull;
    final previewThumbUrl = _resolveYoutubeThumbnailUrl(
      widget.source.thumbnailUrl,
      widget.source.videoId ?? firstVideo?.videoId,
    );
    final durationLabel =
        widget.source.kind == YoutubeUrlKind.video ? _formatDuration(firstVideo?.duration) : null;
    final selectedVault = widget.vaultOptions
            .where((v) => v.chatId == _targetChatId)
            .firstOrNull ??
        widget.vaultOptions.firstOrNull;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 16 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(AppUiTokens.controlRadius),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.4),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _YoutubeThumbnail(
                        key: const ValueKey('youtube-preview-thumb'),
                        url: previewThumbUrl,
                        width: 112,
                        height: 63,
                        radius: 8,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.source.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (widget.source.author != null &&
                                widget.source.author!.trim().isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                widget.source.author!.trim(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                            const SizedBox(height: 4),
                            Text(
                              [
                                widget.settings.t('youtube_video_count', {
                                  'count': '${widget.source.videoCount}',
                                }),
                                if (durationLabel != null) durationLabel,
                              ].join(' · '),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.source.kind == YoutubeUrlKind.mixed) ...[
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(
                      value: true,
                      label: Text(s['youtube_mode_playlist']!),
                    ),
                    ButtonSegment(
                      value: false,
                      label: Text(s['youtube_mode_single']!),
                    ),
                  ],
                  selected: {_asPlaylist},
                  onSelectionChanged: (sel) {
                    setState(() => _asPlaylist = sel.first);
                  },
                ),
              ],
              if (selectedVault != null) ...[
                const SizedBox(height: 12),
                _VaultPickerField(
                  fieldKey: const ValueKey('youtube-config-vault-selector'),
                  label: s['youtube_vault_label']!,
                  valueLabel: selectedVault.title,
                  isShared: selectedVault.isShared,
                  onTap: () async {
                    final picked = await _showVaultPickerSheet(
                      context,
                      settings: widget.settings,
                      options: widget.vaultOptions,
                      selectedChatId: selectedVault.chatId,
                    );
                    if (picked != null && mounted) {
                      setState(() => _targetChatId = picked);
                    }
                  },
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('youtube-config-folder-field'),
                controller: _folderCtrl,
                decoration: InputDecoration(
                  labelText: s['youtube_dest_folder_label']!,
                  hintText: _defaultFolder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Builder(
                builder: (_) {
                  final showSizes =
                      !_asPlaylist || widget.source.kind == YoutubeUrlKind.video;
                  final sizes = showSizes
                      ? widget.source.qualitySizeBytes
                      : const <int, int>{};
                  final selectedBytes = sizes[_quality];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        selectedBytes != null && selectedBytes > 0
                            ? '${s['youtube_quality_label']!} · ~${formatTransferBytes(selectedBytes)}'
                            : s['youtube_quality_label']!,
                        style: theme.textTheme.labelMedium,
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final q in _kQualityOptions)
                            AppCapsulePill(
                              icon: Icons.high_quality_outlined,
                              label: (sizes[q] != null && sizes[q]! > 0)
                                  ? '${q}p · ~${formatTransferBytes(sizes[q]!)}'
                                  : '${q}p',
                              active: _quality == q,
                              maxWidth: 165,
                              onTap: () => setState(() => _quality = q),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('youtube-encrypt-switch'),
                contentPadding: EdgeInsets.zero,
                title: Text(s['youtube_encrypt_label']!),
                value: _encrypt,
                onChanged: (v) => setState(() => _encrypt = v),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: _busy ? null : () => Navigator.pop(context, false),
                    child: Text(s['action_cancel']!),
                  ),
                  if (_asPlaylist)
                    OutlinedButton(
                      onPressed: _busy ? null : () => _submit(syncNow: false),
                      child: Text(s['youtube_save_btn']!),
                    ),
                  FilledButton(
                    onPressed: _busy ? null : () => _submit(syncNow: true),
                    child: Text(
                      _asPlaylist
                          ? s['youtube_save_and_sync_btn']!
                          : s['youtube_import_single_btn']!,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EditPlaylistSheet extends StatefulWidget {
  final YoutubePlaylistRecord playlist;
  final YoutubeSyncService syncService;
  final List<YoutubeVaultOption> vaultOptions;
  final AppSettingsProvider settings;

  const _EditPlaylistSheet({
    required this.playlist,
    required this.syncService,
    required this.vaultOptions,
    required this.settings,
  });

  @override
  State<_EditPlaylistSheet> createState() => _EditPlaylistSheetState();
}

class _EditPlaylistSheetState extends State<_EditPlaylistSheet> {
  late final TextEditingController _folderCtrl;
  late int _targetChatId;
  late int _quality;
  late bool _encrypt;

  @override
  void initState() {
    super.initState();
    _folderCtrl = TextEditingController(text: widget.playlist.destFolder);
    _targetChatId = widget.playlist.targetChatId;
    _quality = widget.playlist.preferredQuality;
    _encrypt = widget.playlist.encryptEnabled;
  }

  @override
  void dispose() {
    _folderCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings.labels;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final selectedVault = widget.vaultOptions
            .where((v) => v.chatId == _targetChatId)
            .firstOrNull ??
        widget.vaultOptions.firstOrNull;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 16 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s['youtube_edit_title']!,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 12),
              if (selectedVault != null) ...[
                _VaultPickerField(
                  label: s['youtube_vault_label']!,
                  valueLabel: selectedVault.title,
                  isShared: selectedVault.isShared,
                  onTap: () async {
                    final picked = await _showVaultPickerSheet(
                      context,
                      settings: widget.settings,
                      options: widget.vaultOptions,
                      selectedChatId: selectedVault.chatId,
                    );
                    if (picked != null && mounted) {
                      setState(() => _targetChatId = picked);
                    }
                  },
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _folderCtrl,
                decoration: InputDecoration(
                  labelText: s['youtube_dest_folder_label']!,
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final q in _kQualityOptions)
                    AppCapsulePill(
                      icon: Icons.high_quality_outlined,
                      label: '${q}p',
                      active: _quality == q,
                      maxWidth: 110,
                      onTap: () => setState(() => _quality = q),
                    ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s['youtube_encrypt_label']!),
                value: _encrypt,
                onChanged: (v) => setState(() => _encrypt = v),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(s['action_cancel']!),
                  ),
                  FilledButton(
                    onPressed: () async {
                      await widget.syncService.savePlaylist(
                        widget.playlist.copyWith(
                          destFolder: _folderCtrl.text,
                          targetChatId: _targetChatId,
                          preferredQuality: _quality,
                          encryptEnabled: _encrypt,
                        ),
                      );
                      if (context.mounted) Navigator.pop(context, true);
                    },
                    child: Text(s['youtube_save_btn']!),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
