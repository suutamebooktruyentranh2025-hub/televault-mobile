import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../services/account_manager.dart';
import '../services/telegram/auth_service.dart';
import '../settings/app_settings.dart';
import '../widgets/app_ui_components.dart';

class AuthScreen extends StatefulWidget {
  final AuthState state;
  final Future<void> Function(String) onPhone;
  final Future<void> Function(String) onCode;
  final Future<void> Function(String) onPassword;
  final String? errorText;
  final String? noticeText;
  final VoidCallback? onCancelAddAccount;
  final VoidCallback? onEditApiCredentials;
  final List<AccountInfo> switchableAccounts;
  final String? activeAccountId;
  final ValueChanged<String>? onSwitchAccount;

  const AuthScreen({
    super.key,
    required this.state,
    required this.onPhone,
    required this.onCode,
    required this.onPassword,
    this.errorText,
    this.noticeText,
    this.onCancelAddAccount,
    this.onEditApiCredentials,
    this.switchableAccounts = const [],
    this.activeAccountId,
    this.onSwitchAccount,
  });

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _controller = TextEditingController(text: '+84');
  bool _busy = false;

  @override
  void didUpdateWidget(AuthScreen old) {
    super.didUpdateWidget(old);
    if (old.state != widget.state) {
      _controller.text = widget.state == AuthState.waitPhone ? '+84' : '';
      _busy = false;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  (String, String, bool) _labelsFor(Map<String, String> s) =>
      switch (widget.state) {
        AuthState.waitCode => (
            s['auth_code_label']!,
            s['auth_code_hint']!,
            false,
          ),
        AuthState.waitPassword => (
            s['auth_password_label']!,
            s['auth_password_hint']!,
            true,
          ),
        _ => (s['auth_phone_label']!, s['auth_phone_hint']!, false),
      };

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    final text = _controller.text.trim();
    try {
      switch (widget.state) {
        case AuthState.waitCode:
          await widget.onCode(text);
        case AuthState.waitPassword:
          await widget.onPassword(text);
        default:
          await widget.onPhone(text);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final (label, hint, obscure) = _labelsFor(s);
    final rawError = widget.errorText;
    final resolvedError = rawError == null
        ? null
        : (rawError == 'auth_api_invalid_hint' ||
                rawError.toUpperCase().contains('API_ID_INVALID') ||
                rawError.toUpperCase().contains('API_HASH_INVALID'))
            ? (s['auth_api_invalid_hint'] ?? rawError)
            : rawError;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (widget.switchableAccounts.length > 1 &&
                        widget.onSwitchAccount != null)
                      AppCapsulePill(
                        key: const ValueKey<String>('auth-switch-account-pill'),
                        icon: Icons.switch_account_outlined,
                        label: s['auth_switch_saved_account'] ?? 'Switch account',
                        onTap: () async {
                          final picked = await showAppOptionsSheet<String>(
                            context,
                            title: s['account_list_title'] ?? 'Accounts',
                            options: [
                              for (final acc in widget.switchableAccounts)
                                AppSheetOption<String>(
                                  value: acc.id,
                                  icon: Icons.account_circle_outlined,
                                  label: acc.name,
                                  subtitle: acc.username != null ? '@${acc.username}' : null,
                                  selected: acc.id == widget.activeAccountId,
                                ),
                            ],
                          );
                          if (picked != null && picked != widget.activeAccountId) {
                            widget.onSwitchAccount?.call(picked);
                          }
                        },
                      ),
                    AppCapsulePill(
                      icon: Icons.language_rounded,
                      label: settings.locale == AppLocale.vi ? 'VI' : 'EN',
                      onTap: () => settings.setLocale(
                        settings.locale == AppLocale.vi
                            ? AppLocale.en
                            : AppLocale.vi,
                      ),
                    ),
                    AppCapsulePill(
                      icon: isDark
                          ? Icons.dark_mode_outlined
                          : Icons.light_mode_outlined,
                      label: isDark
                          ? s['settings_theme_dark']!
                          : s['settings_theme_light']!,
                      onTap: () => settings.setThemePreference(
                        isDark ? AppThemePreference.light : AppThemePreference.dark,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 400),
                    child: AppSurfaceCard(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Center(
                            child: AppIconBadge(
                              icon: Icons.inventory_2_outlined,
                              size: 60,
                              iconSize: 30,
                              radius: 18,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            s['app_name']!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            s['app_subtitle']!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 24),
                          if (widget.noticeText != null) ...[
                            Semantics(
                              liveRegion: true,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primary.withValues(alpha: 0.10),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: cs.primary.withValues(alpha: 0.24),
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.info_outline_rounded,
                                      size: 18,
                                      color: cs.primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        widget.noticeText!,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: cs.onSurface,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                          Text(
                            label,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _controller,
                            obscureText: obscure,
                            autofocus: true,
                            decoration: InputDecoration(
                              hintText: hint,
                              errorText: resolvedError,
                              errorMaxLines: 3,
                            ),
                            onSubmitted: (_) => _submit(),
                          ),
                          const SizedBox(height: 18),
                          FilledButton(
                            onPressed: _busy ? null : _submit,
                            child: _busy
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: cs.onPrimary,
                                    ),
                                  )
                                : Text(s['auth_continue']!),
                          ),
                          if (widget.onEditApiCredentials != null &&
                              (widget.state == AuthState.waitPhone ||
                                  widget.state == AuthState.starting)) ...[
                            const SizedBox(height: 8),
                            TextButton.icon(
                              key: const ValueKey<String>('auth-edit-api-btn'),
                              icon: const Icon(Icons.tune_rounded, size: 16),
                              label: Text(
                                s['auth_edit_api_credentials'] ??
                                    'Edit API ID / API Hash',
                              ),
                              onPressed: _busy ? null : widget.onEditApiCredentials,
                            ),
                          ],
                          if (widget.onCancelAddAccount != null) ...[
                            const SizedBox(height: 8),
                            TextButton.icon(
                              key: const ValueKey<String>('auth-cancel-add-account-btn'),
                              icon: const Icon(Icons.arrow_back_rounded, size: 16),
                              label: Text(
                                s['auth_cancel_add_account'] ?? 'Cancel & return',
                              ),
                              onPressed: widget.onCancelAddAccount,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
