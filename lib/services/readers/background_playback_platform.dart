import 'dart:io';

import 'package:flutter/services.dart';

typedef BackgroundMediaCommandHandler = void Function(
  String command, {
  int? positionMs,
});

/// Platform bridge managing Android foreground media service (`MediaSession` +
/// `Notification.MediaStyle`) and iOS Now Playing / audio session so video
/// audio continues playing with system header/lock-screen controls.
class BackgroundPlaybackPlatform {
  BackgroundPlaybackPlatform._();

  static const MethodChannel channel = MethodChannel(
    'com.televault.televault/background_playback',
  );

  static VoidCallback? _openPlayerHandler;
  static BackgroundMediaCommandHandler? _commandHandler;
  static bool _handlerInstalled = false;

  static void _ensureHandlerInstalled() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    channel.setMethodCallHandler(_handleIncomingCall);
  }

  static Future<dynamic> _handleIncomingCall(MethodCall call) async {
    switch (call.method) {
      case 'openPlayer':
        _openPlayerHandler?.call();
      case 'mediaAction':
        final args = call.arguments;
        final raw = args is Map ? args['action'] : null;
        if (raw is! String || raw.isEmpty) return null;
        if (raw.startsWith('seek:')) {
          final ms = int.tryParse(raw.substring('seek:'.length));
          if (ms != null) {
            _commandHandler?.call('seek', positionMs: ms);
          }
        } else {
          _commandHandler?.call(raw);
        }
    }
    return null;
  }

  static void setHandlers({
    VoidCallback? onOpenPlayer,
    BackgroundMediaCommandHandler? onMediaCommand,
  }) {
    _ensureHandlerInstalled();
    _openPlayerHandler = onOpenPlayer;
    _commandHandler = onMediaCommand;
  }

  static void clearHandlers() {
    _openPlayerHandler = null;
    _commandHandler = null;
  }

  static Future<void> start({
    required String title,
    bool playing = true,
    int positionMs = 0,
    int durationMs = 0,
    Uint8List? artwork,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await channel.invokeMethod<void>('start', <String, Object?>{
        'title': title,
        'playing': playing,
        'positionMs': positionMs,
        'durationMs': durationMs,
        if (artwork != null && artwork.isNotEmpty) 'artwork': artwork,
      });
    } on MissingPluginException {
      // Ignored in tests or platforms without the native handler.
    } on PlatformException {
      // Best-effort; never interrupt playback.
    }
  }

  static Future<void> update({
    required String title,
    bool playing = true,
    int positionMs = 0,
    int durationMs = 0,
    Uint8List? artwork,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await channel.invokeMethod<void>('update', <String, Object?>{
        'title': title,
        'playing': playing,
        'positionMs': positionMs,
        'durationMs': durationMs,
        if (artwork != null && artwork.isNotEmpty) 'artwork': artwork,
      });
    } on MissingPluginException {
      // Ignored in tests or platforms without the native handler.
    } on PlatformException {
      // Best-effort; never interrupt playback.
    }
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Ignored in tests or platforms without the native handler.
    } on PlatformException {
      // Best-effort cleanup.
    }
  }
}
