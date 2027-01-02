import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/youtube_sync_models.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/services/vault_service.dart';
import 'package:televault/services/youtube/media_muxer_platform.dart';
import 'package:televault/services/youtube/youtube_engine.dart';
import 'package:televault/services/youtube/youtube_sync_service.dart';

import 'helpers/scripted_td.dart';
import 'helpers/test_db.dart';

class _QueueFakeEngine implements YoutubeDownloaderEngine {
  final List<String> inspectLog = [];
  final List<String> downloadLog = [];
  final Map<String, Completer<void>> inspectGates = {};
  final Set<String> failInspectIds = {};
  final Map<String, int> downloadAttempts = {};
  final Set<String> transientFailOnceIds = {};
  final Map<String, List<YoutubeVideoItem>> playlistVideos = {};

  @override
  ParsedYoutubeUrl parseUrl(String rawUrl) => parseYoutubeUrl(rawUrl);

  @override
  Future<YoutubeSourceInfo> inspectUrl(String rawUrl) async {
    final parsed = parseYoutubeUrl(rawUrl);
    final id = parsed.videoId ?? parsed.playlistId ?? rawUrl;
    inspectLog.add(id);
    final gate = inspectGates[id];
    if (gate != null) await gate.future;
    if (failInspectIds.contains(id)) {
      throw StateError('Inspect failed for $id');
    }
    if (parsed.kind == YoutubeUrlKind.playlist) {
      final vids = playlistVideos[id] ?? const [];
      return YoutubeSourceInfo(
        kind: YoutubeUrlKind.playlist,
        playlistId: id,
        title: 'Playlist $id',
        videoCount: vids.length,
        videos: vids,
      );
    }
    return YoutubeSourceInfo(
      kind: YoutubeUrlKind.video,
      videoId: id,
      title: 'Video $id',
      videoCount: 1,
      videos: [YoutubeVideoItem(videoId: id, title: 'Video $id')],
    );
  }

  @override
  Future<List<YoutubeVideoItem>> fetchPlaylistVideos(String playlistId) async =>
      playlistVideos[playlistId] ?? const [];

  @override
  Future<YoutubeDownloadPlan> resolveDownloadPlan(
    String videoId, {
    required int preferredHeight,
  }) async =>
      YoutubeDownloadPlan(
        videoStream: YoutubeStreamRef(
          url: Uri.parse('https://example.com/$videoId/v'),
          sizeBytes: 1024,
          isMuxed: true,
          qualityLabel: '${preferredHeight}p',
          containerName: 'mp4',
          codec: 'avc1',
          videoHeight: preferredHeight,
        ),
        audioStream: null,
        isMuxedFallback: true,
      );

  @override
  Future<void> downloadStreamToFile(
    YoutubeStreamRef ref,
    File dest, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) throw const YoutubeCancelledException();
    final id = ref.url.pathSegments.first;
    downloadLog.add(id);
    final attempt = (downloadAttempts[id] ?? 0) + 1;
    downloadAttempts[id] = attempt;
    if (transientFailOnceIds.contains(id) && attempt == 1) {
      throw TimeoutException('Temporary network timeout');
    }
    await dest.parent.create(recursive: true);
    await dest.writeAsBytes(List<int>.filled(16, 1));
    onProgress?.call(16, 16);
  }

  @override
  void dispose() {}
}

class _NoopMuxer implements MediaMuxer {
  @override
  Future<void> muxMp4({
    required String videoPath,
    required String audioPath,
    required String outputPath,
  }) async {
    await File(outputPath).writeAsBytes(const [0, 0, 0, 1]);
  }
}

class _BlockingUploadVault extends VaultService {
  final Map<String, Completer<void>> uploadGates = {};
  final List<String> uploadStarted = [];
  int plainUploads = 0;

  _BlockingUploadVault({
    required super.td,
    required super.channel,
    required super.db,
    required super.chatId,
    required super.queue,
  });

  int _seq = 0;

  @override
  (TransferTask, Future<void>) enqueueUpload(
    File local,
    String destPath, {
    String? precomputedSha256,
    int maxSinglePartBytes = VaultService.defaultMaxSinglePartBytes,
    bool restartable = true,
  }) {
    uploadStarted.add(destPath);
    plainUploads++;
    final task = TransferTask(
      id: 'up_${++_seq}',
      kind: TransferKind.upload,
      label: p.basename(destPath),
      localPath: local.path,
      destPath: destPath,
      totalBytes: 16,
      run: (onProgress) async {
        final gateKey = uploadGates.keys
            .where((k) => destPath.contains(k))
            .firstOrNull;
        if (gateKey != null) await uploadGates[gateKey]!.future;
        onProgress(1.0);
      },
    );
    final done = queue.add(task);
    return (task, done);
  }
}

void main() {
  setUpAll(sqfliteFfiInit);

  Future<
      ({
        Directory tempDir,
        Directory stagingDir,
        IndexDb accountDb,
        IndexDb vaultDb,
        _BlockingUploadVault vault,
        _QueueFakeEngine engine,
        YoutubeSyncService service,
      })> setupHarness({
    Future<VaultService?> Function(int chatId)? resolveVault,
    Future<List<int>?> Function(int chatId)? resolveMasterSecret,
    Future<int?> Function(String path)? freeDiskSpaceProvider,
  }) async {
    final tempDir = Directory.systemTemp.createTempSync('yt_queue_test_');
    final stagingDir = Directory(p.join(tempDir.path, 'staging'))..createSync();
    final accPath = nextTestDbPath();
    final vaultPath = nextTestDbPath();
    final accountDb = await IndexDb.open(databaseFactoryFfi, accPath);
    final vaultDb = await IndexDb.open(databaseFactoryFfi, vaultPath);
    final td = ScriptedTd();
    final vault = _BlockingUploadVault(
      td: td,
      channel: ChannelService(td, vaultDb),
      db: vaultDb,
      chatId: -1001,
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero),
    );
    final engine = _QueueFakeEngine();
    final service = YoutubeSyncService(
      accountDb: accountDb,
      engine: engine,
      muxer: _NoopMuxer(),
      stagingRootProvider: () async => stagingDir,
      resolveVault: resolveVault ?? (_) async => vault,
      resolveMasterSecret: resolveMasterSecret != null
          ? (id) async {
              final raw = await resolveMasterSecret(id);
              return raw == null ? null : Uint8List.fromList(raw);
            }
          : null,
      freeDiskSpaceProvider: freeDiskSpaceProvider,
    );

    addTearDown(() async {
      service.dispose();
      await accountDb.close();
      await vaultDb.close();
      await deleteTestDb(accPath);
      await deleteTestDb(vaultPath);
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    return (
      tempDir: tempDir,
      stagingDir: stagingDir,
      accountDb: accountDb,
      vaultDb: vaultDb,
      vault: vault,
      engine: engine,
      service: service,
    );
  }

  test('enqueues B and C immediately while A is inspecting, rejects duplicate, runs FIFO',
      () async {
    final h = await setupHarness();
    final gateA = Completer<void>();
    h.engine.inspectGates['vidAAA'] = gateA;

    final reqA = const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidAAA',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidAAA',
      targetChatId: -1001,
    );
    final reqB = const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidBBB',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidBBB',
      targetChatId: -1001,
    );
    final reqC = const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidCCC',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidCCC',
      targetChatId: -1001,
    );

    final resA = h.service.enqueue(reqA);
    final resB = h.service.enqueue(reqB);
    final resC = h.service.enqueue(reqC);
    final dupB = h.service.enqueue(reqB);

    expect(resA.accepted, isTrue);
    expect(resB.accepted, isTrue);
    expect(resC.accepted, isTrue);
    expect(dupB.accepted, isFalse);
    expect(dupB.rejectReason, YoutubeEnqueueRejectReason.duplicate);

    // Wait a tick for A to enter inspecting.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.service.activeJob?.status, YoutubeSyncJobStatus.inspecting);
    expect(h.service.queuedJobs.length, 2);

    gateA.complete();
    await Future.wait([
      h.service.waitForJob(resA.jobId!),
      h.service.waitForJob(resB.jobId!),
      h.service.waitForJob(resC.jobId!),
    ]);

    expect(h.engine.downloadLog, ['vidAAA', 'vidBBB', 'vidCCC']);
    expect(h.service.activeJob, isNull);
    expect(h.service.queuedJobs, isEmpty);
  });

  test('failing job A does not block job B and cancelled unlock never uploads plain',
      () async {
    final h = await setupHarness(resolveMasterSecret: (_) async => null);
    h.engine.failInspectIds.add('vidFail');

    final resFail = h.service.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidFail',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidFail',
      targetChatId: -1001,
    ));
    final resEnc = h.service.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidEnc',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidEnc',
      targetChatId: -1001,
      encryptEnabled: true,
    ));
    final resOk = h.service.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidGood',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidGood',
      targetChatId: -1001,
    ));

    await Future.wait([
      h.service.waitForJob(resFail.jobId!),
      h.service.waitForJob(resEnc.jobId!),
      h.service.waitForJob(resOk.jobId!),
    ]);

    expect(h.service.jobById(resFail.jobId!)?.status, YoutubeSyncJobStatus.failed);
    expect(h.service.jobById(resEnc.jobId!)?.status, YoutubeSyncJobStatus.cancelled);
    expect(h.service.jobById(resOk.jobId!)?.status, YoutubeSyncJobStatus.completed);
    expect(h.vault.plainUploads, 1);
    expect(h.engine.downloadLog, ['vidGood']);
  });

  test('cancelling a queued job removes only that job and playlist lock guards edit/delete',
      () async {
    final h = await setupHarness();
    final gate = Completer<void>();
    h.engine.inspectGates['PL_LOCK'] = gate;
    h.engine.playlistVideos['PL_LOCK'] = [
      const YoutubeVideoItem(videoId: 'v11111', title: 'One'),
    ];

    final res1 = h.service.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.playlist,
      canonicalId: 'PL_LOCK',
      canonicalUrl: 'https://www.youtube.com/playlist?list=PL_LOCK',
      targetChatId: -1001,
      destFolder: '/YouTube/Lock/',
    ));
    final res2 = h.service.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidDrop',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidDrop',
      targetChatId: -1001,
    ));

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.service.isPlaylistLocked('PL_LOCK'), isTrue);
    await expectLater(h.service.removePlaylist('PL_LOCK'), throwsStateError);

    h.service.cancelJob(res2.jobId!);
    expect(h.service.queuedJobs, isEmpty);
    expect(h.service.jobById(res2.jobId!)?.status, YoutubeSyncJobStatus.cancelled);

    gate.complete();
    await h.service.waitForJob(res1.jobId!);
    expect(h.service.isPlaylistLocked('PL_LOCK'), isFalse);
  });

  test('exact destination dedup re-uploads deleted file and retries transient timeout once',
      () async {
    final h = await setupHarness();
    h.engine.transientFailOnceIds.add('vidRetry');
    h.engine.playlistVideos['PL_DEDUP'] = const [
      YoutubeVideoItem(videoId: 'vidKeep', title: 'Keep'),
      YoutubeVideoItem(videoId: 'vidKeep', title: 'Keep Dup'),
      YoutubeVideoItem(videoId: 'vidRetry', title: 'Retry Me'),
    ];

    // Historical record says vidRetry was synced before, but file is absent in vault.
    await h.accountDb.upsertYoutubeSyncedVideo(const YoutubeSyncedVideoRecord(
      playlistId: 'PL_DEDUP',
      videoId: 'vidRetry',
      title: 'Retry Me',
      vaultPath: '/YouTube/Dedup/Retry Me [vidRetry].mp4',
      status: YoutubeSyncedVideoStatus.synced,
    ));
    // Only vidKeep exists in vault DB at the exact destination.
    await h.vaultDb.upsert(VaultEntry(
      messageId: 1,
      path: '/YouTube/Dedup/Keep [vidKeep].mp4',
      size: 10,
      sha256: '',
      mtime: DateTime.utc(2027, 1, 1),
    ));

    final res = h.service.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.playlist,
      canonicalId: 'PL_DEDUP',
      canonicalUrl: 'https://www.youtube.com/playlist?list=PL_DEDUP',
      targetChatId: -1001,
      destFolder: '/YouTube/Dedup/',
    ));
    await h.service.waitForJob(res.jobId!);

    final snap = h.service.jobById(res.jobId!)!;
    expect(snap.status, YoutubeSyncJobStatus.completed);
    expect(snap.completed, 1);
    expect(snap.skipped, 2); // 1 duplicate in batch + 1 existing in vault
    expect(h.engine.downloadAttempts['vidRetry'], 2);
  });

  test('bounded prefetch overlaps B download with A upload while holding C',
      () async {
    final h = await setupHarness(
      freeDiskSpaceProvider: (_) async => 10 * 1024 * 1024 * 1024,
    );
    final uploadGateA = Completer<void>();
    h.vault.uploadGates['vidAAA'] = uploadGateA;
    h.engine.playlistVideos['PL_PRE'] = const [
      YoutubeVideoItem(videoId: 'vidAAA', title: 'A'),
      YoutubeVideoItem(videoId: 'vidBBB', title: 'B'),
      YoutubeVideoItem(videoId: 'vidCCC', title: 'C'),
    ];

    final res = h.service.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.playlist,
      canonicalId: 'PL_PRE',
      canonicalUrl: 'https://www.youtube.com/playlist?list=PL_PRE',
      targetChatId: -1001,
      destFolder: '/YouTube/Pre/',
    ));

    // Wait until A is uploading and B has been prefetched.
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!h.engine.downloadLog.contains('vidBBB') &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(h.vault.uploadStarted.length, 1);
    expect(h.engine.downloadLog, containsAllInOrder(['vidAAA', 'vidBBB']));
    expect(h.engine.downloadLog.contains('vidCCC'), isFalse);

    uploadGateA.complete();
    await h.service.waitForJob(res.jobId!);

    expect(h.engine.downloadLog, ['vidAAA', 'vidBBB', 'vidCCC']);
    expect(h.vault.uploadStarted.length, 3);
    expect(h.stagingDir.listSync(), isEmpty);
  });

  test('active and queued jobs persist across restart and restore paused in FIFO order',
      () async {
    final h = await setupHarness();
    final firstService = YoutubeSyncService(
      accountDb: h.accountDb,
      engine: h.engine,
      muxer: _NoopMuxer(),
      stagingRootProvider: () async => h.stagingDir,
      resolveVault: (chatId) async => chatId == -1001 ? h.vault : null,
      resolveMasterSecret: (_) async => null,
    );
    await firstService.init();
    final gate = Completer<void>();
    h.engine.inspectGates['vidFirst'] = gate;

    firstService.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidFirst',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidFirst',
      title: 'First Video',
      targetChatId: -1001,
      destFolder: '/YouTube/First/',
      preferredQuality: 720,
    ));
    firstService.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.playlist,
      canonicalId: 'PL_SECOND',
      canonicalUrl: 'https://www.youtube.com/playlist?list=PL_SECOND',
      title: 'Second Playlist',
      targetChatId: -1001,
      destFolder: '/YouTube/Second/',
      savePlaylistRecord: true,
    ));

    await Future<void>.delayed(const Duration(milliseconds: 30));
    final saved = await h.accountDb.loadYoutubePendingQueue();
    expect(saved.map((r) => r.canonicalId).toList(), ['vidFirst', 'PL_SECOND']);

    // Simulate app rebuild/shutdown: dispose service WITHOUT clearing DB queue.
    firstService.dispose();
    gate.complete();

    final restarted = YoutubeSyncService(
      accountDb: h.accountDb,
      engine: h.engine,
      muxer: _NoopMuxer(),
      stagingRootProvider: () async => h.stagingDir,
      resolveVault: (chatId) async => chatId == -1001 ? h.vault : null,
      resolveMasterSecret: (_) async => null,
    );
    addTearDown(restarted.dispose);
    await restarted.init();

    expect(restarted.isPaused, isTrue);
    expect(restarted.isRunning, isFalse);
    expect(
      restarted.queuedJobs.map((j) => j.request.canonicalId).toList(),
      ['vidFirst', 'PL_SECOND'],
    );
    expect(restarted.queuedJobs.first.request.preferredQuality, 720);
    expect(h.engine.downloadLog, isEmpty);

    // Resume executes both restored jobs and clears persisted queue.
    h.engine.playlistVideos['PL_SECOND'] = const [
      YoutubeVideoItem(videoId: 'vidPl2', title: 'PL2 Clip'),
    ];
    final firstId = restarted.queuedJobs.first.jobId;
    final secondId = restarted.queuedJobs.last.jobId;
    restarted.resumeSync();
    await restarted.waitForJob(firstId);
    await restarted.waitForJob(secondId);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(restarted.queuedJobs, isEmpty);
    expect(await h.accountDb.loadYoutubePendingQueue(), isEmpty);
  });

  test('cancelling all restored jobs clears persisted queue and unpauses service',
      () async {
    final h = await setupHarness();
    await h.accountDb.saveYoutubePendingQueue(const [
      YoutubeSyncRequest(
        sourceKind: YoutubeSyncSourceKind.video,
        canonicalId: 'vidRestored',
        canonicalUrl: 'https://www.youtube.com/watch?v=vidRestored',
        title: 'Restored Clip',
        targetChatId: -1001,
      ),
    ]);

    final restarted = YoutubeSyncService(
      accountDb: h.accountDb,
      engine: h.engine,
      muxer: _NoopMuxer(),
      stagingRootProvider: () async => h.stagingDir,
      resolveVault: (chatId) async => chatId == -1001 ? h.vault : null,
    );
    addTearDown(restarted.dispose);
    await restarted.init();

    expect(restarted.isPaused, isTrue);
    expect(restarted.queuedJobs, hasLength(1));

    restarted.cancelJob(restarted.queuedJobs.single.jobId);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(restarted.isPaused, isFalse);
    expect(restarted.queuedJobs, isEmpty);
    expect(await h.accountDb.loadYoutubePendingQueue(), isEmpty);

    // Newly enqueued job runs immediately after unpause.
    final nextRes = restarted.enqueue(const YoutubeSyncRequest(
      sourceKind: YoutubeSyncSourceKind.video,
      canonicalId: 'vidFresh',
      canonicalUrl: 'https://www.youtube.com/watch?v=vidFresh',
      title: 'Fresh Clip',
      targetChatId: -1001,
    ));
    await restarted.waitForJob(nextRes.jobId!);
    expect(h.engine.downloadLog, ['vidFresh']);
  });

  test('corrupted persisted queue JSON returns empty list without crashing init',
      () async {
    final dbPath = nextTestDbPath();
    final db = await IndexDb.open(databaseFactoryFfi, dbPath);
    final rawDb = await databaseFactoryFfi.openDatabase(dbPath);
    try {
      await rawDb.insert(
        'kv',
        {'key': 'youtube_pending_queue', 'value': '{not valid json'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      final decoded = await db.loadYoutubePendingQueue();
      expect(decoded, isEmpty);
      expect(
        await rawDb.query(
          'kv',
          where: 'key = ?',
          whereArgs: ['youtube_pending_queue'],
        ),
        isEmpty,
      );
      expect(YoutubeSyncRequest.fromJson({'bad': true}), isNull);
      expect(
        YoutubeSyncRequest.fromJson({
          'sourceKind': 'video',
          'canonicalId': 'abc',
          'canonicalUrl': 'https://www.youtube.com/watch?v=abc',
          'targetChatId': 1.5,
        }),
        isNull,
      );
      expect(
        YoutubeSyncRequest.fromJson({
          'sourceKind': 'video',
          'canonicalId': 'abc',
          'canonicalUrl': 'https://www.youtube.com/watch?v=abc',
          'targetChatId': -1001,
          'preferredQuality': 9999,
        })?.preferredQuality,
        1080,
      );
    } finally {
      await rawDb.close();
      await db.close();
      await deleteTestDb(dbPath);
    }
  });
}
