import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

final _botTokenRe = RegExp(r'^\d{5,}:[A-Za-z0-9_-]{16,}$');

/// Validates a Telegram Bot API token format (`<digits>:<secret>`).
bool isValidBotToken(String token) => _botTokenRe.hasMatch(token.trim());

/// Masks a Telegram bot token for safe UI display (`12345:***abcd`).
String maskBotToken(String token) {
  final raw = token.trim();
  final colonIdx = raw.indexOf(':');
  if (colonIdx <= 0) return '***';
  final idPart = raw.substring(0, colonIdx);
  final secretPart = raw.substring(colonIdx + 1);
  final tail = secretPart.length > 4
      ? secretPart.substring(secretPart.length - 4)
      : '';
  return '$idPart:***$tail';
}

/// Public, token-safe representation of a configured upload bot.
class PublicUploadBot {
  final String id;
  final String name;
  final String username;
  final String maskedToken;
  final bool enabled;
  final String? addedAt;

  const PublicUploadBot({
    required this.id,
    required this.name,
    required this.username,
    required this.maskedToken,
    required this.enabled,
    this.addedAt,
  });
}

/// Internal representation including the raw token for TDLib authentication.
class StoredUploadBot {
  final String id;
  final String token;
  String name;
  String username;
  bool enabled;
  final String? addedAt;

  StoredUploadBot({
    required this.id,
    required this.token,
    this.name = '',
    this.username = '',
    this.enabled = true,
    this.addedAt,
  });

  PublicUploadBot toPublic() => PublicUploadBot(
        id: id,
        name: name,
        username: username,
        maskedToken: maskBotToken(token),
        enabled: enabled,
        addedAt: addedAt,
      );

  factory StoredUploadBot.fromJson(Map<String, dynamic> json) => StoredUploadBot(
        id: (json['id'] as String?) ?? '',
        token: (json['token'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        username: (json['username'] as String?) ?? '',
        enabled: json['enabled'] != false,
        addedAt: json['addedAt'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'token': token,
        'name': name,
        'username': username,
        'enabled': enabled,
        'addedAt': addedAt,
      };
}

/// Persists configured upload bots to `<rootDataDir>/upload-bots.json`.
class BotPoolStore {
  final String rootDataDir;
  late final String filePath = p.join(rootDataDir, 'upload-bots.json');
  final _uuid = const Uuid();
  bool _enabled = false;
  final List<StoredUploadBot> _bots = [];

  BotPoolStore(this.rootDataDir) {
    _load();
  }

  void _load() {
    try {
      final file = File(filePath);
      if (!file.existsSync()) return;
      final parsed = jsonDecode(file.readAsStringSync());
      if (parsed is! Map<String, dynamic>) return;
      _enabled = parsed['enabled'] == true;
      final rawBots = parsed['bots'];
      if (rawBots is List) {
        _bots.clear();
        for (final item in rawBots) {
          if (item is Map<String, dynamic>) {
            final bot = StoredUploadBot.fromJson(item);
            final trimmedToken = bot.token.trim();
            if (bot.id.isNotEmpty && trimmedToken.isNotEmpty) {
              _bots.add(StoredUploadBot(
                id: bot.id,
                token: trimmedToken,
                name: bot.name,
                username: bot.username,
                enabled: bot.enabled,
                addedAt: bot.addedAt,
              ));
            }
          }
        }
      }
    } catch (_) {
      // Fall back to empty disabled pool if file is corrupted.
    }
  }

  void _save() {
    try {
      Directory(rootDataDir).createSync(recursive: true);
      final file = File(filePath);
      final tmp = File('$filePath.tmp');
      tmp.writeAsStringSync(
        jsonEncode({
          'enabled': _enabled,
          'bots': _bots.map((b) => b.toJson()).toList(),
        }),
        flush: true,
      );
      tmp.renameSync(file.path);
    } catch (_) {
      // Best-effort persistence.
    }
  }

  bool get isEnabled => _enabled;

  bool setEnabled(bool enabled) {
    _enabled = enabled;
    _save();
    return _enabled;
  }

  List<PublicUploadBot> getPublicBots() =>
      _bots.map((b) => b.toPublic()).toList(growable: false);

  List<StoredUploadBot> getInternalBots() => _bots
      .map((b) => StoredUploadBot(
            id: b.id,
            token: b.token,
            name: b.name,
            username: b.username,
            enabled: b.enabled,
            addedAt: b.addedAt,
          ))
      .toList(growable: false);

  String? getBotToken(String botId) {
    for (final bot in _bots) {
      if (bot.id == botId) return bot.token;
    }
    return null;
  }

  PublicUploadBot addBot({required String token, String name = ''}) {
    final trimmed = token.trim();
    if (!isValidBotToken(trimmed)) {
      throw const FormatException('Invalid Telegram bot token format');
    }
    if (_bots.any((b) => b.token == trimmed)) {
      throw StateError('Bot token already exists in pool');
    }
    final bot = StoredUploadBot(
      id: _uuid.v4(),
      token: trimmed,
      name: name.trim(),
      username: '',
      enabled: true,
      addedAt: DateTime.now().toUtc().toIso8601String(),
    );
    _bots.add(bot);
    _save();
    return bot.toPublic();
  }

  PublicUploadBot? updateBotMeta(
    String botId, {
    String? name,
    String? username,
  }) {
    for (final bot in _bots) {
      if (bot.id != botId) continue;
      if (name != null && name.trim().isNotEmpty) {
        bot.name = name.trim();
      }
      if (username != null) {
        bot.username = username.trim().replaceFirst(RegExp(r'^@+'), '');
      }
      _save();
      return bot.toPublic();
    }
    return null;
  }

  PublicUploadBot? toggleBot(String botId, bool enabled) {
    for (final bot in _bots) {
      if (bot.id != botId) continue;
      bot.enabled = enabled;
      _save();
      return bot.toPublic();
    }
    return null;
  }

  bool removeBot(String botId) {
    final before = _bots.length;
    _bots.removeWhere((b) => b.id == botId);
    if (_bots.length == before) return false;
    _save();
    return true;
  }
}
