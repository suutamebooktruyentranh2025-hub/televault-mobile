import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../app_secure_storage.dart';

/// Manages per-account TDLib database encryption keys.
///
/// On mobile platforms this delegates exclusively to [AppSecureStorage] so all
/// Android `FlutterSecureStorage` callers share the exact same
/// `EncryptedSharedPreferences` mode and never trigger cross-mode migration
/// that drops `td_db_key`.
class TdDbKeyStore {
  TdDbKeyStore({
    AppSecureStorage? storage,
    bool? isDesktop,
    List<int> Function(int length)? randomBytes,
    @visibleForTesting Future<String?> Function(String key)? readKey,
  })  : _storage = storage ?? AppSecureStorage(),
        _isDesktop =
            isDesktop ?? (Platform.isMacOS || Platform.isLinux || Platform.isWindows),
        _randomBytes = randomBytes ?? _secureRandomBytes,
        _readKey = readKey;

  /// Sentinel persisted on mobile when a TDLib database is intentionally opened
  /// with an empty encryption key (avoids empty-value-as-null storage quirks).
  static const emptyKeySentinel = '__televault_empty_td_key__';

  final AppSecureStorage _storage;
  final bool _isDesktop;
  final List<int> Function(int length) _randomBytes;
  final Future<String?> Function(String key)? _readKey;

  static List<int> _secureRandomBytes(int length) {
    final rnd = Random.secure();
    return List<int>.generate(length, (_) => rnd.nextInt(256));
  }

  static String storageKeyForAccount(String accountId) {
    return accountId == 'default' ? 'td_db_key' : 'td_db_key_$accountId';
  }

  static bool hasExistingTdDb(Directory tdDir) {
    if (!tdDir.existsSync()) return false;
    try {
      for (final e in tdDir.listSync(followLinks: false)) {
        final name = p.basename(e.path);
        if (name == 'files') continue;
        if (e is! File) continue;
        if (name.startsWith('td.') || name == 'db.sqlite' || name.endsWith('.binlog')) {
          return true;
        }
      }
    } on FileSystemException {
      return false;
    }
    return false;
  }

  File _desktopKeyFile(Directory tdDir) => File(p.join(tdDir.path, 'db_key'));

  Future<String> loadOrCreate(
    Directory tdDir, {
    required String accountId,
  }) async {
    if (_isDesktop) {
      final hasDb = hasExistingTdDb(tdDir);
      final keyFile = _desktopKeyFile(tdDir);
      if (!hasDb) {
        if (await keyFile.exists()) {
          await keyFile.delete();
        }
        return '';
      }
      if (await keyFile.exists()) {
        final raw = (await keyFile.readAsString()).trim();
        if (raw.isEmpty) return '';
        if (raw.length == 64 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(raw)) {
          final bytes = <int>[];
          for (var i = 0; i < raw.length; i += 2) {
            bytes.add(int.parse(raw.substring(i, i + 2), radix: 16));
          }
          final b64 = base64Encode(bytes);
          await keyFile.writeAsString(b64, flush: true);
          return b64;
        }
        return raw;
      }
      return '';
    }

    final storageKey = storageKeyForAccount(accountId);
    String? stored;
    try {
      stored = await (_readKey ?? _storage.read)(storageKey);
    } on PlatformException catch (e) {
      if (kDebugMode) {
        debugPrint('TdDbKeyStore read failed ($storageKey): $e');
      }
      stored = null;
    }
    if (stored == emptyKeySentinel) return '';
    if (stored != null && stored.isNotEmpty) return stored;

    final generated = base64Encode(_randomBytes(32));
    await _storage.write(storageKey, generated);
    return generated;
  }

  Future<void> markUnencrypted(
    Directory tdDir, {
    required String accountId,
  }) async {
    if (_isDesktop) {
      final keyFile = _desktopKeyFile(tdDir);
      if (await keyFile.exists()) {
        await keyFile.delete();
      }
      return;
    }
    await _storage.write(storageKeyForAccount(accountId), emptyKeySentinel);
  }

  Future<String> rotateKey(
    Directory tdDir, {
    required String accountId,
  }) async {
    if (_isDesktop) {
      final keyFile = _desktopKeyFile(tdDir);
      if (await keyFile.exists()) {
        await keyFile.delete();
      }
      return '';
    }
    final generated = base64Encode(_randomBytes(32));
    await _storage.write(storageKeyForAccount(accountId), generated);
    return generated;
  }

  Future<void> clearKey(
    Directory tdDir, {
    required String accountId,
  }) async {
    if (_isDesktop) {
      final keyFile = _desktopKeyFile(tdDir);
      if (await keyFile.exists()) {
        await keyFile.delete();
      }
      return;
    }
    await _storage.delete(storageKeyForAccount(accountId));
  }
}
