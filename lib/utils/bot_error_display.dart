const _kNoRightsPatterns = <String>[
  'not enough rights',
  'have enough rights',
  'chat_write_forbidden',
  'cannot access this channel',
  'need administrator rights',
  'channel_private',
  'user_not_participant',
  'bot was kicked',
  'forbidden',
];

final _floodWaitRe = RegExp(r'flood_wait_(\d+)', caseSensitive: false);
final _retryAfterRe = RegExp(r'retry after\s+(\d+)', caseSensitive: false);

/// True when [error] indicates the bot lacks access or posting rights in a channel.
bool isBotAccessError(Object error) {
  final lower = error.toString().toLowerCase();
  return _kNoRightsPatterns.any(lower.contains);
}

/// Translates a raw Telegram/TDLib bot worker error into a localized, actionable message.
String? formatBotLastError(
  String? rawError,
  String Function(String key, [Map<String, String>? params]) t,
) {
  final trimmed = (rawError ?? '').trim();
  if (trimmed.isEmpty) return null;

  final lower = trimmed.toLowerCase();
  if (_kNoRightsPatterns.any(lower.contains)) {
    return t('upload_boost_bot_err_no_rights');
  }

  final floodMatch =
      _floodWaitRe.firstMatch(trimmed) ?? _retryAfterRe.firstMatch(trimmed);
  if (floodMatch != null) {
    return t('upload_boost_bot_err_flood_wait', {'sec': floodMatch.group(1)!});
  }

  if (lower.contains('unauthorized') ||
      (lower.contains('invalid') && lower.contains('token')) ||
      lower.contains('authentication') ||
      lower.contains('bot token') ||
      lower.contains('access_token')) {
    return t('upload_boost_bot_err_auth');
  }

  return trimmed;
}
