import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'providers/app_settings_provider.dart';
import 'providers/app_update_provider.dart';
import 'providers/session_provider.dart';
import 'screens/auth_screen.dart';
import 'screens/home_shell.dart';
import 'screens/telegram_api_setup_screen.dart';
import 'settings/app_settings.dart';
import 'services/macos_window_theme.dart';
import 'theme/crawler_theme.dart';
import 'widgets/app_ui_components.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettingsProvider();
  final updater = AppUpdateProvider();
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: updater),
        ChangeNotifierProvider(
          create: (_) => SessionProvider(
            onSettingsReady: (db) {
              settings.attachDb(db);
              updater.attachDb(db);
            },
          )..start(),
        ),
      ],
      child: const TeleVaultApp(),
    ),
  );
}

class TeleVaultApp extends StatefulWidget {
  const TeleVaultApp({super.key});

  @override
  State<TeleVaultApp> createState() => _TeleVaultAppState();
}

class _TeleVaultAppState extends State<TeleVaultApp> {
  Brightness? _lastSyncedBrightness;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    return MaterialApp(
      title: settings.t('app_name'),
      theme: CrawlerTheme.light(preset: settings.themePreset),
      darkTheme: CrawlerTheme.dark(preset: settings.themePreset),
      themeMode: settings.themePreference.themeMode,
      builder: (context, child) {
        final brightness = Theme.of(context).brightness;
        if (_lastSyncedBrightness != brightness) {
          _lastSyncedBrightness = brightness;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            MacosWindowTheme.sync(brightness);
          });
        }
        return child ?? const SizedBox.shrink();
      },
      home: Consumer<SessionProvider>(
        builder: (context, s, _) => switch (s.phase) {
          SessionPhase.booting || SessionPhase.telegramBooting =>
            _StatusCardScaffold(
              icon: Icons.inventory_2_outlined,
              title: settings.t('app_name'),
              subtitle: settings.t('boot_loading_hint'),
              showSpinner: true,
            ),
          SessionPhase.telegramApiSetup => const TelegramApiSetupScreen(),
          SessionPhase.auth when s.bootError != null => BootErrorCardScaffold(
              title: settings.t('boot_error_title'),
              error: s.bootError!,
              hint: settings.t(
                s.bootErrorIsEncryptionKey
                    ? 'tdlib_encryption_key_hint'
                    : 'tdlib_error_hint',
              ),
              isEncryptionKeyError: s.bootErrorIsEncryptionKey,
              retryLabel: settings.t('boot_retry'),
              resetLabel: settings.t(
                s.bootErrorIsEncryptionKey
                    ? 'boot_reset_session_retry'
                    : 'boot_reset_session',
              ),
              onRetry: s.retryStart,
              onResetSession: s.resetLocalTdSessionAndRetry,
            ),
          SessionPhase.auth => AuthScreen(
              state: s.authState,
              errorText: s.syncError ?? s.authError,
              noticeText: s.authNoticeKey != null
                  ? settings.t(s.authNoticeKey!)
                  : null,
              onPhone: s.submitPhone,
              onCode: s.submitCode,
              onPassword: s.submitPassword,
            ),
          SessionPhase.syncing => _StatusCardScaffold(
              icon: Icons.cloud_sync_outlined,
              title: settings.t('syncing'),
              subtitle: '${s.scannedCount} ${settings.t('sync_items')}',
              showSpinner: true,
            ),
          SessionPhase.ready => const HomeShell(),
        },
      ),
    );
  }
}

final class _StatusCardScaffold extends StatelessWidget {
  const _StatusCardScaffold({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.showSpinner = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool showSpinner;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: AppSurfaceCard(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIconBadge(
                      icon: icon,
                      size: 56,
                      iconSize: 28,
                      radius: 16,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      subtitle,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    if (showSpinner) ...[
                      const SizedBox(height: 18),
                      const LinearProgressIndicator(),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class BootErrorCardScaffold extends StatefulWidget {
  const BootErrorCardScaffold({
    super.key,
    required this.title,
    required this.error,
    required this.hint,
    required this.isEncryptionKeyError,
    required this.retryLabel,
    required this.resetLabel,
    required this.onRetry,
    required this.onResetSession,
  });

  final String title;
  final String error;
  final String hint;
  final bool isEncryptionKeyError;
  final String retryLabel;
  final String resetLabel;
  final Future<void> Function() onRetry;
  final Future<void> Function() onResetSession;

  @override
  State<BootErrorCardScaffold> createState() => _BootErrorCardScaffoldState();
}

final class _BootErrorCardScaffoldState extends State<BootErrorCardScaffold> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final primaryAction = widget.isEncryptionKeyError
        ? FilledButton.icon(
            onPressed: _busy ? null : () => _run(widget.onResetSession),
            icon: const Icon(Icons.restart_alt_rounded, size: 18),
            label: Text(widget.resetLabel),
          )
        : FilledButton.icon(
            onPressed: _busy ? null : () => _run(widget.onRetry),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(widget.retryLabel),
          );

    final secondaryAction = widget.isEncryptionKeyError
        ? OutlinedButton.icon(
            onPressed: _busy ? null : () => _run(widget.onRetry),
            icon: const Icon(Icons.replay_rounded, size: 18),
            label: Text(widget.retryLabel),
          )
        : OutlinedButton.icon(
            onPressed: _busy ? null : () => _run(widget.onResetSession),
            icon: const Icon(Icons.restart_alt_rounded, size: 18),
            label: Text(widget.resetLabel),
          );

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: AppSurfaceCard(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: AppIconBadge(
                        icon: Icons.error_outline_rounded,
                        size: 56,
                        iconSize: 28,
                        radius: 16,
                        backgroundColor: cs.error.withValues(alpha: 0.12),
                        foregroundColor: cs.error,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      widget.title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: cs.error,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SelectableText(
                      widget.error,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      widget.hint,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 20),
                    primaryAction,
                    const SizedBox(height: 10),
                    secondaryAction,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
