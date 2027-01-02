import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../widgets/tv/tv_focusable_card.dart';
import 'tv_folders_view.dart';
import 'tv_home_view.dart';
import 'tv_search_view.dart';
import 'tv_vault_switcher_dialog.dart';

enum _TvTab { home, folders, search }

/// Authenticated Android TV shell with a sleek Netflix-style left navigation rail
/// and theme-aware Cinema Dark / Daylight Light support.
class TvShellScreen extends StatefulWidget {
  const TvShellScreen({super.key});

  @override
  State<TvShellScreen> createState() => _TvShellScreenState();
}

class _TvShellScreenState extends State<TvShellScreen> {
  _TvTab _tab = _TvTab.home;
  String _initialFolder = '/';
  final FocusNode _homeNavFocusNode = FocusNode();
  final GlobalKey<TvFoldersViewState> _foldersKey =
      GlobalKey<TvFoldersViewState>();

  @override
  void dispose() {
    _homeNavFocusNode.dispose();
    super.dispose();
  }

  void _focusHomeNav() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _homeNavFocusNode.canRequestFocus) {
        _homeNavFocusNode.requestFocus();
      }
    });
  }

  void _handleBack() {
    if (_tab == _TvTab.search) {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _tab = _TvTab.home);
      _focusHomeNav();
      return;
    }
    if (_tab == _TvTab.folders) {
      if (_foldersKey.currentState?.goUpIfPossible() == true) {
        return;
      }
      setState(() => _tab = _TvTab.home);
      _focusHomeNav();
      return;
    }
    _focusHomeNav();
  }

  Future<void> _confirmRemoteReset() async {
    final settings = context.read<AppSettingsProvider>();
    final tv = context.read<TvSessionProvider>();
    final palette = TvPalette.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: palette.surfaceElevated,
        title: Text(
          settings.t('tv_reset_title'),
          style: TextStyle(color: palette.text, fontWeight: FontWeight.w700),
        ),
        content: Text(
          settings.t('tv_reset_body'),
          style: TextStyle(color: palette.textMuted),
        ),
        actions: [
          TvFocusableCard(
            onPressed: () => Navigator.of(ctx).pop(false),
            backgroundColor: palette.pillBg,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            child: Text(
              settings.t('tv_pin_cancel'),
              style: TextStyle(color: palette.text),
            ),
          ),
          TvFocusableCard(
            autofocus: true,
            backgroundColor: palette.danger,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              settings.t('tv_reset_confirm'),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
    if (ok == true) {
      await tv.factoryResetByRemote();
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final tv = context.watch<TvSessionProvider>();
    final palette = TvPalette.of(context);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.goBack)) {
            _handleBack();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          backgroundColor: palette.canvas,
          body: SafeArea(
            child: Row(
              children: [
                // Netflix-style left navigation rail
                Container(
                  width: 196,
                  decoration: BoxDecoration(
                    color: palette.railBg,
                    border: Border(
                      right: BorderSide(color: palette.border),
                    ),
                  ),
                  padding: const EdgeInsets.fromLTRB(12, 22, 12, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Brand mark
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: palette.accent,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              alignment: Alignment.center,
                              child: const Text(
                                'T',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'TeleVault',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.3,
                                  color: palette.text,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 26),
                      _railNavItem(
                        palette: palette,
                        focusNode: _homeNavFocusNode,
                        icon: Icons.home_rounded,
                        label: settings.t('tv_nav_home'),
                        active: _tab == _TvTab.home,
                        onPressed: () => setState(() => _tab = _TvTab.home),
                      ),
                      const SizedBox(height: 6),
                      _railNavItem(
                        palette: palette,
                        icon: Icons.folder_rounded,
                        label: settings.t('tv_nav_folders'),
                        active: _tab == _TvTab.folders,
                        onPressed: () => setState(() {
                          _initialFolder = '/';
                          _tab = _TvTab.folders;
                        }),
                      ),
                      const SizedBox(height: 6),
                      _railNavItem(
                        palette: palette,
                        icon: Icons.search_rounded,
                        label: settings.t('tv_nav_search'),
                        active: _tab == _TvTab.search,
                        onPressed: () => setState(() => _tab = _TvTab.search),
                      ),
                      const Spacer(),
                      Divider(color: palette.border, height: 18),
                      _railUtilityItem(
                        palette: palette,
                        icon: Icons.folder_special_rounded,
                        iconColor: palette.accent,
                        label: tv.allowedVaults.isEmpty
                            ? settings.t('tv_vault_switcher_title')
                            : tv.activeVaultTitle,
                        onPressed: () => showTvVaultSwitcherDialog(context),
                      ),
                      const SizedBox(height: 6),
                      _railUtilityItem(
                        key: const ValueKey<String>('tv_theme_toggle_btn'),
                        palette: palette,
                        icon: tv.isDarkMode
                            ? Icons.light_mode_rounded
                            : Icons.dark_mode_rounded,
                        iconColor: palette.textMuted,
                        label: settings.t(
                          tv.isDarkMode ? 'tv_theme_light' : 'tv_theme_dark',
                        ),
                        onPressed: () => tv.toggleThemeMode(),
                      ),
                      const SizedBox(height: 6),
                      _railUtilityItem(
                        palette: palette,
                        icon: Icons.restart_alt_rounded,
                        iconColor: palette.textMuted,
                        label: settings.t('tv_reset_confirm'),
                        onPressed: _confirmRemoteReset,
                      ),
                    ],
                  ),
                ),
                // Main content pane
                Expanded(
                  child: switch (_tab) {
                    _TvTab.home => TvHomeView(
                        onBrowseFolders: () => setState(() {
                          _initialFolder = '/';
                          _tab = _TvTab.folders;
                        }),
                        onOpenFolder: (folderPath) => setState(() {
                          _initialFolder = folderPath;
                          _tab = _TvTab.folders;
                        }),
                      ),
                    _TvTab.folders => TvFoldersView(
                        key: _foldersKey,
                        initialFolder: _initialFolder,
                      ),
                    _TvTab.search => TvSearchView(onBackToMenu: _handleBack),
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _railNavItem({
    required TvPalette palette,
    FocusNode? focusNode,
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onPressed,
  }) =>
      TvFocusableCard(
        focusNode: focusNode,
        onPressed: onPressed,
        scaleOnFocus: 1.02,
        backgroundColor: active ? palette.pillActiveBg : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: active ? palette.pillActiveText : palette.textMuted,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? palette.pillActiveText : palette.text,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _railUtilityItem({
    Key? key,
    required TvPalette palette,
    required IconData icon,
    required Color iconColor,
    required String label,
    required VoidCallback onPressed,
  }) =>
      TvFocusableCard(
        key: key,
        onPressed: onPressed,
        scaleOnFocus: 1.02,
        backgroundColor: palette.pillBg,
        borderRadius: BorderRadius.circular(12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            Icon(icon, size: 18, color: iconColor),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
            ),
          ],
        ),
      );
}
