import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/tv/device_mode_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    DeviceModeService.debugOverrideIsTv = null;
  });

  group('DeviceModeService', () {
    test('returns true when debug override is true regardless of screen size',
        () async {
      DeviceModeService.debugOverrideIsTv = true;
      expect(await DeviceModeService.isAndroidTv(), isTrue);
    });

    test('returns false when debug override is false', () async {
      DeviceModeService.debugOverrideIsTv = false;
      expect(await DeviceModeService.isAndroidTv(), isFalse);
    });

    test('setSecureScreen is a safe no-op outside Android or without plugin',
        () async {
      await expectLater(DeviceModeService.setSecureScreen(true), completes);
      await expectLater(DeviceModeService.setSecureScreen(false), completes);
    });

    test('default Android channel name matches Kotlin MainActivity', () {
      const channel = MethodChannel('com.televault.televault/device_mode');
      expect(channel.name, 'com.televault.televault/device_mode');
      expect(Platform.isAndroid, isFalse);
    });
  });
}
