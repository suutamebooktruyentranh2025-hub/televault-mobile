import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/youtube_sync_models.dart';
import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../services/youtube/native_yt_dlp_engine.dart';
import '../services/youtube/youtube_engine.dart';
import '../services/youtube/youtube_sync_service.dart';
import '../utils/transfer_format.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/youtube/youtube_queue_panel.dart';
import '../widgets/youtube/youtube_thumbnail.dart';

const List<int> _kQualityOptions = [1080, 720, 480, 360];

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
  late YoutubeQuickPrefs _quickPrefs;
  bool _needsPrefsConfirmation = false;
  ParsedYoutubeUrl? _parsedInput;
  YoutubeMixedScope _mixedScope = YoutubeMixedScope.videoOnly;
  bool _inspecting = false;
  bool _updatingYtDlp = false;
  YoutubeSectionMode _localSectionMode = YoutubeSectionMode.sync;

  DriveUiProvider? _maybeDriveUi(BuildContext context, {bool listen = false}) {
    try {
      return Provider.of<DriveUiProvider>(context, listen: listen);
    } catch (_) {
      return null;
    }
  }

  void _setSectionMode(YoutubeSectionMode next) {
    final ui = _maybeDriveUi(context);
    if (ui != null) {
      ui.setYoutubeSectionMode(next);
    }
    if (mounted) {
      setState(() => _localSectionMode = next);
    }
  }

  @override
  void initState() {
    super.initState();
    _selectedChatId = _resolveValidChatId(widget.defaultChatId);
    _quickPrefs = YoutubeQuickPrefs(targetChatId: _selectedChatId);
    _urlCtrl.addListener(_onUrlChanged);
    unawaited(_loadQuickPrefs());
  }

  Future<void> _loadQuickPrefs() async {
    try {
      final loaded = await widget.syncService.loadQuickPrefs();
      if (!mounted) return;
      final saved = loaded.prefs;
      if (loaded.corrupted) {
        setState(() => _needsPrefsConfirmation = true);
        return;
      }
      if (saved != null) {
        final vaultExists = widget.vaultOptions.isEmpty ||
            widget.vaultOptions.any((v) => v.chatId == saved.targetChatId);
        setState(() {
          if (vaultExists) {
            _quickPrefs = saved;
            _selectedChatId = saved.targetChatId;
            _needsPrefsConfirmation = false;
          } else {
            _quickPrefs = saved.copyWith(
              targetChatId: _resolveValidChatId(widget.defaultChatId),
            );
            _selectedChatId = _quickPrefs.targetChatId;
            _needsPrefsConfirmation = true;
          }
        });
      }
    } catch (_) {}
  }

  void _onUrlChanged() {
    final raw = _urlCtrl.text.trim();
    ParsedYoutubeUrl? parsed;
    if (raw.isNotEmpty) {
      try {
        parsed = widget.syncService.engine.parseUrl(raw);
      } on FormatException {
        parsed = null;
      }
    }
    final kindChanged = parsed?.kind != _parsedInput?.kind ||
        parsed?.videoId != _parsedInput?.videoId ||
        parsed?.playlistId != _parsedInput?.playlistId;
    if (kindChanged && mounted) {
      setState(() {
        _parsedInput = parsed;
        if (parsed?.kind != YoutubeUrlKind.mixed) {
          _mixedScope = YoutubeMixedScope.videoOnly;
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant YoutubeSyncScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final valid = _resolveValidChatId(_selectedChatId);
    if (valid != _selectedChatId) {
      _selectedChatId = valid;
      _quickPrefs = _quickPrefs.copyWith(targetChatId: valid);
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
    _urlCtrl.removeListener(_onUrlChanged);
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _onPastePressed() async {
    try {
      final data = await Clipboard.getData('text/plain');
      final text = data?.text?.trim() ?? '';
      if (!mounted || text.isEmpty) return;
      _urlCtrl.text = text;
      _urlCtrl.selection = TextSelection.collapsed(offset: text.length);
    } catch (_) {}
  }

  Future<void> _onQuickSyncPressed() async {
    final settings = context.read<AppSettingsProvider>();
    final raw = _urlCtrl.text.trim();
    if (raw.isEmpty) return;

    final ParsedYoutubeUrl parsed;
    try {
      parsed = widget.syncService.engine.parseUrl(raw);
    } on FormatException {
      _showSnack(settings.t('youtube_invalid_url'));
      return;
    }

    if (_needsPrefsConfirmation) {
      _showSnack(settings.t('youtube_queue_confirm_prefs_snack'));
      await _onCustomizePressed();
      return;
    }

    final scoped = resolveParsedYoutubeScope(parsed, mixedScope: _mixedScope);
    final canonicalUrl =
        canonicalizeYoutubeUrl(raw, mixedScope: _mixedScope);
    final wasBusy = widget.syncService.hasPendingWork;

    final YoutubeSyncRequest request;
    if (scoped.kind == YoutubeUrlKind.playlist && scoped.playlistId != null) {
      final existing = widget.syncService.playlists
          .where((s) => s.playlist.playlistId == scoped.playlistId)
          .firstOrNull
          ?.playlist;
      request = YoutubeSyncRequest(
        sourceKind: YoutubeSyncSourceKind.playlist,
        canonicalId: scoped.playlistId!,
        canonicalUrl: canonicalUrl,
        title: existing?.title,
        targetChatId: existing?.targetChatId ?? _quickPrefs.targetChatId,
        destFolder: existing?.destFolder ?? _quickPrefs.customPlaylistFolder,
        preferredQuality:
            existing?.preferredQuality ?? _quickPrefs.preferredQuality,
        encryptEnabled: existing?.encryptEnabled ?? _quickPrefs.encryptEnabled,
        savePlaylistRecord: true,
      );
    } else {
      final videoId = scoped.videoId ?? '';
      request = YoutubeSyncRequest(
        sourceKind: YoutubeSyncSourceKind.video,
        canonicalId: videoId,
        canonicalUrl: canonicalUrl,
        targetChatId: _quickPrefs.targetChatId,
        destFolder: _quickPrefs.resolveVideoFolder(),
        preferredQuality: _quickPrefs.preferredQuality,
        encryptEnabled: _quickPrefs.encryptEnabled,
      );
    }

    final result = widget.syncService.enqueue(request);
    if (result.accepted) {
      if (_urlCtrl.text.trim() == raw) {
        _urlCtrl.clear();
      }
      if (wasBusy && mounted) {
        _showSnack(settings.t('youtube_queue_added_snack'));
      }
    } else if (result.rejectReason == YoutubeEnqueueRejectReason.duplicate) {
      _showSnack(settings.t('youtube_queue_duplicate_snack'));
    }
  }

  Future<void> _onCustomizePressed() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final settings = context.read<AppSettingsProvider>();
    if (_inspecting) return;
    final raw = _urlCtrl.text.trim();
    if (raw.isEmpty) {
      await _openQuickPrefsSheet(settings);
      return;
    }

    final ParsedYoutubeUrl parsed;
    try {
      parsed = widget.syncService.engine.parseUrl(raw);
    } on FormatException {
      _showSnack(settings.t('youtube_invalid_url'));
      return;
    }

    final scoped = resolveParsedYoutubeScope(parsed, mixedScope: _mixedScope);
    final canonicalUrl =
        canonicalizeYoutubeUrl(raw, mixedScope: _mixedScope);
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
        info = await widget.syncService.engine.inspectUrl(canonicalUrl);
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
    final result = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: _sheetConstraints(context),
      builder: (_) => _ConfigureYoutubeSheet(
        source: info,
        rawUrl: canonicalUrl,
        syncService: widget.syncService,
        vaultOptions: widget.vaultOptions,
        initialChatId: _quickPrefs.targetChatId,
        initialPrefs: _quickPrefs,
        initialAsPlaylist: scoped.kind == YoutubeUrlKind.playlist,
        settings: settings,
        onPrefsUpdated: (nextPrefs) {
          if (!mounted) return;
          setState(() {
            _quickPrefs = nextPrefs;
            _selectedChatId = nextPrefs.targetChatId;
            _needsPrefsConfirmation = false;
          });
        },
      ),
    );
    if (result != null && mounted) {
      if (_urlCtrl.text.trim() == raw) {
        _urlCtrl.clear();
      }
      if (result == 'saved_playlist') {
        _setSectionMode(YoutubeSectionMode.playlist);
      } else if (result == 'synced') {
        _setSectionMode(YoutubeSectionMode.sync);
      }
    }
  }

  Future<void> _openQuickPrefsSheet(AppSettingsProvider settings) async {
    final nextPrefs = await showModalBottomSheet<YoutubeQuickPrefs>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: _sheetConstraints(context),
      builder: (_) => _QuickPrefsSheet(
        initialPrefs: _quickPrefs,
        vaultOptions: widget.vaultOptions,
        settings: settings,
      ),
    );
    if (nextPrefs == null || !mounted) return;
    try {
      await widget.syncService.saveQuickPrefs(nextPrefs);
    } catch (e) {
      if (mounted) {
        _showSnack(settings.t('action_failed', {'error': '$e'}));
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _quickPrefs = nextPrefs;
      _selectedChatId = nextPrefs.targetChatId;
      _needsPrefsConfirmation = false;
    });
  }

  void _onRetryJob(YoutubeSyncJobSnapshot job) {
    final settings = context.read<AppSettingsProvider>();
    final res = widget.syncService.enqueue(job.request);
    if (!res.accepted &&
        res.rejectReason == YoutubeEnqueueRejectReason.duplicate) {
      _showSnack(settings.t('youtube_queue_duplicate_snack'));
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
    if (mounted) {
      _setSectionMode(YoutubeSectionMode.sync);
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
          final next = _quickPrefs.copyWith(targetChatId: picked);
          setState(() {
            _selectedChatId = picked;
            _quickPrefs = next;
            _needsPrefsConfirmation = false;
          });
          unawaited(widget.syncService.saveQuickPrefs(next));
        }
      case 'update_ytdlp':
        unawaited(_onUpdateYtDlp());
    }
  }

  Future<void> _onOpenPlaylistActions(
    YoutubePlaylistSummary item,
    AppSettingsProvider settings, {
    required bool isLocked,
  }) async {
    final s = settings.labels;
    final pl = item.playlist;
    final action = await showAppOptionsSheet<String>(
      context,
      sheetKey: const ValueKey('youtube-playlist-actions-sheet'),
      title: pl.title,
      options: [
        AppSheetOption<String>(
          value: 'edit',
          label: s['youtube_edit_title']!,
          icon: Icons.edit_outlined,
        ),
        if (item.failedCount > 0)
          AppSheetOption<String>(
            value: 'retry',
            label: s['youtube_retry_failed']!,
            icon: Icons.refresh_rounded,
          ),
        AppSheetOption<String>(
          value: 'open_folder',
          label: s['youtube_open_folder']!,
          icon: Icons.folder_open_outlined,
        ),
        AppSheetOption<String>(
          value: 'remove',
          label: s['youtube_remove']!,
          icon: Icons.delete_outline_rounded,
          destructive: true,
          dividerBefore: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'open_folder') {
      widget.onOpenFolder(pl.targetChatId, pl.destFolder);
      return;
    }
    if (isLocked) {
      _showSnack(s['youtube_playlist_locked_snack']!);
      return;
    }
    switch (action) {
      case 'edit':
        unawaited(_onEditPlaylist(pl));
      case 'retry':
        unawaited(_onSyncPlaylist(pl, retryFailedOnly: true));
      case 'remove':
        unawaited(widget.syncService.removePlaylist(pl.playlistId));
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
        final isSyncRunning = activeRun?.running == true;
        final sectionMode =
            _maybeDriveUi(context, listen: true)?.youtubeSectionMode ??
                _localSectionMode;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.showHeader) ...[
              _SectionSwitcherBar(
                mode: sectionMode,
                playlistCount: playlists.length,
                runningPercent: isSyncRunning ? activeRun!.overallPercent : null,
                settings: settings,
                onModeChanged: _setSectionMode,
              ),
              const Divider(height: 1),
            ],
            if (sectionMode == YoutubeSectionMode.sync)
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                        child: Material(
                          color: cs.surfaceContainerLow,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              AppUiTokens.cardRadius,
                            ),
                            side: BorderSide(
                              color: cs.outlineVariant.withValues(alpha: 0.45),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                            TextField(
                              key: const ValueKey('youtube-url-field'),
                              controller: _urlCtrl,
                              decoration: InputDecoration(
                                labelText: s['youtube_url_label']!,
                                hintText: s['youtube_url_hint']!,
                                isDense: true,
                                prefixIcon:
                                    const Icon(Icons.link_rounded, size: 19),
                                suffixIcon: IconButton(
                                  key: const ValueKey('youtube-paste-btn'),
                                  tooltip: s['youtube_paste_tooltip']!,
                                  icon: const Icon(
                                    Icons.content_paste_rounded,
                                    size: 19,
                                  ),
                                  onPressed: () => unawaited(_onPastePressed()),
                                ),
                              ),
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) =>
                                  unawaited(_onQuickSyncPressed()),
                            ),
                            if (_parsedInput?.kind == YoutubeUrlKind.mixed) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  ChoiceChip(
                                    key: const ValueKey('youtube-scope-video'),
                                    label: Text(s['youtube_scope_video']!),
                                    selected: _mixedScope ==
                                        YoutubeMixedScope.videoOnly,
                                    onSelected: (_) => setState(
                                      () => _mixedScope =
                                          YoutubeMixedScope.videoOnly,
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  ChoiceChip(
                                    key: const ValueKey(
                                      'youtube-scope-playlist',
                                    ),
                                    label: Text(s['youtube_scope_playlist']!),
                                    selected: _mixedScope ==
                                        YoutubeMixedScope.playlist,
                                    onSelected: (_) => setState(
                                      () => _mixedScope =
                                          YoutubeMixedScope.playlist,
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ],
                              ),
                            ],
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: _inspecting
                                        ? null
                                        : () => unawaited(_onCustomizePressed()),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                        horizontal: 2,
                                      ),
                                      child: Text(
                                        key: const ValueKey(
                                          'youtube-quick-summary',
                                        ),
                                        '${_vaultTitle(_quickPrefs.targetChatId, settings)} · ${_quickPrefs.preferredQuality}p · ${_quickPrefs.encryptEnabled ? s['youtube_encrypt_on']! : s['youtube_encrypt_off']!}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            theme.textTheme.labelSmall?.copyWith(
                                          color: _needsPrefsConfirmation
                                              ? cs.error
                                              : cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  key: const ValueKey('youtube-customize-btn'),
                                  tooltip: s['youtube_customize_tooltip']!,
                                  icon: _inspecting
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.tune_rounded, size: 19),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: _inspecting
                                      ? null
                                      : () => unawaited(_onCustomizePressed()),
                                ),
                                IconButton(
                                  key: const ValueKey('youtube-more-btn'),
                                  tooltip: s['youtube_more_options']!,
                                  icon: const Icon(
                                    Icons.more_vert_rounded,
                                    size: 19,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => unawaited(
                                    _onOpenMoreOptions(settings),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            FilledButton(
                              key: const ValueKey('youtube-add-btn'),
                              onPressed: () => unawaited(_onQuickSyncPressed()),
                              child: Text(
                                widget.syncService.hasPendingWork
                                    ? s['youtube_add_to_queue_btn']!
                                    : s['youtube_sync_now_btn']!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (activeRun != null &&
                          (activeRun.running || activeRun.items.isNotEmpty))
                        _ActiveSyncCard(
                          run: activeRun,
                          vaultName:
                              _vaultTitle(activeRun.targetChatId, settings),
                          settings: settings,
                          onOpenFolder: () => widget.onOpenFolder(
                            activeRun.targetChatId,
                            activeRun.destFolder,
                          ),
                          onPause: widget.syncService.pauseSync,
                          onCancel: widget.syncService.cancelSync,
                        ),
                      YoutubeQueuePanel(
                        syncService: widget.syncService,
                        settings: settings,
                        vaultTitleFor: (chatId) =>
                            _vaultTitle(chatId, settings),
                        onOpenFolder: widget.onOpenFolder,
                        onRetryJob: _onRetryJob,
                      ),
                      if ((activeRun == null ||
                              (!activeRun.running &&
                                  activeRun.items.isEmpty)) &&
                          !widget.syncService.hasPendingWork &&
                          widget.syncService.recentJobs.isEmpty)
                        _SyncIdleCard(settings: settings),
                    ],
                  ),
                ),
              )
            else ...[
              Builder(
                builder: (_) {
                  final totalSynced = playlists.fold<int>(
                    0,
                    (sum, p) => sum + p.syncedCount,
                  );
                  final summaryText = totalSynced > 0
                      ? '${settings.t('youtube_playlist_count', {'count': '${playlists.length}'})} · ${settings.t('youtube_synced_badge', {'synced': '$totalSynced'})}'
                      : settings.t('youtube_playlist_count', {
                          'count': '${playlists.length}',
                        });
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            summaryText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (playlists.isNotEmpty)
                          Material(
                            color: AppUiTokens.softPrimaryFill(
                              cs,
                              theme.brightness,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: AppUiTokens.softPrimaryBorder(
                                  cs,
                                  theme.brightness,
                                ),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: const ValueKey(
                                'youtube-playlist-add-link-btn',
                              ),
                              onTap: () =>
                                  _setSectionMode(YoutubeSectionMode.sync),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                child: Text(
                                  s['youtube_playlist_add_link']!,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: cs.primary,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
              Expanded(
                child: playlists.isEmpty
                    ? LayoutBuilder(
                        builder: (context, constraints) =>
                            SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: constraints.maxHeight,
                            ),
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Material(
                                  color: cs.surfaceContainerLow,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppUiTokens.cardRadius,
                                    ),
                                    side: BorderSide(
                                      color: cs.outlineVariant.withValues(
                                        alpha: 0.45,
                                      ),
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
                                            borderRadius:
                                                BorderRadius.circular(14),
                                          ),
                                          child: SizedBox(
                                            width: 48,
                                            height: 48,
                                            child: Icon(
                                              Icons.playlist_play_rounded,
                                              size: 26,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        Text(
                                          s['youtube_empty']!,
                                          textAlign: TextAlign.center,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                        const SizedBox(height: 14),
                                        FilledButton(
                                          key: const ValueKey(
                                            'youtube-playlist-add-link-btn',
                                          ),
                                          onPressed: () => _setSectionMode(
                                            YoutubeSectionMode.sync,
                                          ),
                                          child: Text(
                                            s['youtube_playlist_add_link']!,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
                        itemCount: playlists.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final item = playlists[index];
                          final pl = item.playlist;
                          final isThisRunning = activeRun?.running == true &&
                              activeRun?.playlistId == pl.playlistId;
                          final isLocked = widget.syncService
                              .isPlaylistLocked(pl.playlistId);
                          final destLabel =
                              '${_vaultTitle(pl.targetChatId, settings)} · ${pl.destFolder}';
                          final cardRadius =
                              BorderRadius.circular(AppUiTokens.cardRadius);
                          return Material(
                            color: cs.surfaceContainerLow,
                            shape: RoundedRectangleBorder(
                              borderRadius: cardRadius,
                              side: BorderSide(
                                color: isThisRunning
                                    ? AppUiTokens.softPrimaryBorder(
                                        cs,
                                        theme.brightness,
                                      )
                                    : cs.outlineVariant.withValues(alpha: 0.45),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  InkWell(
                                    borderRadius: BorderRadius.circular(10),
                                    onTap: () => widget.onOpenFolder(
                                      pl.targetChatId,
                                      pl.destFolder,
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        YoutubeThumbnail(
                                          key: ValueKey(
                                            'youtube-playlist-thumb-${pl.playlistId}',
                                          ),
                                          url: pl.thumbnailUrl,
                                          width: 104,
                                          height: 58,
                                          radius: 10,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                pl.title,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme
                                                    .textTheme.bodyMedium
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                destLabel,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                  color: cs.onSurfaceVariant,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (isThisRunning) ...[
                                    const SizedBox(height: 8),
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: LinearProgressIndicator(
                                        key: ValueKey(
                                          'youtube-playlist-progress-${pl.playlistId}',
                                        ),
                                        minHeight: 4,
                                        value: activeRun!.overallFraction,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      if (isThisRunning)
                                        InkWell(
                                          key: ValueKey(
                                            'youtube-playlist-running-badge-${pl.playlistId}',
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            AppUiTokens.badgeRadius,
                                          ),
                                          onTap: () => _setSectionMode(
                                            YoutubeSectionMode.sync,
                                          ),
                                          child: AppStatusBadge(
                                            label:
                                                '${activeRun!.overallPercent}%',
                                            backgroundColor: cs.primary
                                                .withValues(alpha: 0.14),
                                            foregroundColor: cs.primary,
                                          ),
                                        ),
                                      AppStatusBadge(
                                        label: '${pl.preferredQuality}p',
                                        backgroundColor:
                                            cs.surfaceContainerHighest,
                                        foregroundColor: cs.onSurfaceVariant,
                                      ),
                                      AppStatusBadge(
                                        label: settings.t(
                                          'youtube_synced_badge',
                                          {'synced': '${item.syncedCount}'},
                                        ),
                                        backgroundColor: cs.tertiary
                                            .withValues(alpha: 0.14),
                                        foregroundColor: cs.tertiary,
                                      ),
                                      if (item.failedCount > 0)
                                        AppStatusBadge(
                                          label: settings.t(
                                            'youtube_failed_badge',
                                            {'failed': '${item.failedCount}'},
                                          ),
                                          backgroundColor:
                                              cs.error.withValues(alpha: 0.14),
                                          foregroundColor: cs.error,
                                        ),
                                      if (pl.encryptEnabled)
                                        AppStatusBadge(
                                          label: s['youtube_encrypted_badge']!,
                                          backgroundColor: cs.primary
                                              .withValues(alpha: 0.14),
                                          foregroundColor: cs.primary,
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  const Divider(height: 1),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Wrap(
                                          spacing: 6,
                                          runSpacing: 6,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            FilledButton.tonalIcon(
                                              key: ValueKey(
                                                'youtube-playlist-sync-btn-${pl.playlistId}',
                                              ),
                                              style:
                                                  FilledButton.styleFrom(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 12,
                                                  vertical: 6,
                                                ),
                                                minimumSize: const Size(0, 34),
                                                tapTargetSize:
                                                    MaterialTapTargetSize
                                                        .shrinkWrap,
                                              ),
                                              onPressed: isThisRunning
                                                  ? null
                                                  : () {
                                                      if (isLocked) {
                                                        _showSnack(
                                                          s['youtube_playlist_locked_snack']!,
                                                        );
                                                        return;
                                                      }
                                                      unawaited(
                                                        _onSyncPlaylist(pl),
                                                      );
                                                    },
                                              icon: const Icon(
                                                Icons.sync_rounded,
                                                size: 16,
                                              ),
                                              label: Text(
                                                s['youtube_sync_btn']!,
                                                style: theme
                                                    .textTheme.labelMedium
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                            if (item.failedCount > 0 &&
                                                !isThisRunning)
                                              OutlinedButton(
                                                key: ValueKey(
                                                  'youtube-playlist-retry-btn-${pl.playlistId}',
                                                ),
                                                style: OutlinedButton.styleFrom(
                                                  foregroundColor: cs.error,
                                                  side: BorderSide(
                                                    color: cs.error.withValues(
                                                      alpha: 0.45,
                                                    ),
                                                  ),
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 10,
                                                    vertical: 6,
                                                  ),
                                                  minimumSize:
                                                      const Size(0, 34),
                                                  tapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                ),
                                                onPressed: () {
                                                  if (isLocked) {
                                                    _showSnack(
                                                      s['youtube_playlist_locked_snack']!,
                                                    );
                                                    return;
                                                  }
                                                  unawaited(
                                                    _onSyncPlaylist(
                                                      pl,
                                                      retryFailedOnly: true,
                                                    ),
                                                  );
                                                },
                                                child: Text(
                                                  s['youtube_retry_failed_short']!,
                                                  style: theme
                                                      .textTheme.labelMedium
                                                      ?.copyWith(
                                                    color: cs.error,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        style: IconButton.styleFrom(
                                          minimumSize: const Size(36, 36),
                                          fixedSize: const Size(36, 36),
                                          padding: EdgeInsets.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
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
                                      IconButton(
                                        key: ValueKey(
                                          'youtube-playlist-menu-btn-${pl.playlistId}',
                                        ),
                                        style: IconButton.styleFrom(
                                          minimumSize: const Size(36, 36),
                                          fixedSize: const Size(36, 36),
                                          padding: EdgeInsets.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        tooltip: s['youtube_more_options']!,
                                        icon: const Icon(
                                          Icons.more_vert_rounded,
                                          size: 20,
                                        ),
                                        onPressed: () => unawaited(
                                          _onOpenPlaylistActions(
                                            item,
                                            settings,
                                            isLocked: isLocked,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _SectionSwitcherBar extends StatelessWidget {
  final YoutubeSectionMode mode;
  final int playlistCount;
  final int? runningPercent;
  final AppSettingsProvider settings;
  final ValueChanged<YoutubeSectionMode> onModeChanged;

  const _SectionSwitcherBar({
    required this.mode,
    required this.playlistCount,
    required this.runningPercent,
    required this.settings,
    required this.onModeChanged,
  });

  @override
  Widget build(BuildContext context) {
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final isSync = mode == YoutubeSectionMode.sync;
    final currentLabel =
        isSync ? s['youtube_section_sync']! : s['youtube_section_playlist']!;
    final currentIcon =
        isSync ? Icons.sync_rounded : Icons.playlist_play_rounded;
    final currentBadge = isSync
        ? (runningPercent != null ? '$runningPercent%' : null)
        : '$playlistCount';

    Widget buildMenuItem({
      required Key key,
      required bool selected,
      required IconData icon,
      required String title,
      required String subtitle,
      String? badge,
      bool highlightBadge = false,
    }) {
      return Row(
        key: key,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              icon,
              size: 18,
              color: selected ? cs.primary : cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w600,
                          color: selected ? cs.primary : cs.onSurface,
                        ),
                      ),
                    ),
                    if (badge != null) ...[
                      const SizedBox(width: 6),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: highlightBadge
                              ? cs.primary
                              : cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            badge,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: highlightBadge
                                  ? cs.onPrimary
                                  : cs.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: PopupMenuButton<YoutubeSectionMode>(
              key: const ValueKey('youtube-section-dropdown'),
              tooltip: currentLabel,
              initialValue: mode,
              position: PopupMenuPosition.under,
              onSelected: onModeChanged,
              itemBuilder: (_) => [
                PopupMenuItem<YoutubeSectionMode>(
                  value: YoutubeSectionMode.sync,
                  child: buildMenuItem(
                    key: const ValueKey('youtube-section-opt-sync'),
                    selected: isSync,
                    icon: Icons.sync_rounded,
                    title: s['youtube_section_sync']!,
                    subtitle: s['youtube_section_sync_sub']!,
                    badge: runningPercent != null ? '$runningPercent%' : null,
                    highlightBadge: runningPercent != null,
                  ),
                ),
                PopupMenuItem<YoutubeSectionMode>(
                  value: YoutubeSectionMode.playlist,
                  child: buildMenuItem(
                    key: const ValueKey('youtube-section-opt-playlist'),
                    selected: !isSync,
                    icon: Icons.playlist_play_rounded,
                    title: s['youtube_section_playlist']!,
                    subtitle: s['youtube_section_playlist_sub']!,
                    badge: '$playlistCount',
                  ),
                ),
              ],
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppUiTokens.softPrimaryFill(cs, brightness),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: AppUiTokens.softPrimaryBorder(cs, brightness),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(currentIcon, size: 16, color: cs.primary),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          currentLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                      ),
                      if (currentBadge != null) ...[
                        const SizedBox(width: 6),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: isSync
                                ? cs.primary
                                : cs.surface.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            child: Text(
                              currentBadge,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: isSync
                                    ? cs.onPrimary
                                    : cs.onSurfaceVariant,
                                fontWeight: FontWeight.w700,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 2),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 18,
                        color: cs.primary,
                      ),
                    ],
                  ),
                ),
              ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SyncIdleCard extends StatelessWidget {
  final AppSettingsProvider settings;

  const _SyncIdleCard({required this.settings});

  @override
  Widget build(BuildContext context) {
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          border: Border.all(
            color: cs.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          child: Column(
            children: [
              Icon(
                Icons.play_circle_outline_rounded,
                size: 32,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(height: 8),
              Text(
                s['youtube_sync_idle_title']!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                s['youtube_sync_idle_subtitle']!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActiveSyncCard extends StatefulWidget {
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

  @override
  State<_ActiveSyncCard> createState() => _ActiveSyncCardState();
}

class _ActiveSyncCardState extends State<_ActiveSyncCard> {
  bool _itemsExpanded = true;

  @override
  void didUpdateWidget(covariant _ActiveSyncCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.run.playlistId != widget.run.playlistId ||
        oldWidget.run.targetChatId != widget.run.targetChatId ||
        oldWidget.run.destFolder != widget.run.destFolder ||
        oldWidget.run.playlistTitle != widget.run.playlistTitle) {
      _itemsExpanded = true;
    }
  }

  String _stageLabel(YoutubeVideoStage stage) => switch (stage) {
        YoutubeVideoStage.queued => widget.settings.t('youtube_stage_queued'),
        YoutubeVideoStage.downloading =>
          widget.settings.t('youtube_stage_downloading'),
        YoutubeVideoStage.muxing => widget.settings.t('youtube_stage_muxing'),
        YoutubeVideoStage.uploading =>
          widget.settings.t('youtube_stage_uploading'),
        YoutubeVideoStage.synced => widget.settings.t('youtube_stage_synced'),
        YoutubeVideoStage.failed => widget.settings.t('youtube_stage_failed'),
        YoutubeVideoStage.skipped => widget.settings.t('youtube_stage_skipped'),
      };

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    final vaultName = widget.vaultName;
    final settings = widget.settings;
    final onOpenFolder = widget.onOpenFolder;
    final onPause = widget.onPause;
    final onCancel = widget.onCancel;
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
    final displayItem = activeItem ?? failedItem ?? run.items.firstOrNull;
    final displayThumbUrl = resolveYoutubeThumbnailUrl(
      displayItem?.thumbnailUrl,
      displayItem?.videoId,
    );
    final doneCount = run.completed + run.failed + run.skipped;

    final canOpen = run.completed > 0;
    final showOpenButton = !run.running && run.completed > 0;
    final radius = BorderRadius.circular(AppUiTokens.cardRadius);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
      child: Material(
        color: cs.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: cs.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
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
                    const SizedBox(width: 8),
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
                if (displayItem != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      YoutubeThumbnail(
                        key: const ValueKey('youtube-active-thumb'),
                        url: displayThumbUrl,
                        width: 116,
                        height: 65,
                        radius: 10,
                        overlayBadge: (run.running &&
                                activeItem != null &&
                                activeItem.stage != YoutubeVideoStage.muxing)
                            ? '${activeItem.stagePercent}%'
                            : null,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              displayItem.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (activeItem != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                [
                                  _stageLabel(activeItem.stage),
                                  if (activeItem.stage !=
                                      YoutubeVideoStage.muxing)
                                    '${activeItem.stagePercent}%',
                                  if (activeItem.bytesDone != null &&
                                      activeItem.bytesTotal != null &&
                                      activeItem.bytesTotal! > 0)
                                    '${formatTransferBytes(activeItem.bytesDone!)} / ${formatTransferBytes(activeItem.bytesTotal!)}',
                                  if (activeItem.uploaderType == 'bot' &&
                                      activeItem.uploaderLabel != null)
                                    activeItem.uploaderLabel!,
                                ].join(' · '),
                                key: const ValueKey(
                                  'youtube-active-stage-detail',
                                ),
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
                    ],
                  ),
                ],
                if (activeItem != null) ...[
                  const SizedBox(height: 8),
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
                if (run.items.length > 1) ...[
                  const SizedBox(height: 10),
                  const Divider(height: 1),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          settings.t('youtube_run_videos_header', {
                            'done': '$doneCount',
                            'total': '${run.items.length}',
                          }),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('youtube-active-items-toggle'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 30),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () =>
                            setState(() => _itemsExpanded = !_itemsExpanded),
                        child: Text(
                          _itemsExpanded
                              ? s['youtube_collapse_list']!
                              : s['youtube_expand_list']!,
                        ),
                      ),
                    ],
                  ),
                  if (_itemsExpanded) ...[
                    const SizedBox(height: 4),
                    Column(
                      key: const ValueKey('youtube-active-items-list'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final item in run.items)
                          _ActiveRunVideoRow(
                            key: ValueKey('youtube-run-item-${item.videoId}'),
                            item: item,
                            stageLabel: _stageLabel(item.stage),
                          ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ActiveRunVideoRow extends StatelessWidget {
  final YoutubeActiveVideoProgress item;
  final String stageLabel;

  const _ActiveRunVideoRow({
    super.key,
    required this.item,
    required this.stageLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isActive = item.stage == YoutubeVideoStage.downloading ||
        item.stage == YoutubeVideoStage.muxing ||
        item.stage == YoutubeVideoStage.uploading;

    final Widget statusWidget = switch (item.stage) {
      YoutubeVideoStage.downloading || YoutubeVideoStage.uploading => Text(
          '${item.stagePercent}%',
          maxLines: 1,
          style: theme.textTheme.labelSmall?.copyWith(
            color: cs.primary,
            fontWeight: FontWeight.w700,
          ),
        ),
      YoutubeVideoStage.muxing => SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(
            strokeWidth: 1.8,
            color: cs.primary,
          ),
        ),
      YoutubeVideoStage.synced => Icon(
          Icons.check_circle_rounded,
          size: 16,
          color: cs.tertiary,
        ),
      YoutubeVideoStage.failed => Icon(
          Icons.error_outline_rounded,
          size: 16,
          color: cs.error,
        ),
      YoutubeVideoStage.skipped => Icon(
          Icons.skip_next_rounded,
          size: 16,
          color: cs.onSurfaceVariant,
        ),
      YoutubeVideoStage.queued => Icon(
          Icons.schedule_rounded,
          size: 16,
          color: cs.onSurfaceVariant,
        ),
    };

    final rowContent = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      child: Row(
        children: [
          YoutubeThumbnail(
            url: resolveYoutubeThumbnailUrl(item.thumbnailUrl, item.videoId),
            width: 56,
            height: 32,
            radius: 6,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
                if (item.stage == YoutubeVideoStage.failed &&
                    item.error != null)
                  Text(
                    item.error!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.error,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: stageLabel,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 28),
              child: Align(
                alignment: Alignment.centerRight,
                child: statusWidget,
              ),
            ),
          ),
        ],
      ),
    );

    if (!isActive) return rowContent;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppUiTokens.softPrimaryFill(cs, theme.brightness),
        borderRadius: BorderRadius.circular(8),
      ),
      child: rowContent,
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
  final YoutubeQuickPrefs? initialPrefs;
  final bool? initialAsPlaylist;
  final ValueChanged<YoutubeQuickPrefs>? onPrefsUpdated;
  final AppSettingsProvider settings;

  const _ConfigureYoutubeSheet({
    required this.source,
    required this.rawUrl,
    required this.syncService,
    required this.vaultOptions,
    required this.initialChatId,
    this.initialPrefs,
    this.initialAsPlaylist,
    this.onPrefsUpdated,
    required this.settings,
  });

  @override
  State<_ConfigureYoutubeSheet> createState() => _ConfigureYoutubeSheetState();
}

class _ConfigureYoutubeSheetState extends State<_ConfigureYoutubeSheet> {
  late final TextEditingController _folderCtrl;
  late int _targetChatId;
  late bool _asPlaylist;
  late int _quality;
  // Encryption is explicitly OFF by default for YouTube sync per spec.
  late bool _encrypt;
  bool _busy = false;

  String _defaultFolder() => _asPlaylist
      ? defaultYoutubePlaylistFolder(widget.source.title)
      : kYoutubeSingleVideosFolder;

  @override
  void initState() {
    super.initState();
    final prefs = widget.initialPrefs;
    _targetChatId = prefs?.targetChatId ?? widget.initialChatId;
    _quality = prefs?.preferredQuality ?? 1080;
    _encrypt = prefs?.encryptEnabled ?? false;
    _asPlaylist = widget.initialAsPlaylist ??
        (widget.source.kind == YoutubeUrlKind.playlist ||
            widget.source.kind == YoutubeUrlKind.mixed);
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
      final updatedPrefs = YoutubeQuickPrefs(
        targetChatId: _targetChatId,
        preferredQuality: _quality,
        encryptEnabled: _encrypt,
        customVideoFolder: !_asPlaylist && rawFolder.isNotEmpty
            ? destFolder
            : widget.initialPrefs?.customVideoFolder,
        customPlaylistFolder: _asPlaylist && rawFolder.isNotEmpty
            ? destFolder
            : widget.initialPrefs?.customPlaylistFolder,
      );
      await widget.syncService.saveQuickPrefs(updatedPrefs);
      widget.onPrefsUpdated?.call(updatedPrefs);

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
        await widget.syncService.savePlaylist(record);
        if (mounted) {
          Navigator.pop(context, syncNow ? 'synced' : 'saved_playlist');
        }
        if (syncNow) {
          widget.syncService.enqueue(YoutubeSyncRequest(
            sourceKind: YoutubeSyncSourceKind.playlist,
            canonicalId: record.playlistId,
            canonicalUrl: record.url,
            title: record.title,
            targetChatId: record.targetChatId,
            destFolder: record.destFolder,
            preferredQuality: record.preferredQuality,
            encryptEnabled: record.encryptEnabled,
            savePlaylistRecord: true,
            preFetchedInfo: widget.source,
          ));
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
        if (mounted) Navigator.pop(context, 'synced');
        widget.syncService.enqueue(YoutubeSyncRequest(
          sourceKind: YoutubeSyncSourceKind.video,
          canonicalId: video.videoId,
          canonicalUrl: 'https://www.youtube.com/watch?v=${video.videoId}',
          title: video.title,
          targetChatId: _targetChatId,
          destFolder: destFolder,
          preferredQuality: _quality,
          encryptEnabled: _encrypt,
          preFetchedInfo: widget.source,
        ));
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
    final previewThumbUrl = resolveYoutubeThumbnailUrl(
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
                      YoutubeThumbnail(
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
                    onPressed: _busy ? null : () => Navigator.pop(context),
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

class _QuickPrefsSheet extends StatefulWidget {
  final YoutubeQuickPrefs initialPrefs;
  final List<YoutubeVaultOption> vaultOptions;
  final AppSettingsProvider settings;

  const _QuickPrefsSheet({
    required this.initialPrefs,
    required this.vaultOptions,
    required this.settings,
  });

  @override
  State<_QuickPrefsSheet> createState() => _QuickPrefsSheetState();
}

class _QuickPrefsSheetState extends State<_QuickPrefsSheet> {
  late final TextEditingController _folderCtrl;
  late int _targetChatId;
  late int _quality;
  late bool _encrypt;

  @override
  void initState() {
    super.initState();
    _targetChatId = widget.initialPrefs.targetChatId;
    _quality = widget.initialPrefs.preferredQuality;
    _encrypt = widget.initialPrefs.encryptEnabled;
    _folderCtrl = TextEditingController(
      text: widget.initialPrefs.customVideoFolder ?? '',
    );
  }

  @override
  void dispose() {
    _folderCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings.labels;
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final selectedVault = widget.vaultOptions
            .where((v) => v.chatId == _targetChatId)
            .firstOrNull ??
        widget.vaultOptions.firstOrNull;

    return SafeArea(
      key: const ValueKey('youtube-quick-prefs-sheet'),
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 16 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s['youtube_quick_prefs_title']!,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              if (selectedVault != null) ...[
                _VaultPickerField(
                  fieldKey: const ValueKey('youtube-quick-vault-selector'),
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
                key: const ValueKey('youtube-quick-folder-field'),
                controller: _folderCtrl,
                decoration: InputDecoration(
                  labelText: s['youtube_dest_folder_label']!,
                  hintText: kYoutubeSingleVideosFolder,
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                s['youtube_quality_label']!,
                style: theme.textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final q in _kQualityOptions)
                    AppCapsulePill(
                      key: ValueKey('youtube-quick-quality-$q'),
                      icon: Icons.high_quality_outlined,
                      label: '${q}p',
                      active: _quality == q,
                      maxWidth: 110,
                      onTap: () => setState(() => _quality = q),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('youtube-quick-encrypt-switch'),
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
                    onPressed: () => Navigator.pop(context),
                    child: Text(s['action_cancel']!),
                  ),
                  FilledButton(
                    key: const ValueKey('youtube-quick-prefs-save-btn'),
                    onPressed: () {
                      final rawFolder = _folderCtrl.text.trim();
                      final updated = widget.initialPrefs.copyWith(
                        targetChatId: selectedVault?.chatId ?? _targetChatId,
                        preferredQuality: _quality,
                        encryptEnabled: _encrypt,
                        customVideoFolder: rawFolder.isNotEmpty
                            ? normalizeYoutubeDestFolder(rawFolder)
                            : null,
                        clearCustomVideoFolder: rawFolder.isEmpty,
                      );
                      Navigator.pop(context, updated);
                    },
                    child: Text(s['youtube_quick_prefs_save_btn']!),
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
