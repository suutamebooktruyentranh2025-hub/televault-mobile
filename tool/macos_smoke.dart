import 'dart:io';

import 'package:televault/app_bootstrap.dart';
import 'package:televault/services/telegram/auth_service.dart';

Future<void> main() async {
  stdout.writeln('=== bootstrap smoke ===');
  try {
    final creds = compileTimeTelegramCredentials();
    if (creds == null) {
      stdout.writeln('SKIP: no compile-time TG credentials');
      exit(0);
    }
    final boot = await bootstrap(apiId: creds.apiId, apiHash: creds.apiHash)
        .timeout(const Duration(seconds: 60));
    stdout.writeln('SUCCESS auth=${boot.auth.current}');
    exit(boot.auth.current == AuthState.waitPhone || boot.auth.current == AuthState.ready ? 0 : 2);
  } catch (e) {
    stdout.writeln('FAIL: $e');
    exit(1);
  }
}
