import '../../models/youtube_sync_models.dart';
import 'youtube_engine.dart';
import 'youtube_sync_service.dart';

enum YoutubeSyncJobStatus {
  queued,
  inspecting,
  running,
  pausing,
  paused,
  completed,
  failed,
  cancelled,
}

enum YoutubeSyncSourceKind { video, playlist }

enum YoutubeEnqueueRejectReason { duplicate, disposed, invalidRequest }

/// Immutable request snapshot enqueued into [YoutubeSyncService].
///
/// Never stores encryption keys or raw stream URLs; keys are resolved only
/// when the job reaches the front of the queue.
class YoutubeSyncRequest {
  final YoutubeSyncSourceKind sourceKind;
  final String canonicalId;
  final String canonicalUrl;
  final String? title;
  final int targetChatId;
  final String? destFolder;
  final int preferredQuality;
  final bool encryptEnabled;
  final bool retryFailedOnly;
  final bool savePlaylistRecord;
  final YoutubeSourceInfo? preFetchedInfo;

  const YoutubeSyncRequest({
    required this.sourceKind,
    required this.canonicalId,
    required this.canonicalUrl,
    this.title,
    required this.targetChatId,
    this.destFolder,
    this.preferredQuality = 1080,
    this.encryptEnabled = false,
    this.retryFailedOnly = false,
    this.savePlaylistRecord = false,
    this.preFetchedInfo,
  });

  String get dedupKey {
    final normalizedFolder = (destFolder != null && destFolder!.trim().isNotEmpty)
        ? normalizeYoutubeDestFolder(destFolder!)
        : '';
    return '${sourceKind.name}:$canonicalId:$targetChatId:$normalizedFolder:${encryptEnabled ? 1 : 0}';
  }

  Map<String, dynamic> toJson({
    String? titleOverride,
    String? destFolderOverride,
  }) {
    final resolvedTitle = (titleOverride?.trim().isNotEmpty == true)
        ? titleOverride!.trim()
        : (title?.trim().isNotEmpty == true ? title!.trim() : null);
    final resolvedFolder = (destFolderOverride?.trim().isNotEmpty == true)
        ? normalizeYoutubeDestFolder(destFolderOverride!)
        : (destFolder?.trim().isNotEmpty == true
            ? normalizeYoutubeDestFolder(destFolder!)
            : null);
    return <String, dynamic>{
      'sourceKind': sourceKind.name,
      'canonicalId': canonicalId.trim(),
      'canonicalUrl': canonicalUrl.trim(),
      if (resolvedTitle != null) 'title': resolvedTitle,
      'targetChatId': targetChatId,
      if (resolvedFolder != null) 'destFolder': resolvedFolder,
      'preferredQuality': preferredQuality,
      'encryptEnabled': encryptEnabled,
      'retryFailedOnly': retryFailedOnly,
      'savePlaylistRecord': savePlaylistRecord,
    };
  }

  static YoutubeSyncRequest? fromJson(Map<String, dynamic> json) {
    final rawKind = json['sourceKind'];
    final sourceKind = switch (rawKind) {
      'video' => YoutubeSyncSourceKind.video,
      'playlist' => YoutubeSyncSourceKind.playlist,
      _ => null,
    };
    final canonicalId = json['canonicalId'];
    final canonicalUrl = json['canonicalUrl'];
    final targetChatId = json['targetChatId'];
    if (sourceKind == null ||
        canonicalId is! String ||
        canonicalId.trim().isEmpty ||
        canonicalUrl is! String ||
        canonicalUrl.trim().isEmpty ||
        targetChatId is! int) {
      return null;
    }
    const allowedQualities = {1080, 720, 480, 360};
    final rawQuality = json['preferredQuality'];
    final quality = rawQuality is num ? rawQuality.toInt() : 1080;
    final rawTitle = json['title'];
    final rawFolder = json['destFolder'];
    return YoutubeSyncRequest(
      sourceKind: sourceKind,
      canonicalId: canonicalId.trim(),
      canonicalUrl: canonicalUrl.trim(),
      title: rawTitle is String && rawTitle.trim().isNotEmpty
          ? rawTitle.trim()
          : null,
      targetChatId: targetChatId,
      destFolder: rawFolder is String && rawFolder.trim().isNotEmpty
          ? normalizeYoutubeDestFolder(rawFolder)
          : null,
      preferredQuality: allowedQualities.contains(quality) ? quality : 1080,
      encryptEnabled: json['encryptEnabled'] == true,
      retryFailedOnly: json['retryFailedOnly'] == true,
      savePlaylistRecord: json['savePlaylistRecord'] == true,
    );
  }
}

/// Result returned synchronously by `YoutubeSyncService.enqueue(...)`.
class YoutubeSyncEnqueueResult {
  final bool accepted;
  final String? jobId;
  final YoutubeEnqueueRejectReason? rejectReason;

  const YoutubeSyncEnqueueResult.accepted(this.jobId)
      : accepted = true,
        rejectReason = null;

  const YoutubeSyncEnqueueResult.rejected(this.rejectReason)
      : accepted = false,
        jobId = null;
}

/// Immutable status snapshot for a single queued, active, or recent sync job.
class YoutubeSyncJobSnapshot {
  final String jobId;
  final YoutubeSyncRequest request;
  final YoutubeSyncJobStatus status;
  final String title;
  final String destFolder;
  final int total;
  final int completed;
  final int failed;
  final int skipped;
  final String? error;
  final DateTime createdAt;
  final DateTime? completedAt;
  final List<YoutubeActiveVideoProgress> items;

  const YoutubeSyncJobSnapshot({
    required this.jobId,
    required this.request,
    required this.status,
    required this.title,
    required this.destFolder,
    this.total = 0,
    this.completed = 0,
    this.failed = 0,
    this.skipped = 0,
    this.error,
    required this.createdAt,
    this.completedAt,
    this.items = const [],
  });

  bool get isActive =>
      status == YoutubeSyncJobStatus.inspecting ||
      status == YoutubeSyncJobStatus.running ||
      status == YoutubeSyncJobStatus.pausing;

  bool get isPendingOrActive =>
      status == YoutubeSyncJobStatus.queued || isActive;

  bool get isTerminal =>
      status == YoutubeSyncJobStatus.completed ||
      status == YoutubeSyncJobStatus.failed ||
      status == YoutubeSyncJobStatus.cancelled ||
      status == YoutubeSyncJobStatus.paused;

  YoutubeSyncJobSnapshot copyWith({
    YoutubeSyncJobStatus? status,
    String? title,
    String? destFolder,
    int? total,
    int? completed,
    int? failed,
    int? skipped,
    String? error,
    bool clearError = false,
    DateTime? completedAt,
    List<YoutubeActiveVideoProgress>? items,
  }) =>
      YoutubeSyncJobSnapshot(
        jobId: jobId,
        request: request,
        status: status ?? this.status,
        title: title ?? this.title,
        destFolder: destFolder ?? this.destFolder,
        total: total ?? this.total,
        completed: completed ?? this.completed,
        failed: failed ?? this.failed,
        skipped: skipped ?? this.skipped,
        error: clearError ? null : (error ?? this.error),
        createdAt: createdAt,
        completedAt: completedAt ?? this.completedAt,
        items: items ?? this.items,
      );
}
