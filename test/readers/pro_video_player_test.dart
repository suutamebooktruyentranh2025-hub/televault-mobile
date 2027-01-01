import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/video_player_preferences.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/widgets/readers/pro_video_controls_overlay.dart';

import '../helpers/test_db.dart';

Widget buildOverlayHarness({
  required VideoPlayerPreferences prefs,
  required ValueChanged<VideoPlayerPreferences> onPrefsChanged,
  required ValueChanged<Duration> onSeek,
  required ValueChanged<double> onVolumeChange,
  VoidCallback? onTogglePlay,
  VoidCallback? onBack,
  VoidCallback? onRotate,
  bool isEncrypted = false,
  ProVideoPlaybackState state = const ProVideoPlaybackState(
    playing: true,
    buffering: false,
    position: Duration(seconds: 30),
    duration: Duration(minutes: 5),
    buffered: Duration(minutes: 1),
    volume: 60,
    speed: 1.0,
    audioTracks: [
      ProVideoTrackOption(id: 'a1', label: 'Vietnamese (AAC)'),
      ProVideoTrackOption(id: 'a2', label: 'English (AC3)'),
    ],
    activeAudioId: 'a1',
    subtitleTracks: [
      ProVideoTrackOption(id: 's1', label: 'Tiếng Việt'),
    ],
    activeSubtitleId: null,
  ),
  Size size = const Size(640, 360),
  double textScale = 1.0,
  VoidCallback? onSwipeDownExit,
}) {
  final settings = AppSettingsProvider()..setLocale(AppLocale.vi);
  return ChangeNotifierProvider<AppSettingsProvider>.value(
    value: settings,
    child: MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SizedBox(
            width: size.width,
            height: size.height,
            child: () {
              var currentPrefs = prefs;
              return StatefulBuilder(
                builder: (context, setState) {
                  return ProVideoControlsOverlay(
                    title: 'Ky_Niem_Da_Lat_4K.mp4',
                    isEncrypted: isEncrypted,
                    state: state,
                    preferences: currentPrefs,
                    onBack: onBack ?? () {},
                    onTogglePlay: onTogglePlay ?? () {},
                    onSeek: onSeek,
                    onVolumeChange: onVolumeChange,
                    onSpeedChange: (speed) {
                      currentPrefs = currentPrefs.copyWith(playbackSpeed: speed);
                      onPrefsChanged(currentPrefs);
                      setState(() {});
                    },
                    onPreferencesChanged: (next) {
                      currentPrefs = next;
                      onPrefsChanged(next);
                      setState(() {});
                    },
                    onSelectAudioTrack: (_) {},
                    onSelectSubtitleTrack: (_) {},
                    onToggleOrientation: onRotate ?? () {},
                    onSwipeDownExit: onSwipeDownExit,
                  );
                },
              );
            }(),
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('VideoPlayerPreferences defaults and IndexDb round-trip', () async {
    sqfliteFfiInit();
    final dbPath = nextTestDbPath();
    final db = await IndexDb.open(databaseFactoryFfi, dbPath);
    try {
      final defaults = await db.getVideoPlayerPreferences();
      expect(defaults.holdAction, VideoHoldGestureAction.speed2x);
      expect(defaults.doubleTapAction, VideoDoubleTapAction.togglePlayPause);
      expect(defaults.brightnessGesture, isFalse);
      expect(defaults.volumeGesture, isFalse);
      expect(defaults.seekGesture, isTrue);
      expect(defaults.doubleTapSeek, isFalse);
      expect(defaults.seekStepSeconds, 10);
      expect(defaults.playbackSpeed, 1.0);
      expect(defaults.fitMode, VideoFitMode.contain);

      final custom = defaults.copyWith(
        holdAction: VideoHoldGestureAction.togglePlayPause,
        doubleTapAction: VideoDoubleTapAction.seek,
        leftSwipeAction: VideoVerticalSwipeAction.volume,
        rightSwipeAction: VideoVerticalSwipeAction.brightness,
        seekStepSeconds: 15,
        playbackSpeed: 1.5,
        fitMode: VideoFitMode.cover,
      );
      await db.setVideoPlayerPreferences(custom);
      expect(await db.getVideoPlayerPreferences(), custom);

      final emptyJson = VideoPlayerPreferences.fromJson(const {});
      expect(emptyJson.holdAction, VideoHoldGestureAction.speed2x);
      expect(
        emptyJson.effectiveDoubleTapAction,
        VideoDoubleTapAction.togglePlayPause,
      );

      // Legacy bool JSON backward compatibility.
      final legacy = VideoPlayerPreferences.fromJson(const {
        'brightnessGesture': true,
        'volumeGesture': false,
        'seekGesture': false,
        'doubleTapSeek': true,
      });
      expect(legacy.effectiveLeftSwipeAction, VideoVerticalSwipeAction.brightness);
      expect(legacy.effectiveRightSwipeAction, VideoVerticalSwipeAction.off);
      expect(legacy.effectiveHorizontalSwipeAction, VideoHorizontalSwipeAction.off);
      expect(legacy.effectiveDoubleTapAction, VideoDoubleTapAction.seek);
      expect(legacy.holdAction, VideoHoldGestureAction.speed2x);
    } finally {
      await db.close();
      await deleteTestDb(dbPath);
    }
  });

  testWidgets(
    'default prefs ignore vertical swipes, double-tap toggles play/pause, and hold speeds up to 2x',
    (tester) async {
      final seeks = <Duration>[];
      final volumes = <double>[];
      var toggleCount = 0;
      var prefs = const VideoPlayerPreferences();

      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: prefs,
          onPrefsChanged: (next) => prefs = next,
          onSeek: seeks.add,
          onVolumeChange: volumes.add,
          onTogglePlay: () => toggleCount++,
        ),
      );
      await tester.pump();

      // Vertical drag on right side (volume) -> ignored
      await tester.dragFrom(const Offset(500, 200), const Offset(0, -100));
      await tester.pump();
      expect(volumes, isEmpty);
      expect(find.textContaining('Âm lượng'), findsNothing);

      // Vertical drag on left side (brightness) -> ignored
      await tester.dragFrom(const Offset(120, 200), const Offset(0, 100));
      await tester.pump();
      expect(find.textContaining('Ánh sáng'), findsNothing);

      // Double-tap -> toggles play/pause (YouTube-style default)
      await tester.tapAt(const Offset(500, 180));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(500, 180));
      await tester.pumpAndSettle();
      expect(toggleCount, 1);
      expect(seeks, isEmpty);

      // Long-press hold -> speeds up to 2.0x and restores 1.0x on release
      final hold = await tester.startGesture(const Offset(180, 120));
      await tester.pump(const Duration(milliseconds: 600));
      expect(prefs.playbackSpeed, 2.0);
      expect(find.byKey(const ValueKey('video-pro-hold-pill')), findsOneWidget);
      await hold.up();
      await tester.pumpAndSettle();
      expect(prefs.playbackSpeed, 1.0);
      expect(find.byKey(const ValueKey('video-pro-hold-pill')), findsNothing);
    },
  );

  testWidgets('short landscape settings scroll inside display cutouts', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 300);
    tester.view.padding = const FakeViewPadding(left: 48, right: 20, bottom: 16);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildOverlayHarness(
      prefs: const VideoPlayerPreferences(),
      size: const Size(640, 300),
      onPrefsChanged: (_) {},
      onSeek: (_) {},
      onVolumeChange: (_) {},
    ));
    await tester.tap(find.byKey(const ValueKey('video-pro-settings-btn')));
    await tester.pumpAndSettle();
    final sheet = tester.getRect(find.byType(BottomSheet));
    expect(sheet.left, greaterThanOrEqualTo(48));
    expect(sheet.right, lessThanOrEqualTo(620));
    final last = find.text('Tiếng Việt');
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    final close = find.byIcon(Icons.close_rounded);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings reflow on rotation and keep close reachable', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    var prefs = const VideoPlayerPreferences();
    await tester.pumpWidget(buildOverlayHarness(
      prefs: prefs,
      size: const Size(390, 844),
      onPrefsChanged: (value) => prefs = value,
      onSeek: (_) {},
      onVolumeChange: (_) {},
    ));
    await tester.tap(find.byKey(const ValueKey('video-pro-settings-btn')));
    await tester.pumpAndSettle();
    final hold = find.byKey(const ValueKey('video-pro-gesture-hold'));
    final speed = find.byKey(const ValueKey('video-pro-speed-1.5'));
    final bgSwitch = find.byKey(const ValueKey('video-pro-bg-playback-switch'));
    final loopSwitch = find.byKey(const ValueKey('video-pro-loop-switch'));
    final fit = find.byKey(const ValueKey('video-pro-fit-cover'));
    final close = find.byIcon(Icons.close_rounded);
    expect(tester.getTopLeft(bgSwitch).dy, greaterThan(tester.getBottomLeft(speed).dy));
    expect(tester.getTopLeft(loopSwitch).dy, greaterThan(tester.getBottomLeft(bgSwitch).dy));
    expect(tester.getTopLeft(fit).dy, greaterThan(tester.getBottomLeft(loopSwitch).dy));
    expect(tester.getTopLeft(hold).dy, greaterThan(tester.getBottomLeft(speed).dy));
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(hold).dx, greaterThan(tester.getTopRight(speed).dx));
    expect(tester.getSize(find.byType(BottomSheet)).height, greaterThan(330));
    await tester.tap(speed);
    await tester.pumpAndSettle();
    expect(prefs.playbackSpeed, 1.5);
    await tester.ensureVisible(find.byKey(const ValueKey('video-pro-fit-cover')));
    expect(close.hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(speed).selected, isTrue);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'settings sheet enables brightness/volume gestures and updates speed & fit mode',
    (tester) async {
      final volumes = <double>[];
      var prefs = const VideoPlayerPreferences();

      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: prefs,
          onPrefsChanged: (next) => prefs = next,
          onSeek: (_) {},
          onVolumeChange: volumes.add,
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('video-pro-settings-btn')));
      await tester.pumpAndSettle();

      // Select Brightness for left swipe via dropdown
      final leftDd = find.byKey(const ValueKey('video-pro-gesture-left-swipe'));
      await tester.ensureVisible(leftDd);
      await tester.tap(leftDd);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ánh sáng').last);
      await tester.pumpAndSettle();

      // Select Volume for right swipe via dropdown
      final rightDd = find.byKey(const ValueKey('video-pro-gesture-right-swipe'));
      await tester.ensureVisible(rightDd);
      await tester.tap(rightDd);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Âm lượng').last);
      await tester.pumpAndSettle();

      final speedChip = find.byKey(const ValueKey('video-pro-speed-1.5'));
      await tester.ensureVisible(speedChip);
      await tester.tap(speedChip);
      await tester.pump();
      final fitChip = find.byKey(const ValueKey('video-pro-fit-cover'));
      await tester.ensureVisible(fitChip);
      await tester.tap(fitChip);
      await tester.pump();

      expect(prefs.brightnessGesture, isTrue);
      expect(prefs.volumeGesture, isTrue);
      expect(prefs.playbackSpeed, 1.5);
      expect(prefs.fitMode, VideoFitMode.cover);

      // Close sheet
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();

      // Now vertical drag on right side changes volume
      await tester.dragFrom(const Offset(500, 220), const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(volumes, isNotEmpty);
    },
  );

  testWidgets(
    'screen lock hides controls, blocks double-tap, and unlocks via pill',
    (tester) async {
      final seeks = <Duration>[];
      var toggleCount = 0;
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(),
          onPrefsChanged: (_) {},
          onSeek: seeks.add,
          onVolumeChange: (_) {},
          onTogglePlay: () => toggleCount++,
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('video-pro-lock-btn')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('video-pro-settings-btn')),
        findsNothing,
      );

      // Double-tap while locked must NOT toggle play/pause or seek
      await tester.tapAt(const Offset(500, 180));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(500, 180));
      await tester.pump();
      expect(toggleCount, 0);
      expect(seeks, isEmpty);

      // Unlock pill visible and tapping it restores controls
      final unlockBtn = find.byKey(const ValueKey('video-pro-unlock-btn'));
      expect(unlockBtn, findsOneWidget);
      await tester.tap(unlockBtn);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('video-pro-settings-btn')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'renders without RenderFlex overflow at 360x640 and 640x360 (1.2x text scale)',
    (tester) async {
      for (final size in const [Size(360, 640), Size(640, 360)]) {
        await tester.pumpWidget(
          buildOverlayHarness(
            prefs: const VideoPlayerPreferences(),
            onPrefsChanged: (_) {},
            onSeek: (_) {},
            onVolumeChange: (_) {},
            isEncrypted: true,
            size: size,
            textScale: 1.2,
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Overflow at $size with 1.2x text scale',
        );
      }
    },
  );

  testWidgets(
    'settings sheet inherits active light and dark app themes instead of forcing dark',
    (tester) async {
      for (final scheme in [
        CrawlerTheme.lightColorScheme,
        CrawlerTheme.darkColorScheme,
      ]) {
        final settings = AppSettingsProvider()..setLocale(AppLocale.vi);
        await tester.pumpWidget(
          ChangeNotifierProvider<AppSettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              key: ValueKey(scheme.brightness),
              theme: ThemeData(colorScheme: scheme, useMaterial3: true),
              home: Scaffold(
                backgroundColor: Colors.black,
                body: ProVideoControlsOverlay(
                  title: 'ThemeTest.mp4',
                  state: const ProVideoPlaybackState(
                    playing: true,
                    buffering: false,
                    position: Duration.zero,
                    duration: Duration(minutes: 2),
                    buffered: Duration.zero,
                    volume: 50,
                    speed: 1.0,
                  ),
                  preferences: const VideoPlayerPreferences(),
                  onBack: () {},
                  onTogglePlay: () {},
                  onSeek: (_) {},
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
        );
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('video-pro-settings-btn')));
        await tester.pumpAndSettle();

        final sheetCtx = tester.element(
          find.byKey(const ValueKey('video-pro-gesture-hold')),
        );
        final sheetTheme = Theme.of(sheetCtx);
        expect(sheetTheme.brightness, scheme.brightness);
        expect(sheetTheme.colorScheme.surface, scheme.surface);

        final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
        expect(sheet.backgroundColor, scheme.surface);

        Navigator.of(sheetCtx).pop();
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'horizontal scrub shows bottom timeline strip with delta and ignores micro-drag under deadzone',
    (tester) async {
      final seeks = <Duration>[];
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(),
          onPrefsChanged: (_) {},
          onSeek: seeks.add,
          onVolumeChange: (_) {},
        ),
      );
      await tester.pump();

      // Micro drag (< 12px deadzone) does not trigger scrub strip or seek.
      await tester.dragFrom(const Offset(320, 180), const Offset(8, 0));
      await tester.pumpAndSettle();
      expect(seeks, isEmpty);
      expect(find.byKey(const ValueKey('video-pro-scrub-bar')), findsNothing);

      // Real horizontal drag commits seek on release without showing any scrub popup.
      final gesture = await tester.startGesture(const Offset(260, 120));
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(90, 0));
      await tester.pump();
      expect(find.byKey(const ValueKey('video-pro-scrub-bar')), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(seeks, isNotEmpty);
      expect(find.byKey(const ValueKey('video-pro-scrub-bar')), findsNothing);
    },
  );

  testWidgets(
    'double-tap seeks silently without popup and right-strip drag uses side meter',
    (tester) async {
      final seeks = <Duration>[];
      final volumes = <double>[];
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(
            volumeGesture: true,
            doubleTapAction: VideoDoubleTapAction.seek,
          ),
          onPrefsChanged: (_) {},
          onSeek: seeks.add,
          onVolumeChange: volumes.add,
        ),
      );
      await tester.pump();

      // Rapid double-tap right seeks without showing the popup HUD.
      await tester.tapAt(const Offset(520, 180));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(520, 180));
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byKey(const ValueKey('video-pro-doubletap-hud')),
        findsNothing,
      );
      expect(seeks.length, 1);

      // Vertical drag on right 25% strip shows edge-anchored side meter.
      final volGesture = await tester.startGesture(const Offset(540, 220));
      await volGesture.moveBy(const Offset(0, -30));
      await tester.pump();
      await volGesture.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(find.byKey(const ValueKey('video-pro-side-meter')), findsOneWidget);
      await volGesture.up();
      await tester.pumpAndSettle();
      expect(volumes, isNotEmpty);
    },
  );

  testWidgets(
    'center 50% vertical swipe still exits fullscreen when side brightness/volume are enabled',
    (tester) async {
      var exitCount = 0;
      final volumes = <double>[];
      await tester.pumpWidget(
        buildOverlayHarness(
          size: const Size(640, 360),
          prefs: const VideoPlayerPreferences(
            leftSwipeAction: VideoVerticalSwipeAction.brightness,
            rightSwipeAction: VideoVerticalSwipeAction.volume,
          ),
          onPrefsChanged: (_) {},
          onSeek: (_) {},
          onVolumeChange: volumes.add,
          onSwipeDownExit: () => exitCount++,
        ),
      );
      await tester.pump();

      // Center band (x=320 on width=640) must exit fullscreen instead of volume/brightness.
      await tester.dragFrom(const Offset(320, 120), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(exitCount, 1);
      expect(volumes, isEmpty);
      expect(find.byKey(const ValueKey('video-pro-side-meter')), findsNothing);
    },
  );

  testWidgets(
    'hold gesture supports togglePlayPause, pauseWhileHolding, and speed2x',
    (tester) async {
      // 1. Default holdAction: togglePlayPause
      var toggleCount = 0;
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(
            holdAction: VideoHoldGestureAction.togglePlayPause,
          ),
          onPrefsChanged: (_) {},
          onSeek: (_) {},
          onVolumeChange: (_) {},
          onTogglePlay: () => toggleCount++,
        ),
      );
      await tester.pump();
      final hold1 = await tester.startGesture(const Offset(180, 120));
      await tester.pump(const Duration(milliseconds: 600));
      expect(toggleCount, 1);
      expect(find.byKey(const ValueKey('video-pro-hold-pill')), findsOneWidget);
      await hold1.up();
      await tester.pumpAndSettle();
      expect(toggleCount, 1); // stays toggled

      // 2. pauseWhileHolding: pauses on hold, resumes on release
      toggleCount = 0;
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(
            holdAction: VideoHoldGestureAction.pauseWhileHolding,
          ),
          onPrefsChanged: (_) {},
          onSeek: (_) {},
          onVolumeChange: (_) {},
          onTogglePlay: () => toggleCount++,
        ),
      );
      await tester.pump();
      final hold2 = await tester.startGesture(const Offset(180, 120));
      await tester.pump(const Duration(milliseconds: 600));
      expect(toggleCount, 1);
      expect(find.byKey(const ValueKey('video-pro-hold-pill')), findsOneWidget);
      await hold2.up();
      await tester.pumpAndSettle();
      expect(toggleCount, 2); // resumed on release

      // 3. speed2x: speeds up to 2.0x while holding, restores previous speed on release
      var speedPrefs = const VideoPlayerPreferences(
        holdAction: VideoHoldGestureAction.speed2x,
      );
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: speedPrefs,
          onPrefsChanged: (next) => speedPrefs = next,
          onSeek: (_) {},
          onVolumeChange: (_) {},
        ),
      );
      await tester.pump();
      final hold3 = await tester.startGesture(const Offset(180, 120));
      await tester.pump(const Duration(milliseconds: 600));
      expect(speedPrefs.playbackSpeed, 2.0);
      expect(find.byKey(const ValueKey('video-pro-hold-pill')), findsOneWidget);
      await hold3.up();
      await tester.pumpAndSettle();
      expect(speedPrefs.playbackSpeed, 1.0);
      expect(find.byKey(const ValueKey('video-pro-hold-pill')), findsNothing);
    },
  );

  testWidgets(
    'hold and swipe down locks 2x speed and second hold and swipe down restores normal speed',
    (tester) async {
      var speedPrefs = const VideoPlayerPreferences(
        holdAction: VideoHoldGestureAction.speed2x,
      );
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: speedPrefs,
          onPrefsChanged: (next) => speedPrefs = next,
          onSeek: (_) {},
          onVolumeChange: (_) {},
        ),
      );
      await tester.pump();

      // First hold + swipe down -> lock 2.0x after release.
      final g1 = await tester.startGesture(const Offset(320, 120));
      await tester.pump(const Duration(milliseconds: 600));
      expect(speedPrefs.playbackSpeed, 2.0);
      await g1.moveBy(const Offset(0, 80));
      await tester.pump();
      await g1.up();
      await tester.pumpAndSettle();
      expect(speedPrefs.playbackSpeed, 2.0);

      // Second hold + swipe down -> restore 1.0x after release.
      final g2 = await tester.startGesture(const Offset(320, 120));
      await tester.pump(const Duration(milliseconds: 600));
      await g2.moveBy(const Offset(0, 80));
      await tester.pump();
      await g2.up();
      await tester.pumpAndSettle();
      expect(speedPrefs.playbackSpeed, 1.0);
    },
  );
}
