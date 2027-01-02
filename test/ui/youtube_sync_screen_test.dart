import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/youtube_sync_models.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/screens/youtube_sync_screen.dart';
import 'package:televault/widgets/drive_top_bar.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/services/vault_service.dart';
import 'package:televault/services/youtube/media_muxer_platform.dart';
import 'package:televault/services/youtube/youtube_engine.dart';
import 'package:televault/services/youtube/youtube_sync_service.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';

import '../helpers/scripted_td.dart';
import '../helpers/test_db.dart';

class _StubEngine implements YoutubeDownloaderEngine {
  Completer<void>? downloadGate;
  bool downloadReached = false;
  Object? downloadError;
  YoutubeSourceInfo? inspectOverride;
  List<YoutubeVideoItem>? playlistVideosOverride;
  int inspectCalls = 0;
  double partialRatio = 0.5;

  @override
  ParsedYoutubeUrl parseUrl(String rawUrl) => parseYoutubeUrl(rawUrl);

  @override
  Future<YoutubeSourceInfo> inspectUrl(String rawUrl) async {
    inspectCalls++;
    return inspectOverride ??
        const YoutubeSourceInfo(
          kind: YoutubeUrlKind.playlist,
          playlistId: 'PL_UI_1',
          title: 'Demo Series',
          author: 'Channel',
          videoCount: 5,
        );
  }

  @override
  Future<List<YoutubeVideoItem>> fetchPlaylistVideos(String playlistId) async =>
      playlistVideosOverride ?? const [];

  @override
  Future<YoutubeDownloadPlan> resolveDownloadPlan(
    String videoId, {
    required int preferredHeight,
  }) async =>
      YoutubeDownloadPlan(
        videoStream: YoutubeStreamRef(
          url: Uri.parse('https://example.com/$videoId/v'),
          sizeBytes: 64,
          isMuxed: false,
          qualityLabel: '${preferredHeight}p',
          containerName: 'mp4',
          codec: 'avc1',
          videoHeight: preferredHeight,
        ),
        audioStream: YoutubeStreamRef(
          url: Uri.parse('https://example.com/$videoId/a'),
          sizeBytes: 32,
          isMuxed: false,
          qualityLabel: '128kbps',
          containerName: 'mp4',
          codec: 'mp4a',
        ),
        isMuxedFallback: false,
      );

  @override
  Future<void> downloadStreamToFile(
    YoutubeStreamRef ref,
    File dest, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    await dest.parent.create(recursive: true);
    final err = downloadError;
    if (err != null) {
      throw err;
    }
    final gate = downloadGate;
    if (gate != null && !gate.isCompleted) {
      final partial = (ref.sizeBytes * partialRatio).round();
      onProgress?.call(partial, ref.sizeBytes);
      downloadReached = true;
      await gate.future;
    }
    await dest.writeAsBytes(List<int>.filled(ref.sizeBytes, 1));
    onProgress?.call(ref.sizeBytes, ref.sizeBytes);
  }

  @override
  void dispose() {}
}

class _StubMuxer implements MediaMuxer {
  @override
  Future<void> muxMp4({
    required String videoPath,
    required String audioPath,
    required String outputPath,
  }) async {
    await File(outputPath).writeAsBytes(
      const [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70],
    );
  }
}

Future<void> _waitForCondition(
  WidgetTester tester,
  FutureOr<bool> Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  await tester.runAsync(() async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await predicate()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
}

void main() {
  setUpAll(sqfliteFfiInit);

  const vaultOptions = [
    YoutubeVaultOption(chatId: -100, title: 'Primary Vault'),
    YoutubeVaultOption(chatId: -200, title: 'Movies Vault'),
  ];

  late Directory tempDir;
  late String dbPath;
  late IndexDb db;
  late _StubEngine engine;
  late YoutubeSyncService service;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('yt_ui_test_');
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    final td = ScriptedTd();
    var msgId = 500;
    td.onSend = (req) async {
      if (req['@type'] == 'sendMessage') {
        return {'id': msgId++, 'chat_id': -200};
      }
      return {'@type': 'ok'};
    };
    final moviesVault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 1, baseBackoff: Duration.zero),
      chatId: -200,
    );
    engine = _StubEngine();
    service = YoutubeSyncService(
      accountDb: db,
      engine: engine,
      muxer: _StubMuxer(),
      stagingRootProvider: () async =>
          Directory(p.join(tempDir.path, 'youtube_staging')),
      resolveVault: (chatId) async => chatId == -200 ? moviesVault : null,
    );
    await service.init();
  });

  tearDown(() async {
    service.dispose();
    await db.close();
    await deleteTestDb(dbPath);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets(
    'YoutubeSyncScreen lets user pick target vault, defaults encryption OFF, and opens card folder at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);
      final opened = <(int, String)>[];

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -100,
                onOpenFolder: (chatId, folder) => opened.add((chatId, folder)),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Defaults to YouTube Sync view with idle card
      expect(find.byKey(const ValueKey('youtube-section-dropdown')), findsOneWidget);
      expect(find.text('No active YouTube sync'), findsOneWidget);

      // Switch to Playlists via dropdown and verify empty state
      await tester.tap(find.byKey(const ValueKey('youtube-section-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youtube-section-opt-playlist')));
      await tester.pumpAndSettle();
      expect(find.textContaining('No YouTube playlists'), findsOneWidget);

      // Switch back to YouTube Sync via dropdown
      await tester.tap(find.byKey(const ValueKey('youtube-section-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youtube-section-opt-sync')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('youtube-more-btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('youtube-more-options-sheet')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('youtube-more-vault-option')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('youtube-vault-picker-sheet')),
        findsOneWidget,
      );
      await tester.tap(find.text('Movies Vault').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('youtube-url-field')),
        'https://www.youtube.com/playlist?list=PL_UI_1',
      );
      await tester.tap(find.byKey(const ValueKey('youtube-customize-btn')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('youtube-preview-thumb')),
        findsOneWidget,
      );
      final folderField = tester.widget<TextField>(
        find.byKey(const ValueKey('youtube-config-folder-field')),
      );
      expect(folderField.controller?.text, isEmpty);
      expect(
        folderField.decoration?.hintText,
        defaultYoutubePlaylistFolder('Demo Series'),
      );

      final encryptSwitch = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('youtube-encrypt-switch')),
      );
      expect(encryptSwitch.value, isFalse);

      await tester.ensureVisible(find.text('Save playlist'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save playlist'));
      await _waitForCondition(
        tester,
        () async =>
            service.playlists.isNotEmpty &&
            (await service.loadQuickPrefs()).prefs?.targetChatId == -200,
      );
      await tester.pumpAndSettle();

      final expectedFolder = defaultYoutubePlaylistFolder('Demo Series');
      expect(service.playlists.single.playlist.targetChatId, -200);
      expect(find.text('Demo Series'), findsOneWidget);
      expect(
        find.text('Movies Vault · $expectedFolder'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Movies Vault · $expectedFolder'));
      await tester.pump();
      expect(opened, [(-200, expectedFolder)]);

      await tester.tap(find.byIcon(Icons.folder_open_outlined));
      await tester.pump();
      expect(opened, [(-200, expectedFolder), (-200, expectedFolder)]);
    },
  );

  testWidgets(
    'Active sync card displays vault and folder after single-video sync and opens folder on tap',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);
      final opened = <(int, String)>[];

      await tester.runAsync(() async {
        await service.importSingleVideo(
          video: const YoutubeVideoItem(videoId: 'vid_ui_1', title: 'Single Clip'),
          destFolder: kYoutubeSingleVideosFolder,
          targetChatId: -200,
          preferredQuality: 1080,
          encryptEnabled: false,
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (chatId, folder) => opened.add((chatId, folder)),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Movies Vault · $kYoutubeSingleVideosFolder'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('youtube-active-open-folder-btn')));
      await tester.pump();
      expect(opened, [(-200, kYoutubeSingleVideosFolder)]);
    },
  );

  testWidgets(
    'Active sync card shows overall percent, stage percent, bytes, and 3-step indicators at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);
      engine.downloadGate = Completer<void>();
      engine.downloadReached = false;

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      Future<void>? syncFuture;
      await tester.runAsync(() async {
        syncFuture = service.importSingleVideo(
          video: const YoutubeVideoItem(videoId: 'vid_pct_1', title: 'HD Clip'),
          destFolder: kYoutubeSingleVideosFolder,
          targetChatId: -200,
          preferredQuality: 1080,
          encryptEnabled: false,
        );
      });
      await _waitForCondition(tester, () => engine.downloadReached);
      await tester.pump();

      // Sequential video-first download: 64 * 0.5 = 32 B out of 96 B total
      // -> 33% download stage -> 0.45 * 32/96 = 15% overall
      expect(find.byKey(const ValueKey('youtube-active-thumb')), findsOneWidget);
      expect(find.textContaining('15%'), findsWidgets);
      expect(find.textContaining('33%'), findsWidgets);
      expect(find.textContaining('32 B / 96 B'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Mux MP4'), findsOneWidget);
      expect(find.text('Upload'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.runAsync(() async {
        engine.downloadGate!.complete();
        await syncFuture;
      });
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('youtube-active-thumb')), findsOneWidget);
      expect(find.textContaining('100%'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Active sync card shows 0% and error message instead of fake 100% when download fails',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);
      engine.downloadError = const HttpException('HTTP 403');

      await tester.runAsync(() async {
        await service.importSingleVideo(
          video: const YoutubeVideoItem(videoId: 'vid_err_1', title: 'Blocked Clip'),
          destFolder: kYoutubeSingleVideosFolder,
          targetChatId: -200,
          preferredQuality: 1080,
          encryptEnabled: false,
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('0%'), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-active-error')), findsOneWidget);
      expect(find.textContaining('HTTP 403'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('youtube-active-open-folder-btn')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Add single video sheet displays estimated sizes per quality at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      engine.inspectOverride = const YoutubeSourceInfo(
        kind: YoutubeUrlKind.video,
        videoId: 'vid_sz_ui',
        title: 'Size Preview Clip',
        author: 'Creator',
        videoCount: 1,
        videos: [
          YoutubeVideoItem(
            videoId: 'vid_sz_ui',
            title: 'Size Preview Clip',
            duration: Duration(minutes: 5),
          ),
        ],
        qualitySizeBytes: {
          1080: 120 * 1024 * 1024,
          720: 60 * 1024 * 1024,
          480: 30 * 1024 * 1024,
          360: 15 * 1024 * 1024,
        },
      );

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.enterText(
        find.byKey(const ValueKey('youtube-url-field')),
        'https://www.youtube.com/watch?v=vid_sz_ui',
      );
      await tester.tap(find.byKey(const ValueKey('youtube-customize-btn')));
      await tester.pumpAndSettle();

      expect(find.text('1080p · ~120 MB'), findsOneWidget);
      expect(find.text('720p · ~60.0 MB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Add unfocuses keyboard and reuses cached inspect result after dismissing sheet',
    (tester) async {
      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.en);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.enterText(
        find.byKey(const ValueKey('youtube-url-field')),
        'https://www.youtube.com/playlist?list=PL_UI_1',
      );
      await tester.tap(find.byKey(const ValueKey('youtube-customize-btn')));
      await tester.pumpAndSettle();

      expect(engine.inspectCalls, 1);
      expect(find.byKey(const ValueKey('youtube-preview-thumb')), findsOneWidget);

      // Dismiss bottom sheet by tapping outside barrier
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('youtube-preview-thumb')), findsNothing);

      // Same playlist ID with tracking query param hits normalized cache
      await tester.enterText(
        find.byKey(const ValueKey('youtube-url-field')),
        'https://www.youtube.com/playlist?list=PL_UI_1&si=abc123',
      );
      await tester.tap(find.byKey(const ValueKey('youtube-customize-btn')));
      await tester.pumpAndSettle();

      expect(engine.inspectCalls, 1);
      expect(find.byKey(const ValueKey('youtube-preview-thumb')), findsOneWidget);
      final urlField = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const ValueKey('youtube-url-field')),
          matching: find.byType(EditableText),
        ),
      );
      expect(urlField.focusNode.hasFocus, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'One-tap quick sync enqueues without opening sheet, keeps invalid/duplicate URL, and handles mixed scope',
    (tester) async {
      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.vi);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Invalid URL stays in input
      await tester.enterText(
        find.byKey(const ValueKey('youtube-url-field')),
        'not-a-youtube-url',
      );
      await tester.tap(find.byKey(const ValueKey('youtube-add-btn')));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('youtube-url-field')))
            .controller
            ?.text,
        'not-a-youtube-url',
      );

      // Mixed URL shows scope chips defaulting to This video
      await tester.enterText(
        find.byKey(const ValueKey('youtube-url-field')),
        'https://www.youtube.com/watch?v=mixVid1&list=PL_MIX_1&index=3',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('youtube-scope-video')), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-scope-playlist')), findsOneWidget);
      expect(
        tester.widget<ChoiceChip>(find.byKey(const ValueKey('youtube-scope-video')))
            .selected,
        isTrue,
      );

      // Hold download so we can verify button switches to Add to queue
      engine.downloadGate = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('youtube-scope-playlist')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('youtube-add-btn')));
      await tester.pump();

      // URL cleared immediately and no configure sheet opened
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('youtube-url-field')))
            .controller
            ?.text,
        isEmpty,
      );
      expect(find.byKey(const ValueKey('youtube-preview-thumb')), findsNothing);
      expect(find.text('Thêm vào hàng đợi'), findsOneWidget);

      // Enqueue a second video while first is pending, then verify queued card
      await tester.enterText(
        find.byKey(const ValueKey('youtube-url-field')),
        'https://www.youtube.com/watch?v=secondVid',
      );
      await tester.tap(find.byKey(const ValueKey('youtube-add-btn')));
      await tester.pump();
      expect(find.byKey(const ValueKey('youtube-queued-list-card')), findsOneWidget);
      final secondJob = service.queuedJobs.last;
      expect(
        find.byKey(ValueKey('youtube-queued-thumb-${secondJob.jobId}')),
        findsOneWidget,
      );

      // Duplicate of secondVid stays in field
      await tester.enterText(
        find.byKey(const ValueKey('youtube-url-field')),
        'https://youtu.be/secondVid',
      );
      await tester.tap(find.byKey(const ValueKey('youtube-add-btn')));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('youtube-url-field')))
            .controller
            ?.text,
        'https://youtu.be/secondVid',
      );

      engine.downloadGate!.complete();
      await _waitForCondition(tester, () => !service.hasPendingWork);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in const [Size(320, 640), Size(390, 844)]) {
    for (final locale in const [AppLocale.vi, AppLocale.en]) {
      testWidgets(
        'Quick sync layout has no overflow at ${size.width.toInt()}x${size.height.toInt()} (${locale.name}) with keyboard',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final settings = AppSettingsProvider();
          await settings.setLocale(locale);

          await tester.pumpWidget(
            ChangeNotifierProvider.value(
              value: settings,
              child: MaterialApp(
                theme: CrawlerTheme.dark(),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: size,
                    viewInsets: const EdgeInsets.only(bottom: 260),
                  ),
                  child: Scaffold(
                    body: YoutubeSyncScreen(
                      syncService: service,
                      vaultOptions: vaultOptions,
                      defaultChatId: -200,
                      onOpenFolder: (_, _) {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.enterText(
            find.byKey(const ValueKey('youtube-url-field')),
            'https://www.youtube.com/watch?v=v12345&list=PL_OVERFLOW',
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'Playlist view supports + Add link shortcut and running badge jumps back to Sync view at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.vi);

      await tester.runAsync(() async {
        await service.savePlaylist(
          YoutubePlaylistRecord(
            playlistId: 'PL_JUMP_1',
            url: 'https://www.youtube.com/playlist?list=PL_JUMP_1',
            title: 'Jump Test Playlist',
            destFolder: '/YouTube/Jump/',
            targetChatId: -200,
            createdAt: DateTime.now().toUtc(),
          ),
        );
      });

      engine.playlistVideosOverride = const [
        YoutubeVideoItem(videoId: 'v_jump_1', title: 'Jump Video 1'),
      ];
      engine.inspectOverride = const YoutubeSourceInfo(
        kind: YoutubeUrlKind.playlist,
        playlistId: 'PL_JUMP_1',
        title: 'Jump Test Playlist',
        videoCount: 1,
        videos: [
          YoutubeVideoItem(videoId: 'v_jump_1', title: 'Jump Video 1'),
        ],
      );
      engine.downloadGate = Completer<void>();

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Switch to Playlist view via dropdown
      await tester.tap(find.byKey(const ValueKey('youtube-section-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youtube-section-opt-playlist')));
      await tester.pumpAndSettle();
      expect(find.text('1 playlist đã lưu'), findsOneWidget);
      expect(find.text('Jump Test Playlist'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Test "+ Thêm link mới" shortcut jumps back to Sync view
      await tester.tap(find.byKey(const ValueKey('youtube-playlist-add-link-btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('youtube-url-field')), findsOneWidget);

      // Switch back to Playlist view and start a sync
      await tester.tap(find.byKey(const ValueKey('youtube-section-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youtube-section-opt-playlist')));
      await tester.pumpAndSettle();

      Future<void>? syncFuture;
      engine.downloadReached = false;
      await tester.runAsync(() async {
        syncFuture = service.syncPlaylist('PL_JUMP_1');
      });
      await _waitForCondition(tester, () => engine.downloadReached);
      await tester.pump();

      // Running badge appears and tapping it jumps to Sync view with active thumb
      final runningBadge =
          find.byKey(const ValueKey('youtube-playlist-running-badge-PL_JUMP_1'));
      expect(runningBadge, findsOneWidget);
      await tester.tap(runningBadge);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('youtube-active-thumb')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.runAsync(() async {
        engine.downloadGate!.complete();
        await syncFuture;
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DriveTopBar hosts YouTube sub-tab dropdown with no duplicate header in YoutubeSyncScreen at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.vi);
      final driveUi = DriveUiProvider()..setSection(DriveSection.youtube);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: driveUi),
          ],
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: Column(
                children: [
                  const DriveTopBar(showCompactMenuButton: true),
                  Expanded(
                    child: YoutubeSyncScreen(
                      syncService: service,
                      vaultOptions: vaultOptions,
                      defaultChatId: -200,
                      onOpenFolder: (_, _) {},
                      showHeader: false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('youtube-section-dropdown')), findsNothing);
      expect(find.byKey(const ValueKey('header-youtube-section-picker')), findsOneWidget);
      expect(find.text('Đồng bộ YouTube'), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-more-btn')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('header-youtube-section-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youtube-section-opt-playlist')));
      await tester.pumpAndSettle();

      expect(find.text('0 playlist đã lưu'), findsOneWidget);
      expect(find.text('Playlist'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('youtube-playlist-add-link-btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('youtube-url-field')), findsOneWidget);
      expect(find.text('Đồng bộ YouTube'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Customize button opens Quick sync settings sheet when URL is empty and persists defaults at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.vi);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -100,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('youtube-customize-btn')));
      await tester.pumpAndSettle();

      expect(engine.inspectCalls, 0);
      expect(
        find.byKey(const ValueKey('youtube-quick-prefs-sheet')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('youtube-quick-vault-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Movies Vault').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('youtube-quick-folder-field')),
        '/YouTube/Clips/',
      );
      await tester.tap(find.byKey(const ValueKey('youtube-quick-quality-720')));
      await tester.pump();

      final encryptSwitch = find.byKey(const ValueKey('youtube-quick-encrypt-switch'));
      await tester.ensureVisible(encryptSwitch);
      await tester.tap(encryptSwitch);
      await tester.pump();

      final saveBtn = find.byKey(const ValueKey('youtube-quick-prefs-save-btn'));
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await _waitForCondition(
        tester,
        () async => (await service.loadQuickPrefs()).prefs?.targetChatId == -200,
      );
      await tester.pumpAndSettle();

      expect(find.text('Movies Vault · 720p · Mã hoá bật'), findsOneWidget);
      final loaded = await tester.runAsync(() => service.loadQuickPrefs());
      expect(loaded?.prefs?.targetChatId, -200);
      expect(loaded?.prefs?.preferredQuality, 720);
      expect(loaded?.prefs?.encryptEnabled, isTrue);
      expect(loaded?.prefs?.customVideoFolder, '/YouTube/Clips/');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Active sync card displays all videos in a multi-video playlist batch at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.vi);

      await tester.runAsync(() async {
        await service.savePlaylist(
          YoutubePlaylistRecord(
            playlistId: 'PL_LIST_3',
            url: 'https://www.youtube.com/playlist?list=PL_LIST_3',
            title: 'Three Video Batch',
            destFolder: '/YouTube/Batch/',
            targetChatId: -200,
            createdAt: DateTime.now().toUtc(),
          ),
        );
      });

      const batchVideos = [
        YoutubeVideoItem(videoId: 'v_list_1', title: 'Batch Video One'),
        YoutubeVideoItem(videoId: 'v_list_2', title: 'Batch Video Two'),
        YoutubeVideoItem(videoId: 'v_list_3', title: 'Batch Video Three'),
      ];
      engine.playlistVideosOverride = batchVideos;
      engine.inspectOverride = const YoutubeSourceInfo(
        kind: YoutubeUrlKind.playlist,
        playlistId: 'PL_LIST_3',
        title: 'Three Video Batch',
        videoCount: 3,
        videos: batchVideos,
      );
      engine.downloadGate = Completer<void>();

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      Future<void>? syncFuture;
      engine.downloadReached = false;
      await tester.runAsync(() async {
        syncFuture = service.syncPlaylist('PL_LIST_3');
      });
      await _waitForCondition(tester, () => engine.downloadReached);
      await tester.pump();

      expect(
        find.byKey(const ValueKey('youtube-active-items-list')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('youtube-run-item-v_list_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-run-item-v_list_2')), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-run-item-v_list_3')), findsOneWidget);
      expect(find.text('Batch Video Two'), findsOneWidget);
      expect(find.text('Batch Video Three'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Collapse and re-expand batch video list
      await tester.tap(find.byKey(const ValueKey('youtube-active-items-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('youtube-active-items-list')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('youtube-active-items-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('youtube-active-items-list')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.runAsync(() async {
        engine.downloadGate!.complete();
        await syncFuture;
      });
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('youtube-run-item-v_list_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-run-item-v_list_2')), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-run-item-v_list_3')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Restored paused queue displays Soft Primary banner and Resume CTA at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.vi);

      final restoredDbPath = nextTestDbPath();
      final restoredDb = await tester.runAsync(
        () => IndexDb.open(databaseFactoryFfi, restoredDbPath),
      );
      addTearDown(() async {
        await restoredDb!.close();
        await deleteTestDb(restoredDbPath);
      });
      await tester.runAsync(() async {
        await restoredDb!.saveYoutubePendingQueue(const [
          YoutubeSyncRequest(
            sourceKind: YoutubeSyncSourceKind.video,
            canonicalId: 'v_paused_1',
            canonicalUrl: 'https://www.youtube.com/watch?v=v_paused_1',
            title: 'Restored Video 1',
            targetChatId: -200,
          ),
        ]);
      });

      final restoredService = YoutubeSyncService(
        accountDb: restoredDb!,
        engine: engine,
        muxer: _StubMuxer(),
        stagingRootProvider: () async =>
            Directory(p.join(tempDir.path, 'restored_staging')),
        resolveVault: (_) async => null,
      );
      addTearDown(restoredService.dispose);
      await tester.runAsync(() => restoredService.init());

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: restoredService,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('youtube-paused-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-resume-btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('youtube-queued-list-card')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Redesigned Playlist card shows placeholder thumbnail, quick Retry failed, and inline progress at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = AppSettingsProvider();
      await settings.setLocale(AppLocale.vi);

      await tester.runAsync(() async {
        await service.savePlaylist(
          YoutubePlaylistRecord(
            playlistId: 'PL_REDESIGN',
            url: 'https://www.youtube.com/playlist?list=PL_REDESIGN',
            title: 'Redesigned Playlist',
            destFolder: '/YouTube/Redesign/',
            targetChatId: -200,
            createdAt: DateTime.now().toUtc(),
          ),
        );
        await db.upsertYoutubeSyncedVideo(const YoutubeSyncedVideoRecord(
          playlistId: 'PL_REDESIGN',
          videoId: 'v_ok',
          title: 'OK Video',
          vaultPath: '/YouTube/Redesign/OK [v_ok].mp4',
          status: YoutubeSyncedVideoStatus.synced,
        ));
        await db.upsertYoutubeSyncedVideo(const YoutubeSyncedVideoRecord(
          playlistId: 'PL_REDESIGN',
          videoId: 'v_fail',
          title: 'Failed Video',
          vaultPath: '/YouTube/Redesign/Fail [v_fail].mp4',
          status: YoutubeSyncedVideoStatus.failed,
          error: 'HTTP 500',
        ));
        await service.refreshPlaylists();
      });

      engine.playlistVideosOverride = const [
        YoutubeVideoItem(videoId: 'v_fail', title: 'Failed Video'),
      ];
      engine.inspectOverride = const YoutubeSourceInfo(
        kind: YoutubeUrlKind.playlist,
        playlistId: 'PL_REDESIGN',
        title: 'Redesigned Playlist',
        videoCount: 1,
        videos: [
          YoutubeVideoItem(videoId: 'v_fail', title: 'Failed Video'),
        ],
      );
      engine.downloadGate = Completer<void>();

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            theme: CrawlerTheme.dark(),
            home: Scaffold(
              body: YoutubeSyncScreen(
                syncService: service,
                vaultOptions: vaultOptions,
                defaultChatId: -200,
                onOpenFolder: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('youtube-section-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youtube-section-opt-playlist')));
      await tester.pumpAndSettle();

      // Uniform placeholder thumbnail rendered even when thumbnailUrl is null
      expect(
        find.byKey(const ValueKey('youtube-playlist-thumb-PL_REDESIGN')),
        findsOneWidget,
      );
      // Quick Retry failed button rendered when failedCount > 0
      expect(
        find.byKey(const ValueKey('youtube-playlist-retry-btn-PL_REDESIGN')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // 3-dot menu opens bottom sheet with all actions
      await tester.tap(
        find.byKey(const ValueKey('youtube-playlist-menu-btn-PL_REDESIGN')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('youtube-playlist-actions-sheet')),
        findsOneWidget,
      );
      expect(find.text('Chỉnh sửa playlist'), findsOneWidget);
      expect(find.text('Thử lại video lỗi'), findsOneWidget);
      expect(find.text('Mở thư mục trong kho'), findsOneWidget);
      expect(find.text('Xoá playlist'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('youtube-playlist-actions-sheet')),
        findsNothing,
      );

      // Verify Sync and Retry failed sit on the same row (480px accounts for Ahem 1em-wide test glyphs)
      tester.view.physicalSize = const Size(480, 640);
      await tester.pumpAndSettle();
      final syncCenter = tester.getCenter(
        find.byKey(const ValueKey('youtube-playlist-sync-btn-PL_REDESIGN')),
      );
      final retryCenter = tester.getCenter(
        find.byKey(const ValueKey('youtube-playlist-retry-btn-PL_REDESIGN')),
      );
      expect((syncCenter.dy - retryCenter.dy).abs(), lessThan(4.0));

      Future<void>? syncFuture;
      engine.downloadReached = false;
      await tester.runAsync(() async {
        syncFuture = service.syncPlaylist('PL_REDESIGN');
      });
      await _waitForCondition(tester, () => engine.downloadReached);
      await tester.pump();

      // Switch back to Playlist view while syncing to check inline progress bar
      await tester.tap(find.byKey(const ValueKey('youtube-section-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youtube-section-opt-playlist')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('youtube-playlist-progress-PL_REDESIGN')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.runAsync(() async {
        engine.downloadGate!.complete();
        await syncFuture;
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
