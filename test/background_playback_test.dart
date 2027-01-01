import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/video_player_preferences.dart';
import 'package:televault/services/readers/background_playback_platform.dart';
import 'package:televault/services/readers/device_media_controls_platform.dart';

void main() {
  group('VideoPlayerPreferences.backgroundPlayback', () {
    test('defaults to false and round-trips through JSON and copyWith', () {
      const defaults = VideoPlayerPreferences();
      expect(defaults.backgroundPlayback, isFalse);

      final enabled = defaults.copyWith(backgroundPlayback: true);
      expect(enabled.backgroundPlayback, isTrue);
      expect(enabled, isNot(defaults));

      final decoded = VideoPlayerPreferences.fromJson(enabled.toJson());
      expect(decoded, enabled);
      expect(decoded.hashCode, enabled.hashCode);

      final legacy = VideoPlayerPreferences.fromJson(const {
        'playbackSpeed': 1.5,
      });
      expect(legacy.backgroundPlayback, isFalse);
      expect(legacy.loopVideo, isFalse);
      expect(legacy.autoPlayNext, isTrue);
    });

    test('loopVideo defaults to false and round-trips through JSON and copyWith',
        () {
      const defaults = VideoPlayerPreferences();
      expect(defaults.loopVideo, isFalse);

      final looping = defaults.copyWith(loopVideo: true);
      expect(looping.loopVideo, isTrue);
      expect(looping, isNot(defaults));

      final decoded = VideoPlayerPreferences.fromJson(looping.toJson());
      expect(decoded, looping);
      expect(decoded.hashCode, looping.hashCode);
    });

    test('autoPlayNext defaults to true and round-trips through JSON and copyWith',
        () {
      const defaults = VideoPlayerPreferences();
      expect(defaults.autoPlayNext, isTrue);

      final disabled = defaults.copyWith(autoPlayNext: false);
      expect(disabled.autoPlayNext, isFalse);
      expect(disabled, isNot(defaults));

      final decoded = VideoPlayerPreferences.fromJson(disabled.toJson());
      expect(decoded, disabled);
      expect(decoded.hashCode, disabled.hashCode);
    });

    test('loopVideo and autoPlayNext are mutually exclusive', () {
      const defaults = VideoPlayerPreferences();
      expect(defaults.loopVideo, isFalse);
      expect(defaults.autoPlayNext, isTrue);

      final looping = defaults.copyWith(loopVideo: true);
      expect(looping.loopVideo, isTrue);
      expect(looping.autoPlayNext, isFalse);

      final backToAutoPlay = looping.copyWith(autoPlayNext: true);
      expect(backToAutoPlay.autoPlayNext, isTrue);
      expect(backToAutoPlay.loopVideo, isFalse);

      final bothOff = backToAutoPlay.copyWith(autoPlayNext: false);
      expect(bothOff.autoPlayNext, isFalse);
      expect(bothOff.loopVideo, isFalse);

      final loopOff = looping.copyWith(loopVideo: false);
      expect(loopOff.loopVideo, isFalse);
      expect(loopOff.autoPlayNext, isFalse);

      final legacyLoop = VideoPlayerPreferences.fromJson(const {
        'loopVideo': true,
      });
      expect(legacyLoop.loopVideo, isTrue);
      expect(legacyLoop.autoPlayNext, isFalse);

      final bothTrueJson = VideoPlayerPreferences.fromJson(const {
        'loopVideo': true,
        'autoPlayNext': true,
      });
      expect(bothTrueJson.loopVideo, isTrue);
      expect(bothTrueJson.autoPlayNext, isFalse);
    });
  });

  group('Native background playback configuration', () {
    test('AndroidManifest declares foreground mediaPlayback service and wake lock',
        () {
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(
        manifest,
        contains('android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK'),
      );
      expect(manifest, contains('android.permission.FOREGROUND_SERVICE'));
      expect(manifest, contains('android.permission.POST_NOTIFICATIONS'));
      expect(manifest, contains('android.permission.WAKE_LOCK'));
      expect(manifest, contains('.BackgroundMediaService'));
      expect(manifest, contains('android:foregroundServiceType="mediaPlayback"'));

      final service = File(
        'android/app/src/main/kotlin/com/televault/televault/BackgroundMediaService.kt',
      ).readAsStringSync();
      expect(service, contains('MediaSession'));
      expect(service, contains('Notification.MediaStyle'));
      expect(service, contains('EXTRA_OPEN_PLAYER'));
      expect(service, contains('PlaybackState'));
    });

    test('iOS Info.plist declares UIBackgroundModes audio', () {
      final plist = File('ios/Runner/Info.plist').readAsStringSync();
      expect(plist, contains('<key>UIBackgroundModes</key>'));
      expect(plist, contains('<string>audio</string>'));
    });
  });

  test('BackgroundPlaybackPlatform safely handles channel calls', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      BackgroundPlaybackPlatform.channel,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(BackgroundPlaybackPlatform.channel, null);
    });

    await BackgroundPlaybackPlatform.start(title: 'Test Song');
    await BackgroundPlaybackPlatform.stop();
    // On desktop test runner (macOS), platform guard skips native calls cleanly.
    if (Platform.isAndroid || Platform.isIOS) {
      expect(calls.map((c) => c.method).toList(), ['start', 'stop']);
      expect(calls.first.arguments, {
        'title': 'Test Song',
        'playing': true,
        'positionMs': 0,
        'durationMs': 0,
      });
    } else {
      expect(calls, isEmpty);
    }
  });

  test('BackgroundPlaybackPlatform dispatches openPlayer and mediaAction callbacks',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    var openCount = 0;
    final commands = <(String, int?)>[];
    BackgroundPlaybackPlatform.setHandlers(
      onOpenPlayer: () => openCount++,
      onMediaCommand: (command, {int? positionMs}) {
        commands.add((command, positionMs));
      },
    );
    addTearDown(BackgroundPlaybackPlatform.clearHandlers);

    final codec = const StandardMethodCodec();
    Future<void> send(String method, [Object? args]) async {
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        BackgroundPlaybackPlatform.channel.name,
        codec.encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );
    }

    await send('openPlayer');
    await send('mediaAction', {'action': 'play'});
    await send('mediaAction', {'action': 'pause'});
    await send('mediaAction', {'action': 'toggle'});
    await send('mediaAction', {'action': 'stop'});
    await send('mediaAction', {'action': 'seek:12345'});

    expect(openCount, 1);
    expect(commands, [
      ('play', null),
      ('pause', null),
      ('toggle', null),
      ('stop', null),
      ('seek', 12345),
    ]);
  });

  test('DeviceMediaControlsPlatform safely handles desktop calls', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final vol = await DeviceMediaControlsPlatform.getSystemVolume();
    final br = await DeviceMediaControlsPlatform.getScreenBrightness();
    final setVol = await DeviceMediaControlsPlatform.setSystemVolume(0.7);
    final setBr = await DeviceMediaControlsPlatform.setScreenBrightness(0.8);
    await DeviceMediaControlsPlatform.resetScreenBrightness();
    if (!DeviceMediaControlsPlatform.isSupported) {
      expect(vol, isNull);
      expect(br, isNull);
      expect(setVol, isFalse);
      expect(setBr, isFalse);
    }
  });
}
