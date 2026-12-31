import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../providers/app_settings_provider.dart';
import '../providers/session_provider.dart';
import '../providers/vault_provider.dart';

/// Prompts the user to confirm and runs a full Telegram channel history rescan,
/// showing live progress with cancel support.
Future<void> showVaultRescanDialog(
  BuildContext context,
  VaultProvider vp,
) async {
  final settings = context.read<AppSettingsProvider>();
  final s = settings.labels;
  final confirm = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(s['rescan_vault'] ?? 'Rescan Vault'),
      content: Text(
        s['rescan_vault_confirm'] ??
            'Rescan entire Telegram history to update the file catalog?',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(s['action_cancel'] ?? 'Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(s['action_ok'] ?? 'OK'),
        ),
      ],
    ),
  );
  if (confirm != true || !context.mounted) return;
  final session = context.read<SessionProvider>();
  final chatId = session.vault?.chatId;
  final channel = session.channel;
  if (chatId == null || channel == null) return;

  final progress = ValueNotifier<int>(0);
  var cancelled = false;
  var closeRequested = false;
  var popped = false;
  BuildContext? dialogCtx;

  void popDialogIfMounted([BuildContext? ctxOverride]) {
    closeRequested = true;
    if (popped) return;
    final ctx = ctxOverride ?? dialogCtx;
    if (ctx != null && ctx.mounted) {
      popped = true;
      dialogCtx = null;
      Navigator.of(ctx).pop();
    }
  }

  final dialogFuture = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      dialogCtx = ctx;
      if (closeRequested) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          popDialogIfMounted(ctx);
        });
        return const SizedBox.shrink();
      }
      return ValueListenableBuilder<int>(
        valueListenable: progress,
        builder: (_, count, __) => AlertDialog(
          title: Text(s['rescan_vault'] ?? 'Rescan Vault'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
              Text(settings.t('rescan_progress', {'count': '$count'})),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                cancelled = true;
                popDialogIfMounted(ctx);
              },
              child: Text(s['rescan_cancel'] ?? 'Cancel'),
            ),
          ],
        ),
      );
    },
  );
  dialogFuture.whenComplete(() {
    popped = true;
    dialogCtx = null;
    progress.dispose();
  });

  Future<void> setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  await setWakelock(true);
  try {
    final scanned = await channel.scanHistory(
      chatId,
      forceFull: true,
      onProgress: (n) {
        if (!closeRequested && !popped) progress.value = n;
      },
      isCancelled: () => cancelled,
    );
    if (context.mounted) {
      await vp.refresh();
    }
    popDialogIfMounted();
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          cancelled
              ? settings.t('rescan_cancelled')
              : settings.t('rescan_done', {'count': '$scanned'}),
        ),
      ),
    );
  } catch (e) {
    popDialogIfMounted();
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(settings.t('action_failed', {'error': '$e'}))),
      );
    }
  } finally {
    if (!session.queue.hasActiveTasks) {
      unawaited(setWakelock(false));
    }
    popDialogIfMounted();
  }
}
