import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared visual constants matching the approved TV dark cinema prototype.
final class TvThemeColors {
  TvThemeColors._();

  static const Color canvas = Color(0xFF080F19);
  static const Color surface = Color(0xFF132032);
  static const Color surfaceElevated = Color(0xFF172738);
  static const Color primaryCta = Color(0xFF94DCFF);
  static const Color primaryCtaText = Color(0xFF05111E);
  static const Color activePillBg = Color(0x33378BF3);
  static const Color activePillText = Color(0xFF9ED2FF);
  static const Color progressBar = Color(0xFF77D2FF);
  static const Color focusBorder = Color(0xFFFFFFFF);
  static const Color focusGlow = Color(0x88549AFF);
  static const Color textMuted = Color(0xFFB7C6DB);
  static const Color danger = Color(0xFFFF6B6B);
}

/// Theme-aware visual palette for TeleVault Android TV supporting both
/// Cinema Dark (OLED evening viewing) and Daylight Light (bright living room).
final class TvPalette {
  const TvPalette({
    required this.isDark,
    required this.canvas,
    required this.railBg,
    required this.surface,
    required this.surfaceElevated,
    required this.border,
    required this.text,
    required this.textMuted,
    required this.accent,
    required this.accentSoft,
    required this.ctaBg,
    required this.ctaText,
    required this.ctaSecondaryBg,
    required this.ctaSecondaryText,
    required this.pillBg,
    required this.pillActiveBg,
    required this.pillActiveText,
    required this.focusRing,
    required this.focusGlow,
    required this.heroFadeLeft,
    required this.heroFadeBottom,
    required this.danger,
  });

  final bool isDark;
  final Color canvas;
  final Color railBg;
  final Color surface;
  final Color surfaceElevated;
  final Color border;
  final Color text;
  final Color textMuted;
  final Color accent;
  final Color accentSoft;
  final Color ctaBg;
  final Color ctaText;
  final Color ctaSecondaryBg;
  final Color ctaSecondaryText;
  final Color pillBg;
  final Color pillActiveBg;
  final Color pillActiveText;
  final Color focusRing;
  final Color focusGlow;
  final LinearGradient heroFadeLeft;
  final LinearGradient heroFadeBottom;
  final Color danger;

  static const TvPalette dark = TvPalette(
    isDark: true,
    canvas: Color(0xFF0A0D12),
    railBg: Color(0xFF0E131B),
    surface: Color(0xFF161E2B),
    surfaceElevated: Color(0xFF1B2433),
    border: Color(0x1FFFFFFF),
    text: Color(0xFFF8FAFC),
    textMuted: Color(0xFF94A3B8),
    accent: Color(0xFFE50914),
    accentSoft: Color(0x2EE50914),
    ctaBg: Color(0xFFFFFFFF),
    ctaText: Color(0xFF0A0D12),
    ctaSecondaryBg: Color(0x24FFFFFF),
    ctaSecondaryText: Color(0xFFF8FAFC),
    pillBg: Color(0x1FFFFFFF),
    pillActiveBg: Color(0xFFFFFFFF),
    pillActiveText: Color(0xFF0A0D12),
    focusRing: Color(0xFFFFFFFF),
    focusGlow: Color(0x4DE50914),
    heroFadeLeft: LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [
        Color(0xFF0A0D12),
        Color(0xE60A0D12),
        Color(0x660A0D12),
        Color(0x140A0D12),
      ],
      stops: [0.0, 0.36, 0.68, 1.0],
    ),
    heroFadeBottom: LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: [
        Color(0xFF0A0D12),
        Color(0xB80A0D12),
        Color(0x000A0D12),
      ],
      stops: [0.0, 0.32, 0.78],
    ),
    danger: Color(0xFFFF6B6B),
  );

  static const TvPalette light = TvPalette(
    isDark: false,
    canvas: Color(0xFFF3F5F9),
    railBg: Color(0xFFFFFFFF),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFFFFFFF),
    border: Color(0x1A0F172A),
    text: Color(0xFF0F172A),
    textMuted: Color(0xFF475569),
    accent: Color(0xFF0284C7),
    accentSoft: Color(0x1F0284C7),
    ctaBg: Color(0xFF0F172A),
    ctaText: Color(0xFFFFFFFF),
    ctaSecondaryBg: Color(0x140F172A),
    ctaSecondaryText: Color(0xFF0F172A),
    pillBg: Color(0x120F172A),
    pillActiveBg: Color(0xFF0F172A),
    pillActiveText: Color(0xFFFFFFFF),
    focusRing: Color(0xFF0284C7),
    focusGlow: Color(0x2E0284C7),
    heroFadeLeft: LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [
        Color(0xFFF3F5F9),
        Color(0xEBFFFFFF),
        Color(0x66F3F5F9),
        Color(0x10F3F5F9),
      ],
      stops: [0.0, 0.38, 0.70, 1.0],
    ),
    heroFadeBottom: LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: [
        Color(0xFFF3F5F9),
        Color(0xCCF3F5F9),
        Color(0x00F3F5F9),
      ],
      stops: [0.0, 0.30, 0.75],
    ),
    danger: Color(0xFFDC2626),
  );

  static TvPalette of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light ? light : dark;
}

/// D-pad / OK focusable widget with high-contrast 3px ring and theme-aware glow
/// clearly visible from 3 meters away on 720p and 1080p TV displays.
class TvFocusableCard extends StatefulWidget {
  const TvFocusableCard({
    super.key,
    required this.onPressed,
    required this.child,
    this.autofocus = false,
    this.focusNode,
    this.borderRadius = const BorderRadius.all(Radius.circular(10)),
    this.padding = EdgeInsets.zero,
    this.backgroundColor,
    this.unfocusedBorderColor,
    this.scaleOnFocus = 1.03,
    this.onFocusChange,
    this.onKeyEvent,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final bool autofocus;
  final FocusNode? focusNode;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final Color? unfocusedBorderColor;
  final double scaleOnFocus;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode node, KeyEvent event)? onKeyEvent;

  @override
  State<TvFocusableCard> createState() => _TvFocusableCardState();
}

class _TvFocusableCardState extends State<TvFocusableCard> {
  bool _focused = false;

  void _handleFocusChange(bool focused) {
    if (_focused == focused) return;
    setState(() => _focused = focused);
    widget.onFocusChange?.call(focused);
    if (focused && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          context,
          alignment: 0.4,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
        );
      });
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final custom = widget.onKeyEvent?.call(node, event);
    if (custom == KeyEventResult.handled) return KeyEventResult.handled;
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.select ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter ||
            event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
      widget.onPressed?.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = TvPalette.of(context);
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: _handleFocusChange,
      onKeyEvent: _handleKeyEvent,
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedScale(
          scale: _focused ? widget.scaleOnFocus : 1.0,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: widget.padding,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: widget.backgroundColor,
              borderRadius: widget.borderRadius,
              border: widget.unfocusedBorderColor != null
                  ? Border.all(
                      color: widget.unfocusedBorderColor!,
                      width: 1,
                    )
                  : null,
              boxShadow: _focused
                  ? <BoxShadow>[
                      BoxShadow(
                        color: palette.focusGlow,
                        blurRadius: 12,
                        spreadRadius: 0,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : const <BoxShadow>[],
            ),
            foregroundDecoration: _focused
                ? BoxDecoration(
                    borderRadius: widget.borderRadius,
                    border: Border.all(
                      color: palette.focusRing,
                      width: 2.5,
                    ),
                  )
                : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
