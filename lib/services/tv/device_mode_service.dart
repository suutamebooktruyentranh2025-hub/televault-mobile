import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const bool _forceTvMode = bool.fromEnvironment('TELEVAULT_FORCE_TV');

/// Detects OS-reported Android TV mode and manages TV window security flags.
///
/// Detection strictly uses OS capabilities (`UiModeManager.UI_MODE_TYPE_TELEVISION`
/// or `PackageManager.FEATURE_LEANBACK`) rather than screen width heuristics.
final class DeviceModeService {
  DeviceModeService._();

  static const MethodChannel _channel =
      MethodChannel('com.televault.televault/device_mode');

  @visibleForTesting
  static bool? debugOverrideIsTv;

  /// Returns `true` when running on Android TV (or when forced in dev builds).
  static Future<bool> isAndroidTv() async {
    if (debugOverrideIsTv != null) return debugOverrideIsTv!;
    if (_forceTvMode) return true;
    if (!Platform.isAndroid) return false;
    try {
      final result = await _channel.invokeMethod<bool>('isAndroidTv');
      return result == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Enables or clears `FLAG_SECURE` on Android so PIN-locked vaults are not
  /// captured in Recents snapshots or screen recordings.
  static Future<void> setSecureScreen(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>(
        'setSecureScreen',
        <String, Object>{'enabled': enabled},
      );
    } on MissingPluginException {
      // No-op in headless tests or unsupported hosts.
    } on PlatformException {
      // No-op if window cannot update flag right now.
    }
  }
}
