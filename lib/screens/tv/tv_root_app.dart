import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../widgets/tv/tv_focusable_card.dart';
import 'tv_pairing_screen.dart';
import 'tv_shell_screen.dart';

/// Root `MaterialApp` exclusively for Android TV mode.
///
/// Never mounts mobile `SessionProvider`, `TeleVaultApp`, or `HomeShell`.
class TvRootApp extends StatefulWidget {
  const TvRootApp({super.key});

  @override
  State<TvRootApp> createState() => _TvRootAppState();
}

class _TvRootAppState extends State<TvRootApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final session = context.read<TvSessionProvider>();
    if (state == AppLifecycleState.resumed) {
      session.onAppLifecycleState(true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      session.onAppLifecycleState(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final tv = context.watch<TvSessionProvider>();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: settings.t('app_name'),
      themeMode: tv.themeMode,
      theme: ThemeData(
        brightness: Brightness.light,
        scaffoldBackgroundColor: TvPalette.light.canvas,
        colorScheme: ColorScheme.light(
          surface: TvPalette.light.surface,
          primary: TvPalette.light.accent,
          onPrimary: Colors.white,
          error: TvPalette.light.danger,
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: TvPalette.dark.canvas,
        colorScheme: ColorScheme.dark(
          surface: TvPalette.dark.surface,
          primary: TvPalette.dark.accent,
          onPrimary: Colors.white,
          error: TvPalette.dark.danger,
        ),
        useMaterial3: true,
      ),
      home: PopScope(
        canPop: false,
        child: Consumer<TvSessionProvider>(
          builder: (context, tv, _) => switch (tv.phase) {
            TvSessionPhase.booting => const _TvStatusScreen(
                title: 'TeleVault TV',
                subtitle: 'Đang khởi động...',
              ),
            TvSessionPhase.unpaired || TvSessionPhase.pairing =>
              const TvPairingScreen(),
            TvSessionPhase.syncing => _TvSyncingScreen(
                title: tv.syncStageMessage.isNotEmpty
                    ? tv.syncStageMessage
                    : 'Đang đồng bộ danh sách Vault...',
                scannedCount: tv.scannedCount,
              ),
            TvSessionPhase.error => _TvStatusScreen(
                title: 'TeleVault TV',
                subtitle: tv.errorMessage ?? 'Đã xảy ra lỗi khởi động.',
                actionLabel: 'Thử lại',
                onAction: tv.start,
              ),
            TvSessionPhase.ready => const TvShellScreen(),
          },
        ),
      ),
    );
  }
}

class _TvSyncingScreen extends StatefulWidget {
  const _TvSyncingScreen({
    required this.title,
    required this.scannedCount,
  });

  final String title;
  final int scannedCount;

  @override
  State<_TvSyncingScreen> createState() => _TvSyncingScreenState();
}

class _TvSyncingScreenState extends State<_TvSyncingScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(_setWakelock(true));
  }

  @override
  void dispose() {
    unawaited(_setWakelock(false));
    super.dispose();
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final palette = TvPalette.of(context);
    final subtitle = widget.scannedCount > 0
        ? '${widget.scannedCount} mục đã quét'
        : 'Đang tải thông tin từ Telegram...';
    return Scaffold(
      backgroundColor: palette.canvas,
      body: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 540),
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: palette.surfaceElevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_sync_outlined,
                size: 48,
                color: palette.accent,
              ),
              const SizedBox(height: 16),
              Text(
                widget.title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: palette.accent,
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: 280,
                child: LinearProgressIndicator(
                  color: palette.accent,
                  backgroundColor: palette.pillBg,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Lần đầu mở kho lớn có thể mất vài phút. Các lần mở sau sẽ rất nhanh. Vui lòng giữ TV mở.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: palette.textMuted,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TvStatusScreen extends StatelessWidget {
  const _TvStatusScreen({
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final palette = TvPalette.of(context);
    return Scaffold(
      backgroundColor: palette.canvas,
      body: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 480),
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: palette.surfaceElevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.tv_rounded, size: 48, color: palette.accent),
              const SizedBox(height: 16),
              Text(
                title,
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, color: palette.textMuted),
              ),
              const SizedBox(height: 20),
              if (actionLabel != null && onAction != null)
                TvFocusableCard(
                  autofocus: true,
                  onPressed: onAction,
                  backgroundColor: palette.ctaBg,
                  borderRadius: BorderRadius.circular(10),
                  padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                  child: Text(
                    actionLabel!,
                    style: TextStyle(
                      color: palette.ctaText,
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                )
              else
                SizedBox(
                  width: 240,
                  child: LinearProgressIndicator(
                    color: palette.accent,
                    backgroundColor: palette.pillBg,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
