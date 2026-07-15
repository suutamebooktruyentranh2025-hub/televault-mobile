import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/session_provider.dart';
import 'app_ui_components.dart';

class AccountFooter extends StatelessWidget {
  const AccountFooter({
    super.key,
    this.onSignOut,
    this.onBeforeAccountSwitch,
  });

  final VoidCallback? onSignOut;
  final VoidCallback? onBeforeAccountSwitch;

  Future<void> _confirmAndSignOut(
    BuildContext context,
    AppSettingsProvider settings,
  ) async {
    final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(settings.t('logout_confirm')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(settings.t('action_cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(settings.t('settings_logout')),
              ),
            ],
          ),
        ) ??
        false;
    if (ok && context.mounted) onSignOut?.call();
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionProvider>();
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(
            color: cs.outlineVariant.withValues(alpha: 0.45),
          ),
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          color: cs.surfaceContainerLow,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () => _showAccountSwitcher(context, session, settings),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      AppIconBadge(
                        icon: Icons.switch_account_outlined,
                        size: 30,
                        iconSize: 16,
                        radius: 8,
                        backgroundColor: cs.primaryContainer.withValues(alpha: 0.72),
                        foregroundColor: cs.onPrimaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          settings.t('account_switch'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (onSignOut != null) ...[
                Divider(
                  height: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.3),
                ),
                InkWell(
                  onTap: () => _confirmAndSignOut(context, settings),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        AppIconBadge(
                          icon: Icons.logout_rounded,
                          size: 30,
                          iconSize: 16,
                          radius: 8,
                          backgroundColor: cs.error.withValues(alpha: 0.12),
                          foregroundColor: cs.error,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            settings.t('settings_logout'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.error,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAccountSwitcher(
    BuildContext context,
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

    if (selected == null || !context.mounted || !session.hasBoot) return;
    if (selected == 'action:add') {
      final newAcc = manager.addOrUpdateAccount(
        null,
        name: settings.t('account_default_name', {'n': '${accounts.length + 1}'}),
      );
      onBeforeAccountSwitch?.call();
      await session.switchAccount(newAcc.id);
    } else if (selected.startsWith('account:')) {
      final id = selected.substring('account:'.length);
      if (id != activeId) {
        onBeforeAccountSwitch?.call();
        await session.switchAccount(id);
      }
    }
  }
}
