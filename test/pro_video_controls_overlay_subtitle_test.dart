import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/video_player_preferences.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/widgets/readers/pro_video_controls_overlay.dart';

void main() {
  late AppSettingsProvider settings;

  setUp(() async {
    settings = AppSettingsProvider();
    await settings.setLocale(AppLocale.en);
  });

  Future<void> pumpOverlay(
    WidgetTester tester, {
    required ProVideoPlaybackState state,
    required ValueChanged<String?> onSelectSubtitleTrack,
    VideoPlayerPreferences preferences = const VideoPlayerPreferences(),
    ValueChanged<VideoPlayerPreferences>? onPreferencesChanged,
  }) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppSettingsProvider>.value(
        value: settings,
        child: MaterialApp(
          home: Scaffold(
            body: ProVideoControlsOverlay(
              title: 'Sample Video',
              state: state,
              preferences: preferences,
              onBack: () {},
              onTogglePlay: () {},
              onSeek: (_) {},
              onVolumeChange: (_) {},
              onSpeedChange: (_) {},
              onPreferencesChanged: onPreferencesChanged ?? (_) {},
              onSelectAudioTrack: (_) {},
              onSelectSubtitleTrack: onSelectSubtitleTrack,
              onToggleOrientation: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('updates subtitle font and size with live cinema preview',
      (tester) async {
    var prefs = const VideoPlayerPreferences();
    const state = ProVideoPlaybackState(
      playing: true,
      buffering: false,
      position: Duration(seconds: 5),
      duration: Duration(minutes: 2),
      buffered: Duration(seconds: 20),
      volume: 100,
      speed: 1.0,
    );

    await pumpOverlay(
      tester,
      state: state,
      preferences: prefs,
      onSelectSubtitleTrack: (_) {},
      onPreferencesChanged: (next) => prefs = next,
    );

    await tester.tap(find.byTooltip('Playback settings'));
    await tester.pumpAndSettle();

    final fontDropdown = find.byKey(const ValueKey('video-sub-font-dropdown'));
    await tester.ensureVisible(fontDropdown);
    await tester.pump();
    await tester.tap(fontDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Barlow Condensed').last);
    await tester.pumpAndSettle();
    expect(prefs.subtitleFont, VideoSubtitleFont.barlowCondensed);

    final sizeChip = find.byKey(const ValueKey('video-sub-size-48'));
    await tester.ensureVisible(sizeChip);
    await tester.pump();
    await tester.tap(sizeChip);
    await tester.pumpAndSettle();
    expect(prefs.subtitleFontSize, 48.0);

    final previewFinder = find.text('Hello · Cinema subtitle preview');
    await tester.ensureVisible(previewFinder);
    await tester.pump();
    expect(previewFinder, findsOneWidget);
    final previewWidget = tester.widget<Text>(previewFinder);
    expect(previewWidget.style?.fontFamily, 'Barlow Condensed');
  });

  testWidgets('displays external subtitle chips, loading spinner, and Off toggle',
      (tester) async {
    String? selected = 'initial';
    final state = const ProVideoPlaybackState(
      playing: true,
      buffering: false,
      position: Duration(seconds: 5),
      duration: Duration(minutes: 2),
      buffered: Duration(seconds: 20),
      volume: 100,
      speed: 1.0,
      subtitleTracks: [
        ProVideoTrackOption(id: 'ext:msg:2', label: 'VI · SRT'),
        ProVideoTrackOption(id: 'ext:msg:3', label: 'EN · VTT'),
      ],
      activeSubtitleId: 'ext:msg:2',
      loadingSubtitleId: 'ext:msg:3',
    );

    await pumpOverlay(
      tester,
      state: state,
      onSelectSubtitleTrack: (id) => selected = id,
    );

    await tester.tap(find.byTooltip('Playback settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Subtitles'), findsOneWidget);
    final offChip = find.byKey(const ValueKey('video-subtitle-chip-off'));
    final enChip = find.byKey(const ValueKey('video-subtitle-chip-ext:msg:3'));
    expect(offChip, findsOneWidget);
    expect(find.text('VI · SRT'), findsOneWidget);
    expect(find.text('EN · VTT'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.ensureVisible(enChip);
    await tester.pump();
    await tester.tap(enChip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(selected, 'ext:msg:3');

    await tester.tap(find.byTooltip('Playback settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(offChip);
    await tester.pump();
    await tester.tap(offChip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(selected, isNull);
  });
}
