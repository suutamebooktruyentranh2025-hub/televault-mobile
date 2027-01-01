import 'dart:io';

import 'package:flutter/services.dart';

/// Platform bridge to read and adjust real device media volume and screen
/// brightness while watching video on Android and iOS.
class DeviceMediaControlsPlatform {
  DeviceMediaControlsPlatform._();

  static const MethodChannel channel = MethodChannel(
    'com.televault.televault/device_media_controls',
  );

  static bool get isSupported => Platform.isAndroid || Platform.isIOS;

  static Future<double?> getSystemVolume() async {
    if (!isSupported) return null;
    try {
      final value = await channel.invokeMethod<num>('getVolume');
      return value?.toDouble().clamp(0.0, 1.0);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> setSystemVolume(double value) async {
    if (!isSupported) return false;
    try {
      await channel.invokeMethod<void>(
        'setVolume',
        <String, Object>{'volume': value.clamp(0.0, 1.0)},
      );
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<double?> getScreenBrightness() async {
    if (!isSupported) return null;
    try {
      final value = await channel.invokeMethod<num>('getBrightness');
      return value?.toDouble().clamp(0.01, 1.0);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> setScreenBrightness(double value) async {
    if (!isSupported) return false;
    try {
      await channel.invokeMethod<void>(
        'setBrightness',
        <String, Object>{'brightness': value.clamp(0.01, 1.0)},
      );
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> resetScreenBrightness() async {
    if (!isSupported) return;
    try {
      await channel.invokeMethod<void>('resetBrightness');
    } on MissingPluginException {
      // Ignored in tests or unsupported platforms.
    } on PlatformException {
      // Best-effort restore.
    }
  }
}
