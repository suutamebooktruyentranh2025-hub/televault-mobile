import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/video_player_preferences.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/widgets/readers/pro_video_controls_overlay.dart';

void main() {
  group('isInVideoSystemEdgeZone', () {
    test('detects bottom and top system gesture edges while allowing center', () {
      const size = Size(640, 360);
      expect(
        isInVideoSystemEdgeZone(
          localPosition: const Offset(320, 352),
          overlaySize: size,
          systemGestureInsets: EdgeInsets.zero,
        ),
        isTrue,
      );
      expect(
        isInVideoSystemEdgeZone(
          localPosition: const Offset(320, 10),
          overlaySize: size,
          systemGestureInsets: EdgeInsets.zero,
        ),
        isTrue,
      );
      expect(
        isInVideoSystemEdgeZone(
          localPosition: const Offset(320, 180),
          overlaySize: size,
          systemGestureInsets: EdgeInsets.zero,
        ),
        isFalse,
      );
    });

    test('expands exclusion zone when systemGestureInsets are larger', () {
      const size = Size(400, 800);
      expect(
        isInVideoSystemEdgeZone(
          localPosition: const Offset(200, 760),
          overlaySize: size,
          systemGestureInsets: const EdgeInsets.only(bottom: 48),
        ),
        isTrue,
      );
      expect(
        isInVideoSystemEdgeZone(
          localPosition: const Offset(200, 740),
          overlaySize: size,
          systemGestureInsets: const EdgeInsets.only(bottom: 48),
        ),
        isFalse,
      );
    });

    test('clamps guards on tiny heights so center gestures remain usable', () {
      const size = Size(200, 60);
      expect(
        isInVideoSystemEdgeZone(
          localPosition: const Offset(100, 30),
          overlaySize: size,
          systemGestureInsets: const EdgeInsets.only(top: 40, bottom: 40),
        ),
        isFalse,
      );
    });
  });

  group('ProVideoControlsOverlay YouTube-style edge & seek guards', () {
    late AppSettingsProvider settings;

    setUp(() async {
      settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);
    });

    Future<void> pumpOverlay(
      WidgetTester tester, {
      required ValueChanged<Duration> onSeek,
      Size size = const Size(360, 640),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppSettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: size,
                padding: EdgeInsets.zero,
                systemGestureInsets: EdgeInsets.zero,
              ),
              child: Scaffold(
                body: ProVideoControlsOverlay(
                  title: 'Test Movie',
                  state: const ProVideoPlaybackState(
                    playing: true,
                    buffering: false,
                    position: Duration(seconds: 20),
                    duration: Duration(seconds: 120),
                    buffered: Duration(seconds: 60),
                    volume: 100,
                    speed: 1.0,
                  ),
                  preferences: const VideoPlayerPreferences(
                    horizontalSwipeAction: VideoHorizontalSwipeAction.seek,
                  ),
                  onBack: () {},
                  onTogglePlay: () {},
                  onSeek: onSeek,
                  onVolumeChange: (_) {},
                  onSpeedChange: (_) {},
                  onPreferencesChanged: (_) {},
                  onSelectAudioTrack: (_) {},
                  onSelectSubtitleTrack: (_) {},
                  onToggleOrientation: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('ignores diagonal swipe-up starting from bottom edge',
        (tester) async {
      final seeks = <Duration>[];
      await pumpOverlay(tester, onSeek: seeks.add);

      // Simulate Home swipe starting near bottom center with diagonal drift.
      await tester.dragFrom(const Offset(180, 632), const Offset(80, -140));
      await tester.pump();

      expect(seeks, isEmpty);
    });

    testWidgets(
      'keeps seek bar well above bottom edge in immersive mode and ignores tap-on-track',
      (tester) async {
        final seeks = <Duration>[];
        await pumpOverlay(tester, onSeek: seeks.add);

        final sliderFinder = find.byKey(const ValueKey('video-pro-seek-slider'));
        expect(sliderFinder, findsOneWidget);

        final sliderRect = tester.getRect(sliderFinder);
        // Must sit cleanly above the OS bottom Home-swipe edge even when padding.bottom == 0.
        expect(640.0 - sliderRect.bottom, greaterThanOrEqualTo(44.0));

        // Tapping the middle of the track must NOT jump to 50% (slideOnly).
        await tester.tapAt(sliderRect.center);
        await tester.pump();
        expect(seeks, isEmpty);

        // Verify Slider uses slideOnly interaction mode.
        final slider = tester.widget<Slider>(sliderFinder);
        expect(slider.allowedInteraction, SliderInteraction.slideOnly);
      },
    );

    testWidgets('swipe up enters fullscreen and swipe down exits when vertical gesture is off',
        (tester) async {
      var upCount = 0;
      var downCount = 0;
      const size = Size(360, 640);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppSettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: ProVideoControlsOverlay(
                title: 'Test Movie',
                isFullscreen: false,
                state: const ProVideoPlaybackState(
                  playing: true,
                  buffering: false,
                  position: Duration(seconds: 20),
                  duration: Duration(seconds: 120),
                  buffered: Duration(seconds: 60),
                  volume: 100,
                  speed: 1.0,
                ),
                preferences: const VideoPlayerPreferences(
                  leftSwipeAction: VideoVerticalSwipeAction.off,
                  rightSwipeAction: VideoVerticalSwipeAction.off,
                ),
                onBack: () {},
                onTogglePlay: () {},
                onSeek: (_) {},
                onVolumeChange: (_) {},
                onSpeedChange: (_) {},
                onPreferencesChanged: (_) {},
                onSelectAudioTrack: (_) {},
                onSelectSubtitleTrack: (_) {},
                onToggleOrientation: () {},
                onSwipeUpFullscreen: () => upCount++,
                onSwipeDownExit: () => downCount++,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Swipe up from open video area enters fullscreen.
      await tester.dragFrom(const Offset(180, 200), const Offset(0, -110));
      await tester.pump();
      expect(upCount, 1);
      expect(downCount, 0);

      // Swipe down from open video area exits / minimizes.
      await tester.dragFrom(const Offset(180, 160), const Offset(0, 110));
      await tester.pump();
      expect(downCount, 1);

      // Bottom-edge swipe up must still be blocked by edge exclusion guard.
      await tester.dragFrom(const Offset(180, 632), const Offset(0, -120));
      await tester.pump(const Duration(seconds: 4));
      expect(upCount, 1);
    });

    testWidgets(
      'portrait 16:9 expanded overlay keeps Play/Pause tappable and exposes loop toggle',
      (tester) async {
        var toggled = 0;
        var prefs = const VideoPlayerPreferences();
        const size = Size(360, 640);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ChangeNotifierProvider<AppSettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topCenter,
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ProVideoControlsOverlay(
                      title: 'Expanded Portrait Video',
                      isFullscreen: false,
                      state: const ProVideoPlaybackState(
                        playing: false,
                        buffering: false,
                        position: Duration(seconds: 10),
                        duration: Duration(seconds: 120),
                        buffered: Duration(seconds: 40),
                        volume: 100,
                        speed: 1.0,
                      ),
                      preferences: prefs,
                      onBack: () {},
                      onTogglePlay: () => toggled++,
                      onSeek: (_) {},
                      onVolumeChange: (_) {},
                      onSpeedChange: (_) {},
                      onPreferencesChanged: (next) => prefs = next,
                      onSelectAudioTrack: (_) {},
                      onSelectSubtitleTrack: (_) {},
                      onToggleOrientation: () {},
                      onSwipeUpFullscreen: () {},
                      onSwipeDownExit: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Play/Pause button must receive taps inside the compact 16:9 box.
        final playBtn = find.byKey(const ValueKey('video-pro-play-pause-btn'));
        expect(playBtn, findsOneWidget);
        await tester.tap(playBtn);
        await tester.pump();
        expect(toggled, 1);

        // Open settings sheet and toggle Loop Video.
        await tester.tap(find.byKey(const ValueKey('video-pro-settings-btn')));
        await tester.pumpAndSettle();
        final loopSwitch = find.byKey(const ValueKey('video-pro-loop-switch'));
        await tester.ensureVisible(loopSwitch);
        await tester.pump();
        await tester.tap(loopSwitch);
        await tester.pumpAndSettle();
        expect(prefs.loopVideo, isTrue);
      },
    );
  });
}
