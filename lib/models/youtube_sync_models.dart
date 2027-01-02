// Models and naming helpers for YouTube playlist sync (IndexDb schema v6).

const String kYoutubeSinglePlaylistId = 'single';
const String kYoutubeDefaultRootFolder = '/YouTube/';
const String kYoutubeSingleVideosFolder = '/YouTube/Single Videos/';

/// Sanitizes a YouTube playlist or video title for use as a TeleVault folder/file name.
String sanitizeYoutubeName(String raw, {int maxLength = 90}) {
  final stripped = raw
      .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (stripped.isEmpty || stripped == '.' || stripped == '..') {
    return 'YouTube Video';
  }
  final capped = stripped.length > maxLength
      ? stripped.substring(0, maxLength).trimRight()
      : stripped;
  return capped.isEmpty ? 'YouTube Video' : capped;
}

/// Builds the default TeleVault folder path for a playlist, ending with `/`.
String defaultYoutubePlaylistFolder(String title) =>
    '$kYoutubeDefaultRootFolder${sanitizeYoutubeName(title, maxLength: 60)}/';

/// Normalizes a user-edited vault folder path so it always starts and ends with `/`.
String normalizeYoutubeDestFolder(String raw) {
  var s = raw.replaceAll('\\', '/').trim();
  if (s.isEmpty) return kYoutubeDefaultRootFolder;
  if (!s.startsWith('/')) s = '/$s';
  s = s.replaceAll(RegExp(r'/+'), '/');
  if (!s.endsWith('/')) s = '$s/';
  return s;
}

/// Builds a deterministic MP4 filename preserving `[videoId]` for deduplication.
String buildYoutubeVideoFileName(String title, String videoId) {
  final safeTitle = sanitizeYoutubeName(title, maxLength: 90);
  final safeId = videoId.replaceAll(RegExp(r'[^\w\-]'), '');
  if (safeId.isEmpty) return '$safeTitle.mp4';
  return '$safeTitle [$safeId].mp4';
}

/// Persisted quick-sync defaults for the YouTube tab (stored per account DB).
class YoutubeQuickPrefs {
  final int targetChatId;
  final int preferredQuality;
  final bool encryptEnabled;
  final String? customVideoFolder;
  final String? customPlaylistFolder;

  const YoutubeQuickPrefs({
    required this.targetChatId,
    this.preferredQuality = 1080,
    this.encryptEnabled = false,
    this.customVideoFolder,
    this.customPlaylistFolder,
  });

  String resolveVideoFolder() {
    final custom = customVideoFolder?.trim() ?? '';
    if (custom.isNotEmpty) return normalizeYoutubeDestFolder(custom);
    return kYoutubeSingleVideosFolder;
  }

  String resolvePlaylistFolder(String title) {
    final custom = customPlaylistFolder?.trim() ?? '';
    if (custom.isNotEmpty) return normalizeYoutubeDestFolder(custom);
    return defaultYoutubePlaylistFolder(title);
  }

  YoutubeQuickPrefs copyWith({
    int? targetChatId,
    int? preferredQuality,
    bool? encryptEnabled,
    String? customVideoFolder,
    bool clearCustomVideoFolder = false,
    String? customPlaylistFolder,
    bool clearCustomPlaylistFolder = false,
  }) =>
      YoutubeQuickPrefs(
        targetChatId: targetChatId ?? this.targetChatId,
        preferredQuality: preferredQuality ?? this.preferredQuality,
        encryptEnabled: encryptEnabled ?? this.encryptEnabled,
        customVideoFolder: clearCustomVideoFolder
            ? null
            : (customVideoFolder ?? this.customVideoFolder),
        customPlaylistFolder: clearCustomPlaylistFolder
            ? null
            : (customPlaylistFolder ?? this.customPlaylistFolder),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'targetChatId': targetChatId,
        'preferredQuality': preferredQuality,
        'encryptEnabled': encryptEnabled,
        if (customVideoFolder != null && customVideoFolder!.trim().isNotEmpty)
          'customVideoFolder': normalizeYoutubeDestFolder(customVideoFolder!),
        if (customPlaylistFolder != null &&
            customPlaylistFolder!.trim().isNotEmpty)
          'customPlaylistFolder':
              normalizeYoutubeDestFolder(customPlaylistFolder!),
      };

  static YoutubeQuickPrefs? fromJson(Map<String, dynamic> json) {
    final chatIdRaw = json['targetChatId'];
    if (chatIdRaw is! num) return null;
    final qualityRaw = json['preferredQuality'];
    final quality = qualityRaw is num ? qualityRaw.toInt() : 1080;
    const allowedQualities = {1080, 720, 480, 360};
    final rawVideoFolder = json['customVideoFolder'];
    final rawPlaylistFolder = json['customPlaylistFolder'];
    return YoutubeQuickPrefs(
      targetChatId: chatIdRaw.toInt(),
      preferredQuality: allowedQualities.contains(quality) ? quality : 1080,
      encryptEnabled: json['encryptEnabled'] == true,
      customVideoFolder: rawVideoFolder is String && rawVideoFolder.trim().isNotEmpty
          ? normalizeYoutubeDestFolder(rawVideoFolder)
          : null,
      customPlaylistFolder:
          rawPlaylistFolder is String && rawPlaylistFolder.trim().isNotEmpty
              ? normalizeYoutubeDestFolder(rawPlaylistFolder)
              : null,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is YoutubeQuickPrefs &&
            other.targetChatId == targetChatId &&
            other.preferredQuality == preferredQuality &&
            other.encryptEnabled == encryptEnabled &&
            other.customVideoFolder == customVideoFolder &&
            other.customPlaylistFolder == customPlaylistFolder);
  }

  @override
  int get hashCode => Object.hash(
        targetChatId,
        preferredQuality,
        encryptEnabled,
        customVideoFolder,
        customPlaylistFolder,
      );
}

class YoutubePlaylistRecord {
  final String playlistId;
  final String url;
  final String title;
  final String? author;
  final String? thumbnailUrl;
  final String destFolder;
  final int targetChatId;
  final int preferredQuality;
  final bool encryptEnabled;
  final DateTime? lastSyncedAt;
  final DateTime createdAt;

  const YoutubePlaylistRecord({
    required this.playlistId,
    required this.url,
    required this.title,
    this.author,
    this.thumbnailUrl,
    required this.destFolder,
    required this.targetChatId,
    this.preferredQuality = 1080,
    this.encryptEnabled = false,
    this.lastSyncedAt,
    required this.createdAt,
  });

  YoutubePlaylistRecord copyWith({
    String? url,
    String? title,
    String? author,
    String? thumbnailUrl,
    String? destFolder,
    int? targetChatId,
    int? preferredQuality,
    bool? encryptEnabled,
    DateTime? lastSyncedAt,
  }) =>
      YoutubePlaylistRecord(
        playlistId: playlistId,
        url: url ?? this.url,
        title: title ?? this.title,
        author: author ?? this.author,
        thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
        destFolder: destFolder ?? this.destFolder,
        targetChatId: targetChatId ?? this.targetChatId,
        preferredQuality: preferredQuality ?? this.preferredQuality,
        encryptEnabled: encryptEnabled ?? this.encryptEnabled,
        lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
        createdAt: createdAt,
      );

  Map<String, Object?> toRow() => {
        'playlist_id': playlistId,
        'url': url,
        'title': title,
        'author': author,
        'thumbnail_url': thumbnailUrl,
        'dest_folder': normalizeYoutubeDestFolder(destFolder),
        'target_chat_id': targetChatId,
        'preferred_quality': preferredQuality,
        'encrypt_enabled': encryptEnabled ? 1 : 0,
        'last_synced_at': lastSyncedAt?.toUtc().toIso8601String(),
        'created_at': createdAt.toUtc().toIso8601String(),
      };

  factory YoutubePlaylistRecord.fromRow(Map<String, Object?> row) =>
      YoutubePlaylistRecord(
        playlistId: row['playlist_id'] as String,
        url: row['url'] as String,
        title: row['title'] as String,
        author: row['author'] as String?,
        thumbnailUrl: row['thumbnail_url'] as String?,
        destFolder: row['dest_folder'] as String,
        targetChatId: (row['target_chat_id'] as num).toInt(),
        preferredQuality: (row['preferred_quality'] as num?)?.toInt() ?? 1080,
        encryptEnabled: (row['encrypt_enabled'] as num?)?.toInt() == 1,
        lastSyncedAt: row['last_synced_at'] is String
            ? DateTime.tryParse(row['last_synced_at'] as String)
            : null,
        createdAt: DateTime.tryParse((row['created_at'] as String?) ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
}

enum YoutubeSyncedVideoStatus { synced, failed, skipped }

class YoutubeSyncedVideoRecord {
  final String playlistId;
  final String videoId;
  final String title;
  final String vaultPath;
  final int? messageId;
  final YoutubeSyncedVideoStatus status;
  final String? error;
  final DateTime? syncedAt;

  const YoutubeSyncedVideoRecord({
    required this.playlistId,
    required this.videoId,
    required this.title,
    required this.vaultPath,
    this.messageId,
    required this.status,
    this.error,
    this.syncedAt,
  });

  Map<String, Object?> toRow() => {
        'playlist_id': playlistId,
        'video_id': videoId,
        'title': title,
        'vault_path': vaultPath,
        'message_id': messageId,
        'status': status.name,
        'error': error,
        'synced_at': syncedAt?.toUtc().toIso8601String(),
      };

  factory YoutubeSyncedVideoRecord.fromRow(Map<String, Object?> row) {
    final rawStatus = (row['status'] as String?) ?? 'failed';
    final status = switch (rawStatus) {
      'synced' => YoutubeSyncedVideoStatus.synced,
      'skipped' => YoutubeSyncedVideoStatus.skipped,
      _ => YoutubeSyncedVideoStatus.failed,
    };
    return YoutubeSyncedVideoRecord(
      playlistId: row['playlist_id'] as String,
      videoId: row['video_id'] as String,
      title: row['title'] as String,
      vaultPath: row['vault_path'] as String,
      messageId: (row['message_id'] as num?)?.toInt(),
      status: status,
      error: row['error'] as String?,
      syncedAt: row['synced_at'] is String
          ? DateTime.tryParse(row['synced_at'] as String)
          : null,
    );
  }
}
