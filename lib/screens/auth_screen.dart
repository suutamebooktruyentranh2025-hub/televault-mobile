import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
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

  const AuthScreen({
    super.key,
    required this.state,
    required this.onPhone,
    required this.onCode,
    required this.onPassword,
    this.errorText,
    this.noticeText,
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
                              errorText: widget.errorText,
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
