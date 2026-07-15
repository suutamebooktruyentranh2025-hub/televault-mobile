import 'package:flutter/material.dart';

/// Shared pulsing animation provider for skeleton loading placeholders.
final class AppSkeletonPulse extends StatefulWidget {
  const AppSkeletonPulse({
    super.key,
    required this.builder,
  });

  final Widget Function(BuildContext context, Color skeletonColor) builder;

  @override
  State<AppSkeletonPulse> createState() => _AppSkeletonPulseState();
}

final class _AppSkeletonPulseState extends State<AppSkeletonPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  bool _animationsEnabled = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = !MediaQuery.disableAnimationsOf(context);
    if (enabled == _animationsEnabled && (_controller.isAnimating || !enabled)) {
      return;
    }
    _animationsEnabled = enabled;
    if (enabled) {
      if (!_controller.isAnimating) {
        _controller.repeat(reverse: true);
      }
    } else {
      _controller
        ..stop()
        ..value = 0.5;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? _) {
        final Color color = Color.lerp(
          cs.surfaceContainerHighest.withValues(alpha: 0.55),
          cs.surfaceContainerHighest.withValues(alpha: 0.95),
          _controller.value,
        )!;
        return widget.builder(context, color);
      },
    );
  }
}

/// Rounded placeholder box used inside skeleton loading states.
final class AppSkeletonBox extends StatelessWidget {
  const AppSkeletonBox({
    super.key,
    this.width,
    required this.height,
    required this.color,
    this.borderRadius = 6,
  });

  final double? width;
  final double height;
  final Color color;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(borderRadius),
        ),
      ),
    );
  }
}

/// Compact list skeleton for active loading states.
final class AppListSkeleton extends StatelessWidget {
  const AppListSkeleton({super.key, this.itemCount = 5});

  final int itemCount;

  @override
  Widget build(BuildContext context) {
    return AppSkeletonPulse(
      builder: (BuildContext context, Color skeletonColor) {
        return ListView.builder(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          itemCount: itemCount,
          itemBuilder: (BuildContext context, int index) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: <Widget>[
                  AppSkeletonBox(
                    width: 38,
                    height: 38,
                    color: skeletonColor,
                    borderRadius: 10,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        AppSkeletonBox(
                          width: index.isEven ? 200 : 150,
                          height: 14,
                          color: skeletonColor,
                        ),
                        const SizedBox(height: 6),
                        AppSkeletonBox(
                          width: 100,
                          height: 11,
                          color: skeletonColor,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
