import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../services/tv/tv_pin_lock_controller.dart';
import '../../widgets/tv/tv_focusable_card.dart';

/// D-pad navigable 4-digit PIN pad dialog for locked TV vaults.
///
/// Canceling preserves the previously active vault.
Future<bool> showTvPinPadDialog(
  BuildContext context, {
  required int targetChatId,
  required String vaultTitle,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _TvPinPadDialog(
      targetChatId: targetChatId,
      vaultTitle: vaultTitle,
    ),
  );
  return result == true;
}

class _TvPinPadDialog extends StatefulWidget {
  const _TvPinPadDialog({
    required this.targetChatId,
    required this.vaultTitle,
  });

  final int targetChatId;
  final String vaultTitle;

  @override
  State<_TvPinPadDialog> createState() => _TvPinPadDialogState();
}

class _TvPinPadDialogState extends State<_TvPinPadDialog> {
  String _pin = '';
  String? _statusMessage;
  bool _busy = false;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final tv = context.read<TvSessionProvider>();
      if (tv.pinLock.isLockedOut && mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  Future<void> _onDigit(String digit) async {
    if (_busy || _pin.length >= 4) return;
    setState(() {
      _pin += digit;
      _statusMessage = null;
    });
    if (_pin.length == 4) {
      await _verify();
    }
  }

  void _onBackspace() {
    if (_busy || _pin.isEmpty) return;
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _statusMessage = null;
    });
  }

  Future<void> _verify() async {
    final settings = context.read<AppSettingsProvider>();
    final tv = context.read<TvSessionProvider>();
    setState(() => _busy = true);
    final res = await tv.unlockAndOpenVault(widget.targetChatId, _pin);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _pin = '';
    });
    switch (res.status) {
      case TvPinVerifyStatus.unlocked:
        Navigator.of(context).pop(true);
      case TvPinVerifyStatus.wrongPin:
        setState(() {
          _statusMessage = settings
              .t('tv_pin_wrong')
              .replaceAll('{n}', '${res.remainingAttempts}');
        });
      case TvPinVerifyStatus.lockedOut:
        setState(() {
          _statusMessage = settings
              .t('tv_pin_locked_out')
              .replaceAll('{s}', '${res.lockoutRemaining.inSeconds.clamp(1, 300)}');
        });
      case TvPinVerifyStatus.noPinConfigured:
        setState(() {
          _statusMessage = settings.t('tv_pin_title');
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final tv = context.watch<TvSessionProvider>();
    final lockoutSec = tv.pinLock.remainingLockout.inSeconds;
    final statusText = lockoutSec > 0
        ? settings.t('tv_pin_locked_out').replaceAll('{s}', '$lockoutSec')
        : _statusMessage;

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.escape ||
                event.logicalKey == LogicalKeyboardKey.goBack)) {
          Navigator.of(context).pop(false);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Dialog(
        backgroundColor: TvThemeColors.surfaceElevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.lock_rounded,
                  color: TvThemeColors.primaryCta,
                  size: 32,
                ),
                const SizedBox(height: 8),
                Text(
                  settings.t('tv_pin_title'),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.vaultTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    color: TvThemeColors.textMuted,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(4, (i) {
                    final filled = i < _pin.length;
                    return Container(
                      margin: const EdgeInsets.symmetric(horizontal: 10),
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: filled
                            ? TvThemeColors.primaryCta
                            : Colors.transparent,
                        border: Border.all(
                          color: filled
                              ? TvThemeColors.primaryCta
                              : TvThemeColors.textMuted,
                          width: 2,
                        ),
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 22,
                  child: statusText == null
                      ? null
                      : Text(
                          statusText,
                          style: const TextStyle(
                            color: TvThemeColors.danger,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
                const SizedBox(height: 12),
                for (final row in const [
                  ['1', '2', '3'],
                  ['4', '5', '6'],
                  ['7', '8', '9'],
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (final d in row)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: _keyButton(
                              label: d,
                              autofocus: d == '1',
                              onPressed: () => unawaited(_onDigit(d)),
                            ),
                          ),
                      ],
                    ),
                  ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: _keyButton(
                        label: settings.t('tv_pin_cancel'),
                        small: true,
                        onPressed: () => Navigator.of(context).pop(false),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: _keyButton(
                        label: '0',
                        onPressed: () => unawaited(_onDigit('0')),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: _keyButton(
                        label: settings.t('tv_pin_backspace'),
                        small: true,
                        onPressed: _onBackspace,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _keyButton({
    required String label,
    required VoidCallback onPressed,
    bool autofocus = false,
    bool small = false,
  }) =>
      TvFocusableCard(
        autofocus: autofocus,
        onPressed: onPressed,
        backgroundColor: TvThemeColors.surface,
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: 82,
          height: 50,
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: small ? 14 : 22,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
        ),
      );
}
