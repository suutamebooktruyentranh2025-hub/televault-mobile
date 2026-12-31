import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../locale/app_strings.dart';
import '../../providers/app_settings_provider.dart';
import '../../services/crypto/tvenc_format.dart';
import '../../services/crypto/tvenc_key_service.dart';
import '../app_ui_components.dart';

Map<String, String> _readLabels(BuildContext context) {
  try {
    return context.read<AppSettingsProvider>().labels;
  } catch (_) {
    return viStrings();
  }
}

/// Ensures a `TVENC1` vault passphrase session is unlocked.
///
/// - Already unlocked → returns `true` immediately.
/// - Configured earlier (verifier exists) → tries biometrics first if enabled,
///   otherwise presents the 1-field unlock dialog verified against the saved
///   passphrase verifier (preventing accidental mismatched passphrases).
/// - Never configured → presents the 2-field setup dialog with confirmation.
Future<bool> ensureVaultPassphraseConfigured(
  BuildContext context, {
  required TvencKeyService keyService,
  required int primaryChatId,
}) async {
  if (await keyService.isUnlockedForChat(primaryChatId)) {
    return true;
  }
  final configured = await keyService.hasConfiguredPassphrase();
  if (!context.mounted) return false;
  if (configured) {
    return showUnlockVaultSessionDialog(
      context,
      keyService: keyService,
      primaryChatId: primaryChatId,
    );
  }
  return showConfigureVaultPassphraseDialog(
    context,
    keyService: keyService,
    primaryChatId: primaryChatId,
    isUpdate: false,
  );
}

/// Shows a 1-field unlock dialog verified against the configured vault verifier,
/// trying biometrics first when enabled.
Future<bool> showUnlockVaultSessionDialog(
  BuildContext context, {
  required TvencKeyService keyService,
  required int primaryChatId,
}) async {
  final labels = _readLabels(context);
  keyService.biometricReason = labels['tvenc_unlock_title']!;
  keyService.biometricEnrollment = labels['tvenc_bio_enroll']!;
  keyService.biometricCancel = labels['action_cancel']!;
  final enabled = await keyService.biometricsEnabled();
  if (!context.mounted) return false;
  if (enabled) {
    final unlocked = await keyService.unlockVaultWithBiometrics(
      primaryChatId: primaryChatId,
    );
    if (unlocked || !context.mounted) return unlocked;
  }
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _UnlockVaultSessionDialog(
      keyService: keyService,
      primaryChatId: primaryChatId,
    ),
  );
  return result ?? false;
}

String tvencAutoLockPolicyLabel(
  TvencAutoLockPolicy policy,
  Map<String, String> labels,
) {
  return switch (policy) {
    TvencAutoLockPolicy.immediate => labels['tvenc_autolock_immediate']!,
    TvencAutoLockPolicy.after1Min => labels['tvenc_autolock_1m']!,
    TvencAutoLockPolicy.after5Min => labels['tvenc_autolock_5m']!,
    TvencAutoLockPolicy.after15Min => labels['tvenc_autolock_15m']!,
    TvencAutoLockPolicy.after30Min => labels['tvenc_autolock_30m']!,
    TvencAutoLockPolicy.never => labels['tvenc_autolock_never']!,
  };
}

/// Shows the compact dialog to enter or update the `TVENC1` vault passphrase.
Future<bool> showConfigureVaultPassphraseDialog(
  BuildContext context, {
  required TvencKeyService keyService,
  required int primaryChatId,
  bool isUpdate = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _ConfigurePassphraseDialog(
      keyService: keyService,
      primaryChatId: primaryChatId,
      isUpdate: isUpdate,
    ),
  );
  return result ?? false;
}

/// Shows the compact unlock dialog for a single encrypted `TVENC1` video.
///
/// Validates the entered passphrase against [header] using
/// [TvencKeyService.unlockHeaderWithPassphrase]. Keeps the dialog open with an
/// inline error on [TvencWrongPassphraseException] and returns the derived
/// [TvencDerivedFileKey] on success (or `null` when dismissed/cancelled).
Future<TvencDerivedFileKey?> showUnlockEncryptedVideoDialog(
  BuildContext context, {
  required TvencKeyService keyService,
  required TvencHeader header,
  bool librarySession = false,
}) async {
  final labels = _readLabels(context);
  keyService.biometricReason = labels['tvenc_unlock_title']!;
  keyService.biometricEnrollment = labels['tvenc_bio_enroll']!;
  keyService.biometricCancel = labels['action_cancel']!;
  final enabled = await keyService.biometricsEnabled();
  if (!context.mounted) return null;
  if (enabled) {
    final key = await keyService.unlockWithBiometrics(header);
    if (key != null || !context.mounted) return key;
  }
  return showDialog<TvencDerivedFileKey>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _UnlockPassphraseDialog(
      keyService: keyService,
      header: header,
      librarySession: librarySession,
      biometrics: enabled,
    ),
  );
}

class _TvencDialogShell extends StatelessWidget {
  const _TvencDialogShell({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.content,
    required this.actions,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.67;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
            side: BorderSide(
              color: cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 440,
              maxHeight: maxHeight,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 12, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppIconBadge(
                        icon: icon,
                        size: 36,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (subtitle != null && subtitle!.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                subtitle!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 20),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                    child: content,
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: actions,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ZeroKnowledgeWarningBox extends StatelessWidget {
  const _ZeroKnowledgeWarningBox({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark
        ? const Color(0xFF451A03).withValues(alpha: 0.45)
        : const Color(0xFFFFFBEB);
    final border = isDark
        ? const Color(0xFFD97706).withValues(alpha: 0.55)
        : const Color(0xFFF59E0B).withValues(alpha: 0.55);
    final fg = isDark ? const Color(0xFFFDE68A) : const Color(0xFF92400E);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppUiTokens.controlRadius),
        border: Border.all(color: border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_rounded, size: 18, color: fg),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: fg,
                      height: 1.35,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

InputDecoration _passphraseInputDecoration(
  BuildContext context, {
  required String label,
  required String hint,
  required bool obscure,
  required VoidCallback onToggleObscure,
  required Map<String, String> labels,
  String? errorText,
}) {
  final cs = Theme.of(context).colorScheme;
  return InputDecoration(
    labelText: label,
    hintText: hint,
    errorText: errorText,
    filled: true,
    fillColor: cs.surfaceContainerLowest,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppUiTokens.controlRadius),
      borderSide: BorderSide(color: cs.outlineVariant),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppUiTokens.controlRadius),
      borderSide: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.8)),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppUiTokens.controlRadius),
      borderSide: BorderSide(
        color: cs.primary.withValues(alpha: 0.85),
        width: 2.0,
      ),
    ),
    suffixIcon: IconButton(
      tooltip: obscure
          ? labels['tvenc_show_passphrase']
          : labels['tvenc_hide_passphrase'],
      icon: Icon(
        obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
        size: 19,
      ),
      onPressed: onToggleObscure,
    ),
  );
}

class _ConfigurePassphraseDialog extends StatefulWidget {
  const _ConfigurePassphraseDialog({
    required this.keyService,
    required this.primaryChatId,
    required this.isUpdate,
  });

  final TvencKeyService keyService;
  final int primaryChatId;
  final bool isUpdate;

  @override
  State<_ConfigurePassphraseDialog> createState() =>
      _ConfigurePassphraseDialogState();
}

class _ConfigurePassphraseDialogState
    extends State<_ConfigurePassphraseDialog> {
  final _passphraseController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscure = true;
  bool _obscureConfirm = true;
  bool _saving = false;
  String? _errorText;

  @override
  void dispose() {
    _passphraseController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final labels = _readLabels(context);
    final pass = _passphraseController.text;
    final confirm = _confirmController.text;

    if (pass.isEmpty) {
      setState(() => _errorText = labels['tvenc_error_empty']);
      return;
    }
    if (pass != confirm) {
      setState(() => _errorText = labels['tvenc_error_mismatch']);
      return;
    }

    setState(() {
      _saving = true;
      _errorText = null;
    });

    try {
      await widget.keyService.savePassphrase(
        pass,
        primaryChatId: widget.primaryChatId,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = labels['tvenc_error_generic'];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = _readLabels(context);
    return _TvencDialogShell(
      icon: Icons.enhanced_encryption_outlined,
      title: widget.isUpdate
          ? labels['tvenc_update_title']!
          : labels['tvenc_setup_title']!,
      subtitle: labels['tvenc_setup_subtitle']!,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _passphraseController,
            obscureText: _obscure,
            enabled: !_saving,
            autofocus: true,
            textInputAction: TextInputAction.next,
            onChanged: (_) {
              if (_errorText != null) setState(() => _errorText = null);
            },
            decoration: _passphraseInputDecoration(
              context,
              label: labels['tvenc_passphrase_label']!,
              hint: labels['tvenc_passphrase_hint']!,
              obscure: _obscure,
              onToggleObscure: () => setState(() => _obscure = !_obscure),
              labels: labels,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confirmController,
            obscureText: _obscureConfirm,
            enabled: !_saving,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_errorText != null) setState(() => _errorText = null);
            },
            decoration: _passphraseInputDecoration(
              context,
              label: labels['tvenc_confirm_label']!,
              hint: labels['tvenc_confirm_hint']!,
              obscure: _obscureConfirm,
              onToggleObscure: () =>
                  setState(() => _obscureConfirm = !_obscureConfirm),
              labels: labels,
              errorText: _errorText,
            ),
          ),
          const SizedBox(height: 14),
          _ZeroKnowledgeWarningBox(
            message: labels['tvenc_zero_knowledge_warning']!,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: Text(labels['action_cancel']!),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(labels['tvenc_action_save_passphrase']!),
        ),
      ],
    );
  }
}

class _UnlockVaultSessionDialog extends StatefulWidget {
  const _UnlockVaultSessionDialog({
    required this.keyService,
    required this.primaryChatId,
  });

  final TvencKeyService keyService;
  final int primaryChatId;

  @override
  State<_UnlockVaultSessionDialog> createState() =>
      _UnlockVaultSessionDialogState();
}

class _UnlockVaultSessionDialogState extends State<_UnlockVaultSessionDialog> {
  final _passphraseController = TextEditingController();
  bool _obscure = true;
  bool _unlocking = false;
  String? _errorText;

  @override
  void dispose() {
    _passphraseController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_unlocking) return;
    final labels = _readLabels(context);
    final pass = _passphraseController.text;
    if (pass.isEmpty) {
      setState(() => _errorText = labels['tvenc_error_empty']);
      return;
    }
    setState(() {
      _unlocking = true;
      _errorText = null;
    });
    try {
      final ok = await widget.keyService.unlockVaultWithPassphrase(
        pass,
        primaryChatId: widget.primaryChatId,
      );
      if (!mounted) return;
      Navigator.of(context).pop(ok);
    } on TvencWrongPassphraseException {
      if (!mounted) return;
      setState(() {
        _unlocking = false;
        _errorText = labels['tvenc_error_wrong_passphrase'];
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _unlocking = false;
        _errorText = labels['tvenc_error_generic'];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = _readLabels(context);
    return _TvencDialogShell(
      icon: Icons.lock_open_rounded,
      title: labels['tvenc_unlock_title']!,
      subtitle: labels['tvenc_vault_unlock_subtitle']!,
      content: TextField(
        controller: _passphraseController,
        obscureText: _obscure,
        enabled: !_unlocking,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        onChanged: (_) {
          if (_errorText != null) setState(() => _errorText = null);
        },
        decoration: _passphraseInputDecoration(
          context,
          label: labels['tvenc_passphrase_label']!,
          hint: labels['tvenc_passphrase_hint']!,
          obscure: _obscure,
          onToggleObscure: () => setState(() => _obscure = !_obscure),
          labels: labels,
          errorText: _errorText,
        ),
      ),
      actions: [
        TextButton(
          onPressed: _unlocking ? null : () => Navigator.of(context).pop(false),
          child: Text(labels['action_cancel']!),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: _unlocking ? null : _submit,
          child: _unlocking
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(labels['tvenc_action_unlock']!),
        ),
      ],
    );
  }
}

class _UnlockPassphraseDialog extends StatefulWidget {
  const _UnlockPassphraseDialog({
    required this.keyService,
    required this.header,
    required this.librarySession,
    required this.biometrics,
  });

  final TvencKeyService keyService;
  final TvencHeader header;
  final bool librarySession;
  final bool biometrics;

  @override
  State<_UnlockPassphraseDialog> createState() =>
      _UnlockPassphraseDialogState();
}

class _UnlockPassphraseDialogState extends State<_UnlockPassphraseDialog> {
  final _passphraseController = TextEditingController();
  bool _obscure = true;
  bool _rememberInKeychain = true;
  TvencAutoLockPolicy _selectedPolicy = TvencAutoLockPolicy.after5Min;
  bool _unlocking = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _selectedPolicy = widget.biometrics
        ? TvencAutoLockPolicy.after5Min : widget.keyService.defaultPolicy;
    widget.keyService.getAutoLockPolicy().then((policy) {
      if (mounted) {
        setState(() => _selectedPolicy = policy);
      }
    });
  }

  @override
  void dispose() {
    _passphraseController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_unlocking) return;
    final labels = _readLabels(context);
    final pass = _passphraseController.text;
    if (pass.isEmpty) {
      setState(() => _errorText = labels['tvenc_error_empty']);
      return;
    }

    setState(() {
      _unlocking = true;
      _errorText = null;
    });

    try {
      final key = await widget.keyService.unlockHeaderWithPassphrase(
        widget.header,
        pass,
        rememberInKeychain: _rememberInKeychain,
        policyOverride: _rememberInKeychain ? _selectedPolicy : null,
      );
      if (!mounted) return;
      Navigator.of(context).pop(key);
    } on TvencWrongPassphraseException {
      if (!mounted) return;
      setState(() {
        _unlocking = false;
        _errorText = labels['tvenc_error_wrong_passphrase'];
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _unlocking = false;
        _errorText = labels['tvenc_error_generic'];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = _readLabels(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final dialog = _TvencDialogShell(
      icon: Icons.lock_open_rounded,
      title: labels['tvenc_unlock_title']!,
      subtitle: labels[widget.librarySession ? 'library_unlock_hint' : 'tvenc_unlock_subtitle']!,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _passphraseController,
            obscureText: _obscure,
            enabled: !_unlocking,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_errorText != null) setState(() => _errorText = null);
            },
            decoration: _passphraseInputDecoration(
              context,
              label: labels['tvenc_passphrase_label']!,
              hint: labels['tvenc_passphrase_hint']!,
              obscure: _obscure,
              onToggleObscure: () => setState(() => _obscure = !_obscure),
              labels: labels,
              errorText: _errorText,
            ),
          ),
          const SizedBox(height: 8),
          if (widget.librarySession)
            Text(labels['tvenc_autolock_label']!, style: theme.textTheme.bodySmall)
          else
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _unlocking
                  ? null
                  : () => setState(
                        () => _rememberInKeychain = !_rememberInKeychain,
                      ),
              child: Row(
                children: [
                  Checkbox(
                    value: _rememberInKeychain,
                    onChanged: _unlocking
                        ? null
                        : (v) =>
                            setState(() => _rememberInKeychain = v ?? false),
                    visualDensity: VisualDensity.compact,
                  ),
                  Expanded(
                    child: Text(
                      labels['tvenc_autolock_label']!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_rememberInKeychain) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(AppUiTokens.controlRadius),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.55),
                ),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<TvencAutoLockPolicy>(
                  key: const ValueKey('tvenc-unlock-autolock-dropdown'),
                  value: _selectedPolicy,
                  isExpanded: true,
                  borderRadius: BorderRadius.circular(12),
                  items: [
                    for (final p in TvencAutoLockPolicy.values.where(
                      (p) => !widget.biometrics || !p.persistsInKeychain,
                    ))
                      DropdownMenuItem(
                        value: p,
                        child: Text(
                          tvencAutoLockPolicyLabel(p, labels),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                  onChanged: _unlocking
                      ? null
                      : (next) {
                          if (next != null) {
                            setState(() => _selectedPolicy = next);
                          }
                        },
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _selectedPolicy.persistsInKeychain
                  ? labels['tvenc_autolock_hint_keychain']!
                  : labels['tvenc_autolock_hint_ram']!,
              style: theme.textTheme.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 10),
          _ZeroKnowledgeWarningBox(
            message: labels['tvenc_zero_knowledge_warning']!,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _unlocking ? null : () => Navigator.of(context).pop(null),
          child: Text(labels['action_cancel']!),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: _unlocking ? null : _submit,
          child: _unlocking
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(labels['tvenc_action_unlock']!),
        ),
      ],
    );
    return PopScope<TvencDerivedFileKey>(
      canPop: !_unlocking,
      child: dialog,
    );
  }
}
