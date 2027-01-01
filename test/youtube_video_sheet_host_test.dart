import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/screens/readers/video_player_screen.dart';
import 'package:televault/widgets/readers/youtube_video_sheet_host.dart';

void main() {
  group('computeSheetSettleTarget', () {
    test('honors fast flick velocity regardless of partial position', () {
      expect(
        computeSheetSettleTarget(
          currentProgress: 0.9,
          velocityDy: 700,
          wasExpanded: true,
        ),
        0.0,
      );
      expect(
        computeSheetSettleTarget(
          currentProgress: 0.1,
          velocityDy: -700,
          wasExpanded: false,
        ),
        1.0,
      );
    });

    test('snaps by progress threshold when velocity is low', () {
      expect(
        computeSheetSettleTarget(
          currentProgress: 0.5,
          velocityDy: 0,
          wasExpanded: true,
        ),
        0.0,
      );
      expect(
        computeSheetSettleTarget(
          currentProgress: 0.8,
          velocityDy: 0,
          wasExpanded: true,
        ),
        1.0,
      );
      expect(
        computeSheetSettleTarget(
          currentProgress: 0.35,
          velocityDy: 0,
          wasExpanded: false,
        ),
        1.0,
      );
      expect(
        computeSheetSettleTarget(
          currentProgress: 0.1,
          velocityDy: 0,
          wasExpanded: false,
        ),
        0.0,
      );
    });
  });

  testWidgets('tracks drag smoothly and calls onMinimize / onExpand',
      (tester) async {
    var mode = VideoPresentationMode.expanded;
    double latestProgress = 1.0;
    late ValueChanged<double> dragUpdate;
    late ValueChanged<double> dragEnd;
    var minimized = 0;
    var expanded = 0;

    Future<void> pumpHost() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                YouTubeVideoSheetHost(
                  mode: mode,
                  compact: true,
                  onMinimize: () {
                    minimized++;
                    mode = VideoPresentationMode.mini;
                  },
                  onExpand: () {
                    expanded++;
                    mode = VideoPresentationMode.expanded;
                  },
                  onEnterFullscreen: () {},
                  onExitFullscreen: () {},
                  builder: (_, progress, onUpdate, onEnd) {
                    latestProgress = progress;
                    dragUpdate = onUpdate;
                    dragEnd = onEnd;
                    return const ColoredBox(color: Colors.black);
                  },
                ),
              ],
            ),
          ),
        ),
      );
    }

    await pumpHost();
    expect(latestProgress, 1.0);

    // Drag partway down: progress must smoothly interpolate between 0 and 1.
    dragUpdate(200);
    await tester.pump();
    expect(latestProgress, greaterThan(0.0));
    expect(latestProgress, lessThan(1.0));

    // Flick down and settle -> calls onMinimize and animates to 0.0.
    dragEnd(600);
    await tester.pumpAndSettle();
    expect(minimized, 1);
    expect(latestProgress, 0.0);

    // Drag partway up from mini -> intermediate progress.
    await pumpHost();
    dragUpdate(-220);
    await tester.pump();
    expect(latestProgress, greaterThan(0.0));
    expect(latestProgress, lessThan(1.0));

    dragEnd(-600);
    await tester.pumpAndSettle();
    expect(expanded, 1);
    expect(latestProgress, 1.0);
  });

  group('computeVideoSheetMetrics', () {
    test('never throws ArgumentError at mini height or extreme bounds', () {
      const cases = [
        (maxW: 360.0, maxH: 64.0, topPadding: 24.0, expandProgress: 0.0),
        (maxW: 360.0, maxH: 200.0, topPadding: 24.0, expandProgress: 0.5),
        (maxW: 390.0, maxH: 844.0, topPadding: 44.0, expandProgress: 1.0),
        (maxW: 80.0, maxH: 30.0, topPadding: 0.0, expandProgress: 0.0),
        (maxW: 0.0, maxH: 0.0, topPadding: 0.0, expandProgress: 0.5),
      ];

      for (final c in cases) {
        final m = computeVideoSheetMetrics(
          maxW: c.maxW,
          maxH: c.maxH,
          topPadding: c.topPadding,
          expandProgress: c.expandProgress,
        );
        expect(m.videoW.isFinite, isTrue);
        expect(m.videoH.isFinite, isTrue);
        expect(m.videoW, inInclusiveRange(0.0, c.maxW));
        expect(m.videoH, inInclusiveRange(0.0, c.maxH));
        expect(m.detailsTop.isFinite, isTrue);
      }
    });
  });

  testWidgets('YouTubeVideoSheetHost renders cleanly on tiny split-screen bounds in mini mode',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 200,
          height: 120,
          child: Stack(
            children: [
              YouTubeVideoSheetHost(
                mode: VideoPresentationMode.mini,
                compact: true,
                onMinimize: () {},
                onExpand: () {},
                onEnterFullscreen: () {},
                onExitFullscreen: () {},
                builder: (_, progress, __, ___) {
                  return const SizedBox.expand(
                    key: ValueKey('mini-child'),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('mini-child')), findsOneWidget);
  });

  testWidgets(
      'preserves child State across expanded, fullscreen, and mini transitions',
      (tester) async {
    var initCount = 0;
    var disposeCount = 0;

    Widget buildHost(VideoPresentationMode mode) {
      return MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              YouTubeVideoSheetHost(
                mode: mode,
                compact: true,
                onMinimize: () {},
                onExpand: () {},
                onEnterFullscreen: () {},
                onExitFullscreen: () {},
                builder: (_, __, ___, ____) {
                  return _LifecycleProbeChild(
                    key: const ValueKey('video-session-probe'),
                    onInit: () => initCount++,
                    onDispose: () => disposeCount++,
                  );
                },
              ),
            ],
          ),
        ),
      );
    }

    for (final mode in const [
      VideoPresentationMode.expanded,
      VideoPresentationMode.fullscreen,
      VideoPresentationMode.expanded,
      VideoPresentationMode.mini,
      VideoPresentationMode.expanded,
    ]) {
      await tester.pumpWidget(buildHost(mode));
      await tester.pumpAndSettle();
    }

    expect(initCount, 1);
    expect(disposeCount, 0);
  });

  testWidgets('allows taps to pass through outside mini player bar',
      (tester) async {
    var behindTapped = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                top: 40,
                left: 40,
                child: ElevatedButton(
                  key: const ValueKey('behind-mini-button'),
                  onPressed: () => behindTapped = true,
                  child: const Text('Behind'),
                ),
              ),
              YouTubeVideoSheetHost(
                mode: VideoPresentationMode.mini,
                compact: true,
                onMinimize: () {},
                onExpand: () {},
                onEnterFullscreen: () {},
                onExitFullscreen: () {},
                builder: (_, __, ___, ____) =>
                    const ColoredBox(color: Colors.black),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('behind-mini-button')));
    await tester.pump();
    expect(behindTapped, isTrue);
  });

  testWidgets(
      'settles cleanly when inner gesture detector unmounts mid-drag without onDragEnd',
      (tester) async {
    var mode = VideoPresentationMode.expanded;
    double latestProgress = 1.0;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          return MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  YouTubeVideoSheetHost(
                    mode: mode,
                    compact: true,
                    onMinimize: () =>
                        setState(() => mode = VideoPresentationMode.mini),
                    onExpand: () =>
                        setState(() => mode = VideoPresentationMode.expanded),
                    onEnterFullscreen: () {},
                    onExitFullscreen: () {},
                    builder: (_, progress, onUpdate, __) {
                      latestProgress = progress;
                      // Simulate ProVideoControlsOverlay unmounting below t=0.65
                      // without firing onDragEnd.
                      if (progress > 0.65) {
                        return GestureDetector(
                          key: const ValueKey('ephemeral-drag-child'),
                          behavior: HitTestBehavior.opaque,
                          onVerticalDragUpdate: (d) => onUpdate(d.delta.dy),
                          child: const ColoredBox(color: Colors.black),
                        );
                      }
                      return const ColoredBox(color: Colors.black);
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    final gesture = await tester.startGesture(const Offset(200, 200));
    await gesture.moveBy(const Offset(0, 120));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 180));
    await tester.pump();
    expect(latestProgress, lessThan(0.65));

    // Releasing the pointer triggers orphan drag recovery.
    await gesture.up();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(mode, VideoPresentationMode.mini);
    expect(latestProgress, 0.0);
  });

  testWidgets(
      'real continuous pointer drag settles expanded -> mini and mini -> expanded',
      (tester) async {
    var mode = VideoPresentationMode.expanded;
    double latestProgress = 1.0;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          return MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  YouTubeVideoSheetHost(
                    mode: mode,
                    compact: true,
                    onMinimize: () =>
                        setState(() => mode = VideoPresentationMode.mini),
                    onExpand: () =>
                        setState(() => mode = VideoPresentationMode.expanded),
                    onEnterFullscreen: () {},
                    onExitFullscreen: () {},
                    builder: (_, progress, onUpdate, onEnd) {
                      latestProgress = progress;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragUpdate: (d) => onUpdate(d.delta.dy),
                        onVerticalDragEnd: (d) =>
                            onEnd(d.velocity.pixelsPerSecond.dy),
                        child: const ColoredBox(color: Colors.black),
                      );
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    // Drag down across t = 1.0 -> 0.5 -> 0.1 -> release
    final downGesture = await tester.startGesture(const Offset(200, 200));
    await downGesture.moveBy(const Offset(0, 150));
    await tester.pump();
    await downGesture.moveBy(const Offset(0, 180));
    await tester.pump();
    expect(latestProgress, greaterThan(0.0));
    expect(latestProgress, lessThan(1.0));
    await downGesture.moveBy(const Offset(0, 180));
    await tester.pump();
    await downGesture.up();
    await tester.pumpAndSettle();

    expect(mode, VideoPresentationMode.mini);
    expect(latestProgress, 0.0);

    // Drag back up from mini bar across thresholds -> release
    final upGesture = await tester.startGesture(const Offset(200, 500));
    await upGesture.moveBy(const Offset(0, -150));
    await tester.pump();
    await upGesture.moveBy(const Offset(0, -180));
    await tester.pump();
    await upGesture.moveBy(const Offset(0, -180));
    await tester.pump();
    await upGesture.up();
    await tester.pumpAndSettle();

    expect(mode, VideoPresentationMode.expanded);
    expect(latestProgress, 1.0);
  });
}

class _LifecycleProbeChild extends StatefulWidget {
  const _LifecycleProbeChild({
    super.key,
    required this.onInit,
    required this.onDispose,
  });

  final VoidCallback onInit;
  final VoidCallback onDispose;

  @override
  State<_LifecycleProbeChild> createState() => _LifecycleProbeChildState();
}

class _LifecycleProbeChildState extends State<_LifecycleProbeChild> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(color: Colors.black);
  }
}
