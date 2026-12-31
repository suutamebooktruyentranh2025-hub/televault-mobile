import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../providers/app_settings_provider.dart';
import '../providers/session_provider.dart';
import '../settings/app_settings.dart';
import '../widgets/app_ui_components.dart';

class TelegramApiSetupScreen extends StatefulWidget {
  const TelegramApiSetupScreen({super.key});

  static final RegExp apiHashPattern = RegExp(r'^[0-9a-fA-F]{32}$');

  static bool isValidApiHash(String value) =>
      apiHashPattern.hasMatch(value.trim());

  @override
  State<TelegramApiSetupScreen> createState() => _TelegramApiSetupScreenState();
}

class _TelegramApiSetupScreenState extends State<TelegramApiSetupScreen> {
  final _apiIdController = TextEditingController();
  final _apiHashController = TextEditingController();
  bool _busy = false;
  String? _localErrorKey;

  @override
  void initState() {
    super.initState();
    final session = context.read<SessionProvider>();
    final draftId = session.draftApiId;
    if (draftId != null && draftId > 0) {
      _apiIdController.text = '$draftId';
    }
    final draftHash = session.draftApiHash;
    if (draftHash != null && draftHash.isNotEmpty) {
      _apiHashController.text = draftHash;
    }
  }

  @override
  void dispose() {
    _apiIdController.dispose();
    _apiHashController.dispose();
    super.dispose();
  }

  Future<void> _openMyTelegramOrg() async {
    final uri = Uri.parse('https://my.telegram.org/apps');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    final apiId = int.tryParse(_apiIdController.text.trim()) ?? 0;
    final apiHash = _apiHashController.text.trim();
    if (apiId <= 0 || apiHash.isEmpty) {
      setState(() => _localErrorKey = 'telegram_api_invalid');
      return;
    }
    if (!TelegramApiSetupScreen.isValidApiHash(apiHash)) {
      setState(() => _localErrorKey = 'telegram_api_hash_invalid');
      return;
    }
    setState(() {
      _busy = true;
      _localErrorKey = null;
    });
    try {
      await context.read<SessionProvider>().submitTelegramApiCredentials(
            apiId: apiId,
            apiHash: apiHash,
          );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionProvider>();
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final errorKey = _localErrorKey ?? session.telegramApiError;
    final errorText = errorKey == null ? null : (s[errorKey] ?? errorKey);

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
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: AppSurfaceCard(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Center(
                            child: AppIconBadge(
                              icon: Icons.api_outlined,
                              size: 60,
                              iconSize: 30,
                              radius: 18,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            s['telegram_api_title']!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            s['telegram_api_body']!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.center,
                            child: TextButton(
                              onPressed: _openMyTelegramOrg,
                              child: Text(s['telegram_api_link']!),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            s['telegram_api_id_label']!,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _apiIdController,
                            autofocus: true,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            onChanged: (_) {
                              if (_localErrorKey != null) {
                                setState(() => _localErrorKey = null);
                              }
                            },
                            decoration: InputDecoration(
                              hintText: s['telegram_api_id_hint']!,
                            ),
                            onSubmitted: (_) => _submit(),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            s['telegram_api_hash_label']!,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _apiHashController,
                            onChanged: (_) {
                              if (_localErrorKey != null) {
                                setState(() => _localErrorKey = null);
                              }
                            },
                            decoration: InputDecoration(
                              hintText: s['telegram_api_hash_hint']!,
                              errorText: errorText,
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
