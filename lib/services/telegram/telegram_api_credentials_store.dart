import 'dart:convert';

import '../app_secure_storage.dart';

final class TelegramApiCredentials {
  const TelegramApiCredentials({required this.apiId, required this.apiHash});

  final int apiId;
  final String apiHash;

  Map<String, dynamic> toJson() => {'apiId': apiId, 'apiHash': apiHash};

  static TelegramApiCredentials? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final apiId = raw['apiId'];
    final apiHash = raw['apiHash']?.toString().trim() ?? '';
    if (apiId is! num || apiId <= 0 || apiHash.isEmpty) return null;
    return TelegramApiCredentials(apiId: apiId.toInt(), apiHash: apiHash);
  }
}

/// Lưu apiId/apiHash trên thiết bị.
final class TelegramApiCredentialsStore {
  TelegramApiCredentialsStore({AppSecureStorage? storage})
      : _storage = storage ?? AppSecureStorage();

  final AppSecureStorage _storage;

  String get _key => 'televault_tg_api_local';

  Future<TelegramApiCredentials?> load() async {
    final raw = await _storage.read(_key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return TelegramApiCredentials.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> save({
    required int apiId,
    required String apiHash,
  }) async {
    if (apiId <= 0 || apiHash.trim().isEmpty) {
      throw ArgumentError('Invalid Telegram API credentials');
    }
    await _storage.write(
      _key,
      jsonEncode({'apiId': apiId, 'apiHash': apiHash.trim()}),
    );
  }

  Future<void> clear() async {
    await _storage.delete(_key);
  }
}
