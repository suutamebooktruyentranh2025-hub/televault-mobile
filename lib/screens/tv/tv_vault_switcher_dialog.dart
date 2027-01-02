import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../services/tv/tv_pairing_models.dart';
import '../../widgets/tv/tv_focusable_card.dart';
import 'tv_pin_pad_dialog.dart';

/// Grouped Vault Switcher dialog for Android TV (never lists hidden vaults).
Future<void> showTvVaultSwitcherDialog(BuildContext context) => showDialog<void>(
      context: context,
      builder: (_) => const _TvVaultSwitcherDialog(),
    );

class _TvVaultSwitcherDialog extends StatelessWidget {
  const _TvVaultSwitcherDialog();

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final tv = context.watch<TvSessionProvider>();
    final palette = TvPalette.of(context);
    final mine = tv.allowedVaults.where((v) => v.isOwner).toList();
    final shared = tv.allowedVaults.where((v) => !v.isOwner).toList();

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.escape ||
                event.logicalKey == LogicalKeyboardKey.goBack)) {
          Navigator.of(context).pop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Dialog(
        backgroundColor: palette.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: palette.border),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540, maxHeight: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  settings.t('tv_vault_switcher_title'),
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 16),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (mine.isNotEmpty) ...[
                          _groupHeader(
                            palette,
                            settings.t('tv_vault_group_mine'),
                          ),
                          for (var i = 0; i < mine.length; i++)
                            _vaultTile(
                              context,
                              palette,
                              tv,
                              mine[i],
                              autofocus: i == 0,
                            ),
                        ],
                        if (shared.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          _groupHeader(
                            palette,
                            settings.t('tv_vault_group_shared'),
                          ),
                          for (var i = 0; i < shared.length; i++)
                            _vaultTile(
                              context,
                              palette,
                              tv,
                              shared[i],
                              autofocus: mine.isEmpty && i == 0,
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _groupHeader(TvPalette palette, String label) => Padding(
        padding: const EdgeInsets.only(bottom: 8, left: 4),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.2,
            color: palette.textMuted,
          ),
        ),
      );

  Widget _vaultTile(
    BuildContext context,
    TvPalette palette,
    TvSessionProvider tv,
    TvAccessibleVault vault, {
    required bool autofocus,
  }) {
    final active = tv.activeVaultChatId == vault.chatId;
    final locked = vault.accessLevel == TvVaultAccessLevel.pinLocked;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TvFocusableCard(
        autofocus: autofocus,
        backgroundColor: active ? palette.accentSoft : palette.pillBg,
        borderRadius: BorderRadius.circular(12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        onPressed: () async {
          if (locked) {
            final ok = await showTvPinPadDialog(
              context,
              targetChatId: vault.chatId,
              vaultTitle: vault.title,
            );
            if (ok && context.mounted) {
              Navigator.of(context).pop();
            }
          } else {
            Navigator.of(context).pop();
            unawaited(tv.openVault(vault.chatId));
          }
        },
        child: Row(
          children: [
            Icon(
              locked ? Icons.lock_rounded : Icons.folder_special_rounded,
              color: active ? palette.accent : palette.textMuted,
              size: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                vault.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: active ? palette.accent : palette.text,
                ),
              ),
            ),
            if (active)
              Icon(
                Icons.check_circle_rounded,
                color: palette.accent,
                size: 20,
              ),
          ],
        ),
      ),
    );
  }
}
