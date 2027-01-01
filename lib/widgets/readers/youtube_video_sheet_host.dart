import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../../models/video_overlay_controller.dart';

/// Computes the target sheet expansion (`0.0` = mini, `1.0` = expanded) after
/// the user releases a vertical drag gesture.
double computeSheetSettleTarget({
  required double currentProgress,
  required double velocityDy,
  required bool wasExpanded,
}) {
  if (velocityDy > 450) return 0.0;
  if (velocityDy < -450) return 1.0;
  if (wasExpanded) {
    return currentProgress < 0.68 ? 0.0 : 1.0;
  }
  return currentProgress > 0.25 ? 1.0 : 0.0;
}

/// Interactive YouTube-style animated container that smoothly morphs a single
/// child widget between floating `mini`, full `expanded`, and `fullscreen`.
class YouTubeVideoSheetHost extends StatefulWidget {
  const YouTubeVideoSheetHost({
    super.key,
    required this.mode,
    required this.compact,
    required this.onMinimize,
    required this.onExpand,
    required this.onEnterFullscreen,
    required this.onExitFullscreen,
    required this.builder,
  });

  final VideoPresentationMode mode;
  final bool compact;
  final VoidCallback onMinimize;
  final VoidCallback onExpand;
  final VoidCallback onEnterFullscreen;
  final VoidCallback onExitFullscreen;
  final Widget Function(
    BuildContext context,
    double expandProgress,
    ValueChanged<double> onDragUpdate,
    ValueChanged<double> onDragEnd,
  ) builder;

  static const double miniHeight = 64.0;
  static const double _fullscreenPullThreshold = 72.0;

  @override
  State<YouTubeVideoSheetHost> createState() => _YouTubeVideoSheetHostState();
}

class _YouTubeVideoSheetHostState extends State<YouTubeVideoSheetHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    value: widget.mode == VideoPresentationMode.mini ? 0.0 : 1.0,
  );

  bool _dragging = false;
  double _travelDistance = 500.0;
  double _fullscreenDragDy = 0.0;
  double _upwardFullscreenPull = 0.0;

  @override
  void didUpdateWidget(covariant YouTubeVideoSheetHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode && !_dragging) {
      if (_fullscreenDragDy != 0.0 || _upwardFullscreenPull != 0.0) {
        _fullscreenDragDy = 0.0;
        _upwardFullscreenPull = 0.0;
      }
      final target = widget.mode == VideoPresentationMode.mini ? 0.0 : 1.0;
      _controller.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleDragUpdate(double deltaDy) {
    if (widget.mode == VideoPresentationMode.fullscreen) {
      setState(() {
        _fullscreenDragDy = (_fullscreenDragDy + deltaDy).clamp(0.0, 160.0);
      });
      return;
    }

    if (widget.mode == VideoPresentationMode.expanded &&
        _controller.value >= 0.999 &&
        (deltaDy < 0 || _upwardFullscreenPull > 0)) {
      final nextPull = (_upwardFullscreenPull - deltaDy).clamp(0.0, 140.0);
      if (nextPull > 0) {
        _dragging = true;
        setState(() {
          _upwardFullscreenPull = nextPull;
        });
        return;
      }
      if (_upwardFullscreenPull > 0) {
        setState(() {
          _upwardFullscreenPull = 0.0;
        });
      }
    }

    _dragging = true;
    final travel = _travelDistance > 120 ? _travelDistance : 400.0;
    _controller.value = (_controller.value - deltaDy / travel).clamp(0.0, 1.0);
  }

  void _handleDragEnd(double velocityDy) {
    if (widget.mode == VideoPresentationMode.fullscreen) {
      final shouldExit =
          _fullscreenDragDy >= YouTubeVideoSheetHost._fullscreenPullThreshold ||
              velocityDy > 550;
      setState(() => _fullscreenDragDy = 0.0);
      if (shouldExit) {
        widget.onExitFullscreen();
      }
      return;
    }

    if (_upwardFullscreenPull > 0) {
      final shouldEnter = _upwardFullscreenPull >=
              YouTubeVideoSheetHost._fullscreenPullThreshold ||
          velocityDy < -550;
      _dragging = false;
      setState(() => _upwardFullscreenPull = 0.0);
      if (shouldEnter) {
        widget.onEnterFullscreen();
      }
      return;
    }

    if (!_dragging) return;
    _dragging = false;
    final wasExpanded = widget.mode == VideoPresentationMode.expanded;
    final target = computeSheetSettleTarget(
      currentProgress: _controller.value,
      velocityDy: velocityDy,
      wasExpanded: wasExpanded,
    );
    _controller.animateTo(
      target,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
    if (target == 0.0 && wasExpanded) {
      widget.onMinimize();
    } else if (target == 1.0 && !wasExpanded) {
      widget.onExpand();
    }
  }

  void _scheduleOrphanDragRecovery() {
    if (!(_dragging || _fullscreenDragDy > 0.0 || _upwardFullscreenPull > 0.0)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_dragging || _fullscreenDragDy > 0.0 || _upwardFullscreenPull > 0.0) {
        _handleDragEnd(0.0);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isFullscreen = widget.mode == VideoPresentationMode.fullscreen;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final miniBottom = widget.compact
        ? (kBottomNavigationBarHeight + bottomSafe + 12.0)
        : 16.0;

    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxH = constraints.maxHeight;
          final maxW = constraints.maxWidth;
          final miniLeft = widget.compact
              ? (maxW >= 16.0 ? 8.0 : 0.0)
              : (maxW - 360.0 - 16.0).clamp(0.0, maxW);
          final miniRight = widget.compact
              ? (maxW >= 16.0 ? 8.0 : 0.0)
              : (maxW >= 32.0 ? 16.0 : 0.0);
          final miniTop = (maxH - miniBottom - YouTubeVideoSheetHost.miniHeight)
              .clamp(0.0, maxH);
          _travelDistance = miniTop < 160.0 ? 160.0 : miniTop;

          return AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = isFullscreen ? 1.0 : _controller.value.clamp(0.0, 1.0);
              final top = isFullscreen
                  ? 0.0
                  : lerpDouble(miniTop, 0.0, t)! -
                      (_upwardFullscreenPull * 0.25);
              final left = isFullscreen ? 0.0 : lerpDouble(miniLeft, 0.0, t)!;
              final right = isFullscreen ? 0.0 : lerpDouble(miniRight, 0.0, t)!;
              final bottom =
                  isFullscreen ? 0.0 : lerpDouble(miniBottom, 0.0, t)!;
              final radius = isFullscreen ? 0.0 : lerpDouble(12.0, 0.0, t)!;
              final elevation = isFullscreen ? 0.0 : lerpDouble(8.0, 0.0, t)!;
              final offset = isFullscreen
                  ? Offset(0, _fullscreenDragDy * 0.45)
                  : Offset.zero;
              final scale = isFullscreen
                  ? (1.0 - _fullscreenDragDy / 900.0).clamp(0.9, 1.0)
                  : 1.0;

              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    top: top,
                    left: left,
                    right: right,
                    bottom: bottom,
                    child: Transform.translate(
                      offset: offset,
                      child: Transform.scale(
                        scale: scale,
                        child: Listener(
                          onPointerUp: (_) => _scheduleOrphanDragRecovery(),
                          onPointerCancel: (_) => _scheduleOrphanDragRecovery(),
                          child: Material(
                            type: t > 0.99
                                ? MaterialType.canvas
                                : MaterialType.card,
                            elevation: elevation,
                            color: Colors.transparent,
                            shadowColor: Colors.black.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(radius),
                            clipBehavior: t < 0.99 ? Clip.antiAlias : Clip.none,
                            child: widget.builder(
                              context,
                              t,
                              _handleDragUpdate,
                              _handleDragEnd,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
