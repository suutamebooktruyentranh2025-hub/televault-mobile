import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/video_player_preferences.dart';
import '../providers/app_settings_provider.dart';
import '../providers/app_update_provider.dart';
import '../providers/session_provider.dart';
import '../providers/shared_vault_provider.dart';
import '../services/crypto/tvenc_key_service.dart';
import '../services/crypto/tvenc_platform.dart';
import '../services/save_as_access.dart';
import '../services/telegram/bot_pool_store.dart';
import '../services/telegram/bot_upload_pool.dart';
import '../settings/app_settings.dart';
import '../theme/crawler_theme.dart';
import '../update/app_update_checker.dart';
import '../update/github_release_config.dart';
import '../utils/bot_error_display.dart';
import '../utils/transfer_concurrency.dart';
import '../utils/transfer_format.dart';
import '../widgets/app_breakpoints.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/app_update_modal.dart';
import '../widgets/crypto/vault_passphrase_dialog.dart';
import '../widgets/theme_card_picker.dart';
import 'tv_management/tv_devices_screen.dart';

class SettingsScreen extends StatefulWidget {
  final bool showAppBar;
  final bool showHeader;
  final TvencKeyService? keyService;
  final int? primaryChatId;

  const SettingsScreen({
    super.key,
    this.showAppBar = true,
    this.showHeader = true,
    this.keyService,
    this.primaryChatId,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int _cacheLimitGb = 2;
  String? _saveAsDir;
  bool _paletteExpanded = false;
  bool _tabsExpanded = false;
  final Set<String> _expandedSections = <String>{};

  bool _isSectionExpanded(String id) => _expandedSections.contains(id);

  void _toggleSection(String id) {
    setState(() {
      if (!_expandedSections.remove(id)) {
        _expandedSections.add(id);
      }
    });
  }
  bool? _tvencUnlocked;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  bool _biometricBusy = false;
  bool _videoBackgroundPlayback = false;
  bool _videoLoop = false;
  bool _videoAutoPlayNext = true;
  VideoPlayerPreferences _videoPrefs = const VideoPlayerPreferences();
  TvencAutoLockPolicy _tvencPolicy = TvencAutoLockPolicy.after5Min;

  TvencKeyService? _resolveKeyService() {
    if (widget.keyService != null) return widget.keyService;
    try {
      return context.read<TvencKeyService?>();
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadTvencStatus() async {
    final ks = _resolveKeyService();
    if (ks == null) return;
    final unlocked = await ks.isUnlocked();
    final policy = await ks.getAutoLockPolicy();
    final available = await TvencPlatform.available();
    final enabled = await ks.biometricsEnabled();
    if (mounted) {
      setState(() {
        _tvencUnlocked = unlocked;
        _tvencPolicy = policy;
        _biometricEnabled = enabled;
        _biometricAvailable = available;
      });
    }
  }

  Future<void> _toggleBiometrics(TvencKeyService keys, bool enabled) async {
    setState(() => _biometricBusy = true);
    try {
      await keys.setBiometricsEnabled(enabled);
      if (mounted) await _loadTvencStatus();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.read<AppSettingsProvider>().t('tvenc_bio_failed')),
        ));
      }
    } finally {
      if (mounted) setState(() => _biometricBusy = false);
    }
  }

  Future<void> _changeTvencPolicy(
    TvencKeyService keyService,
    TvencAutoLockPolicy next,
  ) async {
    await keyService.setAutoLockPolicy(next);
    final unlocked = await keyService.isUnlocked();
    if (mounted) {
      setState(() {
        _tvencPolicy = next;
        _tvencUnlocked = unlocked;
      });
    }
  }

  Future<void> _configureTvencPassphrase(
    TvencKeyService keyService,
    SessionProvider session,
    Map<String, String> s,
  ) async {
    final chatId = widget.primaryChatId ?? session.activeVaultChatId ?? 0;
    final saved = await showConfigureVaultPassphraseDialog(
      context,
      keyService: keyService,
      primaryChatId: chatId,
      isUpdate: _tvencUnlocked == true,
    );
    if (!mounted || !saved) return;
    setState(() => _tvencUnlocked = true);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(s['tvenc_settings_saved_snack']!),
      ),
    );
  }

  IconData _tabIcon(String id) => switch (id) {
        AppTabSettings.tabVault => Icons.home_outlined,
        AppTabSettings.tabShared => Icons.people_outline,
        AppTabSettings.tabTags => Icons.label_outline,
        AppTabSettings.tabTrash => Icons.delete_outline,
        AppTabSettings.tabTransfers => Icons.swap_vert_rounded,
        AppTabSettings.tabDownloads => Icons.offline_pin_outlined,
        AppTabSettings.tabYoutube => Icons.ondemand_video_outlined,
        AppTabSettings.tabSettings => Icons.settings_outlined,
        _ => Icons.tab_outlined,
      };

  Future<void> _hideBottomTab(
    BuildContext context,
    AppSettingsProvider settings,
    String id,
  ) async {
    final s = settings.labels;
    final visible = AppTabSettings.normalizeVisibleTabIds(settings.visibleTabIds);
    if (visible.length <= 2) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(s['settings_tabs_minimum_title']!),
          content: Text(s['settings_tabs_minimum_message']!),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s['action_ok']!),
            ),
          ],
        ),
      );
      return;
    }
    final next = visible.where((current) => current != id).toList();
    await settings.setVisibleTabIds(next);
  }

  @override
  void initState() {
    super.initState();
    _loadDbSettings();
    _loadTvencStatus();
  }

  Future<void> _loadDbSettings() async {
    final session = context.read<SessionProvider>();
    if (!session.hasBoot) return;
    final db = session.boot.db;
    try {
      final cacheBytes = await db.getCacheLimitBytes();
      final saveAs = await db.getSaveAsDirectory();
      final videoPrefs = await db.getVideoPlayerPreferences();
      if (!mounted) return;
      setState(() {
        _cacheLimitGb = (cacheBytes ~/ (1024 * 1024 * 1024)).clamp(1, 10);
        _saveAsDir = saveAs;
        _videoPrefs = videoPrefs;
        _videoBackgroundPlayback = videoPrefs.backgroundPlayback;
        _videoLoop = videoPrefs.loopVideo;
        _videoAutoPlayNext = videoPrefs.autoPlayNext;
      });
    } catch (_) {}
  }

  Future<void> _setVideoBackgroundPlayback(
    SessionProvider session,
    bool enabled,
  ) async {
    final next = _videoPrefs.copyWith(backgroundPlayback: enabled);
    setState(() {
      _videoPrefs = next;
      _videoBackgroundPlayback = enabled;
    });
    if (session.hasBoot) {
      await session.boot.db.setVideoPlayerPreferences(next);
    }
  }

  Future<void> _setVideoLoop(
    SessionProvider session,
    bool enabled,
  ) async {
    final next = _videoPrefs.copyWith(loopVideo: enabled);
    setState(() {
      _videoPrefs = next;
      _videoLoop = next.loopVideo;
      _videoAutoPlayNext = next.autoPlayNext;
    });
    if (session.hasBoot) {
      await session.boot.db.setVideoPlayerPreferences(next);
    }
  }

  Future<void> _setVideoAutoPlayNext(
    SessionProvider session,
    bool enabled,
  ) async {
    final next = _videoPrefs.copyWith(autoPlayNext: enabled);
    setState(() {
      _videoPrefs = next;
      _videoLoop = next.loopVideo;
      _videoAutoPlayNext = next.autoPlayNext;
    });
    if (session.hasBoot) {
      await session.boot.db.setVideoPlayerPreferences(next);
    }
  }

  Future<void> _pickSaveAsDir(
    SessionProvider session,
    Map<String, String> s,
  ) async {
    if (!session.hasBoot) return;
    try {
      final picked = await FilePicker.getDirectoryPath(
        dialogTitle: s['settings_save_as_dialog'],
      );
      if (picked == null) return;
      final bookmark = await SaveAsAccess.createBookmark(picked);
      await session.boot.db.setSaveAsDirectory(picked, bookmark: bookmark);
      if (mounted) setState(() => _saveAsDir = picked);
      if (mounted && bookmark == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s['settings_save_as_bookmark']!)),
        );
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      final settings = context.read<AppSettingsProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            settings.t('folder_pick_error', {'error': e.message ?? e.code}),
          ),
        ),
      );
    }
  }

  Future<void> _clearSaveAsDir(SessionProvider session) async {
    if (!session.hasBoot) return;
    await session.boot.db.clearSaveAsDirectory();
    if (mounted) setState(() => _saveAsDir = null);
  }

  Future<void> _pickMaxConcurrent(
    SessionProvider session,
    Map<String, String> s,
  ) async {
    final config = buildConcurrentTransferOptions(
      enabledBotCount: session.enabledUploadBotCount,
      currentValue: session.queue.maxConcurrent,
    );
    final current = session.queue.maxConcurrent.clamp(1, config.maxOption);
    final picked = await showAppOptionsSheet<int>(
      context,
      title: s['settings_transfers']!,
      options: [
        for (final n in config.options)
          AppSheetOption<int>(
            value: n,
            icon: Icons.swap_vert_rounded,
            label: '$n',
            selected: n == current,
          ),
      ],
    );
    if (picked == null || !mounted || !session.hasBoot) return;
    setState(() => session.queue.maxConcurrent = picked);
    await session.boot.db.setMaxConcurrentTransfers(picked);
  }

  Future<void> _showAddBotDialog(
    SessionProvider session,
    AppSettingsProvider settings,
  ) async {
    final added = await showDialog<bool>(
      context: context,
      builder: (_) => _AddBotDialog(session: session, settings: settings),
    );
    if (added == true && mounted) setState(() {});
  }

  Future<void> _testBot(
    SessionProvider session,
    AppSettingsProvider settings,
    BotWorkerSnapshot bot,
  ) async {
    final res = await session.testUploadBot(bot.id);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final label = res.username.isNotEmpty
        ? res.username
        : (bot.username.isNotEmpty ? bot.username : bot.name);
    String message;
    if (!res.ok) {
      final err = formatBotLastError(
            res.error,
            (key, [params]) => settings.t(key, params ?? const {}),
          ) ??
          res.error ??
          '';
      message = settings.t('upload_boost_test_fail', {'error': err});
    } else if (res.canPost == false) {
      message = settings.t('upload_boost_test_no_rights', {'username': label});
    } else if (res.canPost == true) {
      message = settings.t('upload_boost_test_ok', {'username': label});
    } else {
      message = settings.t('upload_boost_test_ok_no_channel', {'username': label});
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _buildBotPoolCard(
    BuildContext context,
    SessionProvider session,
    AppSettingsProvider settings,
  ) {
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final snap = session.botPoolSnapshot;
    return AppSurfaceCard(
      headerKey: const ValueKey<String>('settings_section_header_bot_pool'),
      icon: Icons.smart_toy_outlined,
      title: s['upload_boost_title']!,
      expanded: _isSectionExpanded('bot_pool'),
      onHeaderTap: () => _toggleSection('bot_pool'),
      padding: const EdgeInsets.all(12),
      child: _SettingsGroupBox(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s['upload_boost_enable']!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        s['upload_boost_enable_hint']!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Switch(
                  value: snap.enabled,
                  onChanged: session.hasBoot
                      ? (v) => unawaited(session.setBotPoolEnabled(v))
                      : null,
                ),
              ],
            ),
          ),
          if (snap.bots.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Text(
                s['upload_boost_empty']!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            )
          else
            for (final bot in snap.bots)
              _buildBotRow(context, session, settings, bot),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: session.hasBoot
                    ? () => _showAddBotDialog(session, settings)
                    : null,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(s['upload_boost_add_bot']!),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBotRow(
    BuildContext context,
    SessionProvider session,
    AppSettingsProvider settings,
    BotWorkerSnapshot bot,
  ) {
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final title = bot.username.isNotEmpty
        ? '@${bot.username}'
        : (bot.name.isNotEmpty ? bot.name : bot.maskedToken);
    final (String statusLabel, Color bg, Color fg) = switch (bot.status) {
      BotWorkerStatus.ready => (
          s['upload_boost_status_ready']!,
          cs.tertiary.withValues(alpha: 0.14),
          cs.tertiary,
        ),
      BotWorkerStatus.starting => (
          s['upload_boost_status_starting']!,
          cs.primary.withValues(alpha: 0.14),
          cs.primary,
        ),
      BotWorkerStatus.cooldown => (
          settings.t('upload_boost_status_cooldown', {
            'sec': '${bot.cooldownRemainingSec}',
          }),
          cs.error.withValues(alpha: 0.14),
          cs.error,
        ),
      BotWorkerStatus.error => (
          s['upload_boost_status_error']!,
          cs.error.withValues(alpha: 0.14),
          cs.error,
        ),
      BotWorkerStatus.disabled => (
          s['upload_boost_status_disabled']!,
          cs.surfaceContainerHighest,
          cs.onSurfaceVariant,
        ),
      BotWorkerStatus.stopped => (
          s['upload_boost_status_stopped']!,
          cs.surfaceContainerHighest,
          cs.onSurfaceVariant,
        ),
    };
    final errText = formatBotLastError(
      bot.lastError,
      (key, [params]) => settings.t(key, params ?? const {}),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        AppStatusBadge(
                          label: statusLabel,
                          backgroundColor: bg,
                          foregroundColor: fg,
                        ),
                        if (bot.activeUploads > 0)
                          AppStatusBadge(
                            label: settings.t('upload_boost_active_uploads', {
                              'count': '${bot.activeUploads}',
                            }),
                            backgroundColor: cs.primary.withValues(alpha: 0.14),
                            foregroundColor: cs.primary,
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        bot.maskedToken,
                        if (bot.uploadedBytes24h > 0)
                          settings.t('upload_boost_uploaded_24h', {
                            'size': formatTransferBytes(bot.uploadedBytes24h),
                          }),
                      ].join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.network_check_rounded, size: 19),
                tooltip: s['upload_boost_test']!,
                onPressed: () => unawaited(_testBot(session, settings, bot)),
              ),
              Switch(
                value: bot.enabled,
                onChanged: (v) =>
                    unawaited(session.toggleUploadBot(bot.id, v)),
              ),
              IconButton(
                icon: Icon(Icons.delete_outline_rounded, size: 19, color: cs.error),
                tooltip: s['upload_boost_delete']!,
                onPressed: () => unawaited(session.removeUploadBot(bot.id)),
              ),
            ],
          ),
          if (errText != null && errText.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              errText,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _pickCacheLimit(
    SessionProvider session,
    Map<String, String> s,
  ) async {
    final picked = await showAppOptionsSheet<int>(
      context,
      title: s['settings_cache']!,
      options: [
        for (final n in [1, 2, 5, 10])
          AppSheetOption<int>(
            value: n,
            icon: Icons.sd_storage_outlined,
            label: '$n GB',
            selected: n == _cacheLimitGb,
          ),
      ],
    );
    if (picked == null || !mounted || !session.hasBoot) return;
    await session.boot.db.setCacheLimitBytes(picked * 1024 * 1024 * 1024);
    if (mounted) setState(() => _cacheLimitGb = picked);
  }

  Future<void> _pickAccount(
    SessionProvider session,
    AppSettingsProvider settings,
  ) async {
    if (!session.hasBoot) return;
    final manager = session.boot.accountManager;
    final accounts = manager.accounts;
    final activeId = manager.activeAccountId;

    final selected = await showAppOptionsSheet<String>(
      context,
      title: settings.t('account_list_title'),
      options: [
        for (final acc in accounts)
          AppSheetOption<String>(
            value: 'account:${acc.id}',
            icon: Icons.account_circle_outlined,
            label: acc.name,
            selected: acc.id == activeId,
          ),
        AppSheetOption<String>(
          value: 'action:add',
          icon: Icons.person_add_outlined,
          label: settings.t('account_add'),
          dividerBefore: accounts.isNotEmpty,
        ),
      ],
    );
    if (selected == null || !mounted || !session.hasBoot) return;
    if (selected == 'action:add') {
      final newAcc = manager.addOrUpdateAccount(
        null,
        name: settings.t('account_default_name', {'n': '${accounts.length + 1}'}),
      );
      await session.switchAccount(newAcc.id);
    } else if (selected.startsWith('account:')) {
      final id = selected.substring('account:'.length);
      if (id != activeId) {
        await session.switchAccount(id);
      }
    }
  }

  Future<void> _confirmLogout(
    Map<String, String> s,
    SessionProvider session,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(s['logout_confirm']!),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s['action_cancel']!),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s['settings_logout']!),
          ),
        ],
      ),
    );
    if (ok == true) {
      await session.signOutTelegram();
      if (mounted && widget.showAppBar && Navigator.of(context).canPop()) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    }
  }

  String? _activeAccountName(SessionProvider session) {
    if (!session.hasBoot) return null;
    final manager = session.boot.accountManager;
    final activeId = manager.activeAccountId;
    for (final acc in manager.accounts) {
      if (acc.id == activeId) return acc.name;
    }
    return null;
  }

  Future<void> _openReleasesPage() async {
    final uri = teleVaultGitHubReleasesPageUri;
    if (!isTrustedGitHubReleaseUri(uri, allowCdn: false)) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Future<void> _checkForUpdates(
    BuildContext context,
    AppUpdateProvider updater,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(s['update_checking']!),
      ),
    );
    try {
      final result = await updater.checkForUpdatesNow();
      if (!context.mounted) return;
      messenger?.hideCurrentSnackBar();
      if (!result.hasUpdate) {
        messenger?.showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(
              settings.t('update_up_to_date', {'version': result.currentVersion}),
            ),
          ),
        );
        return;
      }
      if (updater.modalOpen) return;
      updater.setModalOpen(true);
      try {
        await showAppUpdateModal(
          context: context,
          result: result,
          labels: s,
          isVietnamese: settings.locale.name == 'vi',
          onSkipVersion: updater.skipUpdateVersion,
          onRemindLater: updater.acknowledgeUpdateAnnouncement,
        );
      } finally {
        updater.setModalOpen(false);
      }
    } on AppUpdateException catch (e) {
      if (!context.mounted) return;
      messenger?.hideCurrentSnackBar();
      final msg = switch (e.code) {
        'rate_limited' => s['update_rate_limited']!,
        'no_releases' => s['update_no_releases']!,
        _ => s['update_error']!,
      };
      messenger?.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(msg),
          action: SnackBarAction(
            label: s['update_open_releases']!,
            onPressed: _openReleasesPage,
          ),
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(s['update_error']!),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionProvider>();
    final settings = context.watch<AppSettingsProvider>();
    final updater = context.watch<AppUpdateProvider?>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final activePreset = CrawlerTheme.findPreset(settings.themePreset);
    final swatches =
        isDark ? activePreset.darkSwatches : activePreset.lightSwatches;
    final pagePad = AppBreakpoints.pagePadding(context);
    final maxConcurrent = session.queue.maxConcurrent.clamp(1, 20);
    final activeAccountName = _activeAccountName(session);
    final visibleTabs =
        AppTabSettings.normalizeVisibleTabIds(settings.visibleTabIds);
    final hiddenTabs = AppTabSettings.allTabIds
        .where((id) => !visibleTabs.contains(id))
        .toList();
    final keyService = _resolveKeyService();
    final tvencUnlocked = _tvencUnlocked ?? false;

    final listView = ListView(
      padding: pagePad.copyWith(bottom: pagePad.bottom + 24),
      children: [

              // 1. Appearance section
              AppSurfaceCard(
                headerKey:
                    const ValueKey<String>('settings_section_header_appearance'),
                icon: Icons.palette_outlined,
                title: s['settings_section_appearance']!,
                expanded: _isSectionExpanded('appearance'),
                onHeaderTap: () => _toggleSection('appearance'),
                padding: const EdgeInsets.all(12),
                child: _SettingsGroupBox(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            s['settings_language']!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          SegmentedButton<AppLocale>(
                            segments: [
                              ButtonSegment(
                                value: AppLocale.vi,
                                label: Text(
                                  s['lang_vi']!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              ButtonSegment(
                                value: AppLocale.en,
                                label: Text(
                                  s['lang_en']!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            selected: {settings.locale},
                            showSelectedIcon: false,
                            onSelectionChanged: (v) =>
                                settings.setLocale(v.first),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            s['settings_theme']!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final showSegmentIcons = constraints.maxWidth >= 340;
                              return SegmentedButton<AppThemePreference>(
                                segments: [
                                  ButtonSegment(
                                    value: AppThemePreference.system,
                                    icon: showSegmentIcons
                                        ? const Icon(
                                            Icons.brightness_auto_outlined,
                                            size: 16,
                                          )
                                        : null,
                                    label: Text(
                                      s['settings_theme_system']!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  ButtonSegment(
                                    value: AppThemePreference.light,
                                    icon: showSegmentIcons
                                        ? const Icon(
                                            Icons.light_mode_outlined,
                                            size: 16,
                                          )
                                        : null,
                                    label: Text(
                                      s['settings_theme_light']!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  ButtonSegment(
                                    value: AppThemePreference.dark,
                                    icon: showSegmentIcons
                                        ? const Icon(
                                            Icons.dark_mode_outlined,
                                            size: 16,
                                          )
                                        : null,
                                    label: Text(
                                      s['settings_theme_dark']!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                                selected: {settings.themePreference},
                                showSelectedIcon: false,
                                onSelectionChanged: (v) =>
                                    settings.setThemePreference(v.first),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    InkWell(
                      key: const ValueKey<String>('settings_palette_toggle'),
                      onTap: () => setState(
                        () => _paletteExpanded = !_paletteExpanded,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final narrow = constraints.maxWidth < 340;
                            final previewScheme = isDark
                                ? activePreset.darkScheme
                                : activePreset.lightScheme;
                            final swatchDots = Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var i = 0; i < swatches.length; i++)
                                  Padding(
                                    padding: EdgeInsets.only(
                                      left: i == 0 ? 0 : 3,
                                    ),
                                    child: SizedBox.square(
                                      dimension: 11,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: swatches[i],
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
                            );
                            final countBadge = AppStatusBadge(
                              label: settings.t('settings_theme_preset_count', {
                                'count': '${CrawlerTheme.presets.length}',
                              }),
                            );
                            final titleCol = Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s['settings_theme_preset']!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  s[activePreset.nameKey] ?? activePreset.id,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            );
                            final chevron = Icon(
                              _paletteExpanded
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              size: 20,
                              color: cs.onSurfaceVariant,
                            );

                            if (narrow) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(child: titleCol),
                                      const SizedBox(width: 8),
                                      chevron,
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [swatchDots, countBadge],
                                  ),
                                ],
                              );
                            }

                            return Row(
                              children: [
                                Expanded(child: titleCol),
                                const SizedBox(width: 8),
                                swatchDots,
                                const SizedBox(width: 8),
                                countBadge,
                                const SizedBox(width: 4),
                                chevron,
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                    if (_paletteExpanded)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              s['settings_theme_preset_hint']!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                            const SizedBox(height: 12),
                            ThemeCardPicker(
                              selectedThemeId: settings.themePreset,
                              localizedStrings: s,
                              onThemeSelected: settings.setThemePreset,
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 1b. Bottom tabs customization (Crawler Mobile style)
              AppSurfaceCard(
                headerKey: const ValueKey<String>('settings_section_header_tabs'),
                icon: Icons.tab_outlined,
                title: s['settings_tabs_title']!,
                expanded: _isSectionExpanded('tabs'),
                onHeaderTap: () => _toggleSection('tabs'),
                padding: const EdgeInsets.all(12),
                child: _SettingsGroupBox(
                  children: [
                    InkWell(
                      key: const ValueKey<String>('settings_tabs_expand_tile'),
                      onTap: () =>
                          setState(() => _tabsExpanded = !_tabsExpanded),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                settings.t(
                                  'settings_tabs_collapsed_subtitle',
                                  {
                                    'visible': '${visibleTabs.length}',
                                    'total': '${AppTabSettings.allTabIds.length}',
                                  },
                                ),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            AppStatusBadge(
                              label:
                                  '${visibleTabs.length}/${AppTabSettings.allTabIds.length}',
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              _tabsExpanded
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              size: 20,
                              color: cs.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_tabsExpanded)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              s['settings_tabs_hint']!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Align(
                              alignment: Alignment.centerRight,
                              child: FilledButton.tonalIcon(
                                key: const ValueKey<String>(
                                  'settings_tabs_reset_btn',
                                ),
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 34),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 4,
                                  ),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  visualDensity: VisualDensity.compact,
                                ),
                                icon: const Icon(
                                  Icons.restart_alt_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  s['settings_tabs_reset_order']!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onPressed: () => settings.setVisibleTabIds(
                                  AppTabSettings.sortTabIdsByDefaultOrder(
                                    visibleTabs,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            _SettingsGroupBox(
                              children: [
                                ReorderableListView(
                                  shrinkWrap: true,
                                  physics: const NeverScrollableScrollPhysics(),
                                  buildDefaultDragHandles: false,
                                  onReorder: (int oldIndex, int newIndex) {
                                    final next =
                                        visibleTabs.toList(growable: true);
                                    if (oldIndex < newIndex) newIndex -= 1;
                                    final id = next.removeAt(oldIndex);
                                    next.insert(newIndex, id);
                                    settings.setVisibleTabIds(next);
                                  },
                                  children: [
                                    for (var i = 0;
                                        i < visibleTabs.length;
                                        i++)
                                      DecoratedBox(
                                        key: ValueKey<String>(
                                          'visible-tab-${visibleTabs[i]}',
                                        ),
                                        decoration: i < visibleTabs.length - 1
                                            ? BoxDecoration(
                                                border: Border(
                                                  bottom: BorderSide(
                                                    color: cs.outlineVariant
                                                        .withValues(
                                                      alpha: 0.25,
                                                    ),
                                                  ),
                                                ),
                                              )
                                            : const BoxDecoration(),
                                        child: SwitchListTile(
                                          secondary:
                                              ReorderableDragStartListener(
                                            index: i,
                                            child: const Icon(
                                              Icons.drag_handle_rounded,
                                              size: 18,
                                            ),
                                          ),
                                          title: Row(
                                            children: [
                                              Icon(
                                                _tabIcon(visibleTabs[i]),
                                                size: 18,
                                                color: cs.primary,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  AppTabSettings
                                                      .resolveTabLabel(
                                                    visibleTabs[i],
                                                    s,
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                          value: true,
                                          onChanged: visibleTabs.length <= 2
                                              ? null
                                              : (_) => _hideBottomTab(
                                                    context,
                                                    settings,
                                                    visibleTabs[i],
                                                  ),
                                        ),
                                      ),
                                  ],
                                ),
                                for (final id in hiddenTabs)
                                  SwitchListTile(
                                    key: ValueKey<String>('hidden-tab-$id'),
                                    secondary: Icon(
                                      Icons.visibility_off_outlined,
                                      size: 18,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    title: Text(
                                      AppTabSettings.resolveTabLabel(id, s),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(s['settings_tab_hidden']!),
                                    value: false,
                                    onChanged: (_) => settings.setVisibleTabIds(
                                      <String>[...visibleTabs, id],
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 2. Storage & Transfers section
              AppSurfaceCard(
                headerKey:
                    const ValueKey<String>('settings_section_header_storage'),
                icon: Icons.storage_outlined,
                title: s['settings_section_storage']!,
                expanded: _isSectionExpanded('storage'),
                onHeaderTap: () => _toggleSection('storage'),
                padding: const EdgeInsets.all(12),
                child: _SettingsGroupBox(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s['settings_auto_resume']!,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  s['settings_auto_resume_hint']!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Switch(
                            value: settings.autoResumeTransfers,
                            onChanged: settings.setAutoResumeTransfers,
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s['video_pro_background_playback']!,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  s['video_pro_background_playback_subtitle']!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Switch(
                            key: const ValueKey<String>(
                              'settings_video_bg_playback_switch',
                            ),
                            value: _videoBackgroundPlayback,
                            onChanged: (v) =>
                                _setVideoBackgroundPlayback(session, v),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s['video_pro_loop_video']!,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  s['video_pro_loop_video_subtitle']!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Switch(
                            key: const ValueKey<String>(
                              'settings_video_loop_switch',
                            ),
                            value: _videoLoop,
                            onChanged: (v) => _setVideoLoop(session, v),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s['video_pro_auto_play_next']!,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  s['video_pro_auto_play_next_subtitle']!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Switch(
                            key: const ValueKey<String>(
                              'settings_video_auto_play_next_switch',
                            ),
                            value: _videoAutoPlayNext,
                            onChanged: (v) =>
                                _setVideoAutoPlayNext(session, v),
                          ),
                        ],
                      ),
                    ),
                    InkWell(
                      key: const ValueKey<String>('settings_max_concurrent_row'),
                      onTap: () => _pickMaxConcurrent(session, s),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                s['settings_transfers']!,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            AppStatusBadge(label: '$maxConcurrent'),
                            const SizedBox(width: 6),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                              color: cs.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      key: const ValueKey<String>('settings_cache_limit_row'),
                      onTap: () => _pickCacheLimit(session, s),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                s['settings_cache']!,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            AppStatusBadge(label: '$_cacheLimitGb GB'),
                            const SizedBox(width: 6),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                              color: cs.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s['settings_save_as']!,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 8),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: SizedBox(
                              width: double.infinity,
                              child: Padding(
                                padding: const EdgeInsets.all(10),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.folder_outlined,
                                      size: 17,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _saveAsDir ?? s['settings_save_as_empty']!,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: () => _pickSaveAsDir(session, s),
                                icon: const Icon(
                                  Icons.folder_open_outlined,
                                  size: 18,
                                ),
                                label: Text(s['settings_save_as_choose']!),
                              ),
                              if (_saveAsDir != null)
                                TextButton.icon(
                                  onPressed: () => _clearSaveAsDir(session),
                                  icon: const Icon(Icons.clear, size: 18),
                                  label: Text(s['settings_save_as_clear']!),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 2a. Upload Bot Pool section
              _buildBotPoolCard(context, session, settings),
              const SizedBox(height: 14),

              // 2b. Encrypted Video Security (TVENC1) section
              if (keyService != null) ...[
                AppSurfaceCard(
                  headerKey:
                      const ValueKey<String>('settings_section_header_encryption'),
                  icon: Icons.enhanced_encryption_outlined,
                  title: s['tvenc_settings_title']!,
                  expanded: _isSectionExpanded('encryption'),
                  onHeaderTap: () => _toggleSection('encryption'),
                  padding: const EdgeInsets.all(12),
                  child: _SettingsGroupBox(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    tvencUnlocked
                                        ? settings.t(
                                            'tvenc_settings_status_unlocked',
                                            {
                                              'policy': tvencAutoLockPolicyLabel(
                                                _tvencPolicy,
                                                s,
                                              ),
                                            },
                                          )
                                        : s['tvenc_settings_status_locked']!,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                AppStatusBadge(
                                  label: tvencUnlocked
                                      ? s['tvenc_settings_badge_unlocked']!
                                      : s['tvenc_settings_badge_locked']!,
                                  backgroundColor: tvencUnlocked
                                      ? cs.primary.withValues(alpha: 0.14)
                                      : cs.surfaceContainerHighest,
                                  foregroundColor: tvencUnlocked
                                      ? cs.primary
                                      : cs.onSurfaceVariant,
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            if (Platform.isAndroid || Platform.isIOS || _biometricAvailable || _biometricEnabled)
                              SwitchListTile(
                                key: const ValueKey('tvenc-biometric-toggle'),
                                contentPadding: EdgeInsets.zero,
                                title: Text(s['tvenc_bio_title']!),
                                subtitle: Text([
                                  s[_biometricAvailable || _biometricEnabled
                                      ? 'tvenc_bio_hint' : 'tvenc_bio_unavailable']!,
                                  if (_tvencPolicy.persistsInKeychain && _biometricAvailable)
                                    s['tvenc_bio_policy']!,
                                ].join(' ')),
                                value: _biometricEnabled,
                                onChanged: _biometricBusy || (!_biometricAvailable && !_biometricEnabled)
                                    ? null : (value) => _toggleBiometrics(keyService, value),
                              ),
                            Text(
                              s['tvenc_autolock_label']!,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: cs.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: cs.outlineVariant.withValues(
                                    alpha: 0.55,
                                  ),
                                ),
                              ),
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<TvencAutoLockPolicy>(
                                  key: const ValueKey(
                                    'settings_tvenc_autolock_dropdown',
                                  ),
                                  value: _tvencPolicy,
                                  isExpanded: true,
                                  borderRadius: BorderRadius.circular(12),
                                  items: [
                                    for (final p in TvencAutoLockPolicy.values.where(
                                      (p) => !_biometricEnabled || !p.persistsInKeychain,
                                    ))
                                      DropdownMenuItem(
                                        value: p,
                                        child: Text(
                                          tvencAutoLockPolicyLabel(p, s),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                      ),
                                  ],
                                  onChanged: _biometricBusy ? null : (next) {
                                    if (next != null) {
                                      unawaited(
                                        _changeTvencPolicy(keyService, next),
                                      );
                                    }
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _tvencPolicy.persistsInKeychain
                                  ? s['tvenc_autolock_hint_keychain']!
                                  : s['tvenc_autolock_hint_ram']!,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.tonalIcon(
                              key: const ValueKey<String>(
                                'settings_tvenc_configure_btn',
                              ),
                              onPressed: () => _configureTvencPassphrase(
                                keyService,
                                session,
                                s,
                              ),
                              icon: const Icon(
                                Icons.key_outlined,
                                size: 18,
                              ),
                              label: Text(
                                s['tvenc_settings_configure_btn']!,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],

              // Always-visible top-level Android TV card (never hidden in a collapsed section)
              AppSurfaceCard(
                key: const ValueKey<String>('settings_tv_devices_card'),
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: ListTile(
                  leading: const AppIconBadge(
                    icon: Icons.tv_rounded,
                    size: 38,
                    iconSize: 20,
                  ),
                  title: Text(
                    s['settings_tv_devices']!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    s['settings_tv_devices_hint']!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: cs.onSurfaceVariant,
                    size: 20,
                  ),
                  onTap: () {
                    SharedVaultProvider? sharedVault;
                    try {
                      sharedVault = context.read<SharedVaultProvider?>();
                    } catch (_) {
                      sharedVault = null;
                    }
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => TvDevicesScreen(
                          sharedVaultProvider: sharedVault,
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 14),

              // 3. Account section
              AppSurfaceCard(
                headerKey:
                    const ValueKey<String>('settings_section_header_account'),
                icon: Icons.manage_accounts_outlined,
                title: s['settings_section_account']!,
                expanded: _isSectionExpanded('account'),
                onHeaderTap: () => _toggleSection('account'),
                padding: const EdgeInsets.all(12),
                child: _SettingsGroupBox(
                  children: [
                    if (session.hasBoot)
                      ListTile(
                        leading: const AppIconBadge(
                          icon: Icons.switch_account_outlined,
                          size: 34,
                          iconSize: 18,
                        ),
                        title: Text(
                          activeAccountName ?? s['account_switch']!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: activeAccountName != null
                            ? Text(
                                s['account_switch']!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.primary,
                                ),
                              )
                            : null,
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: cs.onSurfaceVariant,
                          size: 20,
                        ),
                        onTap: () => _pickAccount(session, settings),
                      ),
                    ListTile(
                      leading: AppIconBadge(
                        icon: Icons.logout_rounded,
                        size: 34,
                        iconSize: 18,
                        backgroundColor: cs.error.withValues(alpha: 0.12),
                        foregroundColor: cs.error,
                      ),
                      title: Text(
                        s['settings_logout']!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: cs.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        s['settings_logout_hint']!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      trailing: Icon(
                        Icons.chevron_right_rounded,
                        color: cs.onSurfaceVariant,
                        size: 20,
                      ),
                      onTap: () => _confirmLogout(s, session),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 4. Updates & Open Source section
              AppSurfaceCard(
                headerKey:
                    const ValueKey<String>('settings_section_header_updates'),
                icon: Icons.system_update_alt_rounded,
                title: s['update_section_title']!,
                expanded: _isSectionExpanded('updates'),
                onHeaderTap: () => _toggleSection('updates'),
                padding: const EdgeInsets.all(12),
                child: _SettingsGroupBox(
                  children: [
                    if (updater != null) ...[
                      SwitchListTile(
                        secondary: const AppIconBadge(
                          icon: Icons.autorenew_rounded,
                          size: 34,
                          iconSize: 18,
                        ),
                        title: Text(
                          s['update_auto_check_title']!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          s['update_auto_check_subtitle']!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        value: updater.autoCheckUpdates,
                        onChanged: updater.setAutoCheckUpdates,
                      ),
                      ListTile(
                        leading: const AppIconBadge(
                          icon: Icons.system_update_alt_rounded,
                          size: 34,
                          iconSize: 18,
                        ),
                        title: Text(
                          s['update_check_tile']!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          s['update_check_subtitle']!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        trailing: updater.checking
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : updater.updateAvailable &&
                                    updater.remoteVersion != null
                                ? AppStatusBadge(
                                    label: settings.t(
                                      'update_available_badge',
                                      {'version': updater.remoteVersion!},
                                    ),
                                    backgroundColor:
                                        cs.primary.withValues(alpha: 0.14),
                                    foregroundColor: cs.primary,
                                  )
                                : updater.appVersion.isNotEmpty
                                    ? AppStatusBadge(
                                        label: 'v${updater.appVersion}',
                                        backgroundColor:
                                            cs.surfaceContainerHighest,
                                        foregroundColor: cs.onSurfaceVariant,
                                      )
                                    : Icon(
                                        Icons.chevron_right_rounded,
                                        color: cs.onSurfaceVariant,
                                        size: 20,
                                      ),
                        onTap: updater.checking
                            ? null
                            : () => _checkForUpdates(context, updater, settings),
                      ),
                    ],
                    ListTile(
                      leading: const AppIconBadge(
                        icon: Icons.code_rounded,
                        size: 34,
                        iconSize: 18,
                      ),
                      title: Text(
                        s['update_open_source_title']!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        s['update_open_source_subtitle']!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      trailing: Icon(
                        Icons.open_in_new_rounded,
                        color: cs.onSurfaceVariant,
                        size: 18,
                      ),
                      onTap: _openReleasesPage,
                    ),
                  ],
                ),
              ),
            ],
    );

    if (widget.showAppBar) {
      return Scaffold(
        backgroundColor: cs.surface,
        appBar: AppBar(title: Text(s['settings_title']!)),
        body: listView,
      );
    }

    if (!widget.showHeader) {
      return listView;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSectionHeader(
          icon: Icons.settings_rounded,
          title: s['settings_title']!,
        ),
        Expanded(child: listView),
      ],
    );
  }
}

final class _SettingsGroupBox extends StatelessWidget {
  const _SettingsGroupBox({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(AppUiTokens.controlRadius),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                color: cs.outlineVariant.withValues(alpha: 0.25),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _AddBotDialog extends StatefulWidget {
  final SessionProvider session;
  final AppSettingsProvider settings;

  const _AddBotDialog({
    required this.session,
    required this.settings,
  });

  @override
  State<_AddBotDialog> createState() => _AddBotDialogState();
}

class _AddBotDialogState extends State<_AddBotDialog> {
  final _tokenCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  String? _errorText;
  bool _submitting = false;

  @override
  void dispose() {
    _tokenCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final s = widget.settings.labels;
    final token = _tokenCtrl.text.trim();
    if (!isValidBotToken(token)) {
      setState(() => _errorText = s['upload_boost_token_invalid']!);
      return;
    }
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      await widget.session.addUploadBot(
        token: token,
        name: _nameCtrl.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } on StateError {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = s['upload_boost_token_duplicate']!;
        });
      }
    } on FormatException {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = s['upload_boost_token_invalid']!;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = e.toString().replaceAll(token, '***');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings.labels;
    return AlertDialog(
      title: Text(s['upload_boost_dialog_title']!),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s['upload_boost_dialog_hint']!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _tokenCtrl,
              decoration: InputDecoration(
                labelText: s['upload_boost_token_label']!,
                hintText: s['upload_boost_token_hint']!,
                errorText: _errorText,
              ),
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              enabled: !_submitting,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _nameCtrl,
              decoration: InputDecoration(
                labelText: s['upload_boost_name_label']!,
              ),
              enabled: !_submitting,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: Text(s['action_cancel']!),
        ),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child: Text(s['upload_boost_add_bot']!),
        ),
      ],
    );
  }
}
