import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/youtube_sync_models.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/screens/youtube_sync_screen.dart';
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
  Object? downloadError;
  YoutubeSourceInfo? inspectOverride;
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
      const [];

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

      expect(find.textContaining('No YouTube playlists'), findsOneWidget);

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
      await tester.tap(find.byKey(const ValueKey('youtube-add-btn')));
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
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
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
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      // Sequential video-first download: 64 * 0.5 = 32 B out of 96 B total
      // -> 33% download stage -> 0.45 * 32/96 = 15% overall
      expect(find.textContaining('15%'), findsOneWidget);
      expect(find.textContaining('33%'), findsOneWidget);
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
      await tester.tap(find.byKey(const ValueKey('youtube-add-btn')));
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
      await tester.tap(find.byKey(const ValueKey('youtube-add-btn')));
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
      await tester.tap(find.byKey(const ValueKey('youtube-add-btn')));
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
}
