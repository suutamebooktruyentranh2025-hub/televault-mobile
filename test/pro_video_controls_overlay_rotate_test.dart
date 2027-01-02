import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/video_player_preferences.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/widgets/readers/pro_video_controls_overlay.dart';

void main() {
  const sampleState = ProVideoPlaybackState(
    playing: true,
    buffering: false,
    position: Duration(seconds: 12),
    duration: Duration(minutes: 3),
    buffered: Duration(seconds: 40),
    volume: 100,
    speed: 1.0,
  );

  late AppSettingsProvider settings;

  setUp(() async {
    settings = AppSettingsProvider();
    await settings.setLocale(AppLocale.vi);
  });

  Future<void> pumpOverlay(
    WidgetTester tester, {
    required bool isFullscreen,
    required VoidCallback onToggleOrientation,
    VoidCallback? onRotateOrientation,
    VoidCallback? onSwipeDownExit,
  }) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppSettingsProvider>.value(
        value: settings,
        child: MaterialApp(
          home: Scaffold(
            body: ProVideoControlsOverlay(
              title: 'Vertical Clip',
              isFullscreen: isFullscreen,
              state: sampleState,
              preferences: const VideoPlayerPreferences(),
              onBack: () {},
              onTogglePlay: () {},
              onSeek: (_) {},
              onVolumeChange: (_) {},
              onSpeedChange: (_) {},
              onPreferencesChanged: (_) {},
              onSelectAudioTrack: (_) {},
              onSelectSubtitleTrack: (_) {},
              onToggleOrientation: onToggleOrientation,
              onRotateOrientation: onRotateOrientation,
              onSwipeDownExit: onSwipeDownExit,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'Shows rotate button alongside exit fullscreen and invokes only onRotateOrientation at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var rotateCalls = 0;
      var exitCalls = 0;

      await pumpOverlay(
        tester,
        isFullscreen: true,
        onToggleOrientation: () => exitCalls++,
        onRotateOrientation: () => rotateCalls++,
        onSwipeDownExit: () {},
      );

      final rotateBtn = find.byKey(const ValueKey('video-pro-rotate-btn'));
      expect(rotateBtn, findsOneWidget);
      expect(find.byIcon(Icons.fullscreen_exit_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(rotateBtn);
      await tester.pump();
      expect(rotateCalls, 1);
      expect(exitCalls, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Hides rotate button when not fullscreen', (tester) async {
    await pumpOverlay(
      tester,
      isFullscreen: false,
      onToggleOrientation: () {},
      onRotateOrientation: () {},
      onSwipeDownExit: () {},
    );

    expect(find.byKey(const ValueKey('video-pro-rotate-btn')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hides rotate button when onRotateOrientation is null',
      (tester) async {
    await pumpOverlay(
      tester,
      isFullscreen: true,
      onToggleOrientation: () {},
      onRotateOrientation: null,
    );

    expect(find.byKey(const ValueKey('video-pro-rotate-btn')), findsNothing);
    expect(find.byIcon(Icons.screen_rotation_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
