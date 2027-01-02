import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/video_player_preferences.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/providers/tv_session_provider.dart';
import 'package:televault/screens/tv/tv_root_app.dart';
import 'package:televault/screens/tv/tv_video_player_screen.dart';
import 'package:televault/screens/tv_management/tv_devices_screen.dart';
import 'package:televault/screens/tv_management/tv_pairing_wizard_screen.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/tv/tv_lan_client.dart';
import 'package:televault/services/tv/tv_lan_server.dart';
import 'package:televault/services/tv/tv_paired_devices_store.dart';
import 'package:televault/widgets/tv/tv_media_thumbnail.dart';
import 'package:televault/widgets/vault_cover_thumbnail.dart';
import 'package:televault/widgets/vault_video_thumbnail.dart';

void main() {
  late Directory tempDir;
  late AppSecureStorage storage;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('televault_tv_ui_test_');
    storage = AppSecureStorage(supportDirectory: () async => tempDir);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Widget buildApp(TvSessionProvider tv, AppSettingsProvider settings) =>
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: tv),
        ],
        child: const TvRootApp(),
      );

  testWidgets('Unpaired TV boots to QR screen, regenerates QR, shows confirm modal at 720p',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Liên kết Android TV'), findsOneWidget);
    expect(find.text('Tạo lại mã'), findsOneWidget);

    final firstSession = tv.activeQr!.sessionId;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tv.activeQr!.sessionId, isNot(firstSession));

    // Incoming pairing request triggers confirm modal with 6-digit code
    tv.onPairingRequest(const TvIncomingPairingRequest(
      sessionId: 'sess-incoming',
      phoneName: 'Điện thoại phòng khách rất dài để kiểm tra tràn bố cục',
      verificationCode: '482910',
      controllerPublicKeyBase64: 'pub',
    ));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('482910'), findsOneWidget);
    expect(find.text('Xác nhận'), findsOneWidget);
    expect(find.text('Từ chối'), findsOneWidget);

    // Reject returns cleanly to QR screen
    await tester.tap(find.text('Từ chối'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('482910'), findsNothing);
    expect(find.text('Liên kết Android TV'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Ready TV with no allowed vaults renders empty guidance at 1080p',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1920, 1080));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    tv.phase = TvSessionPhase.ready;
    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Chưa có Vault nào được cấp quyền'), findsOneWidget);
    expect(find.text('Trang chủ'), findsOneWidget);
    expect(find.text('Thư mục'), findsOneWidget);
    expect(find.text('Tìm kiếm'), findsOneWidget);

    // Navigate to Folders tab via tap/enter
    await tester.tap(find.text('Thư mục'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Thư mục này chưa có ảnh hoặc video.'), findsOneWidget);

    // Navigate to Search tab
    await tester.tap(find.text('Tìm kiếm'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Không tìm thấy kết quả phù hợp.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Mobile TvDevicesScreen empty state shows 4-step guide and CTA at 360px',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final store = TvPairedDevicesStore(storage: storage);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(
          home: TvDevicesScreen(store: store, client: TvLanClient()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cách kết nối Android TV (4 bước)'), findsOneWidget);
    expect(find.text('Cùng mạng Wi-Fi'), findsOneWidget);
    expect(find.text('Quét mã QR trên TV'), findsOneWidget);
    expect(find.text('Xác nhận mã 6 số'), findsOneWidget);
    expect(find.text('Chọn Vault & đăng nhập'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('tv_devices_add_primary_btn')),
      findsOneWidget,
    );
  });

  testWidgets('Mobile TvPairingWizardScreen renders 4-step progress header at 360px',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final session = SessionProvider();
    addTearDown(session.dispose);
    final store = TvPairedDevicesStore(storage: storage);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: session),
        ],
        child: MaterialApp(
          home: TvPairingWizardScreen(store: store, client: TvLanClient()),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Quét QR'), findsOneWidget);
    expect(find.text('Xác nhận'), findsOneWidget);
    expect(find.text('Chọn Vault'), findsOneWidget);
    expect(find.text('Đăng nhập'), findsOneWidget);
    expect(
      find.text('Trên điện thoại: Hướng camera vào mã QR đang hiện trên màn hình TV.'),
      findsOneWidget,
    );
  });

  testWidgets('Syncing TV displays live stage message and scanned item count at 720p',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    tv.phase = TvSessionPhase.syncing;
    tv.debugSetSyncProgress(stage: 'Đang đồng bộ Phim gia đình...', scanned: 420);

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Đang đồng bộ Phim gia đình...'), findsOneWidget);
    expect(find.text('420 mục đã quét'), findsOneWidget);
    expect(
      find.textContaining('Lần đầu mở kho lớn có thể mất vài phút'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home shows root folders row and TvFoldersView navigates nested paths including .tvenc',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final now = DateTime.utc(2027, 1, 2);
    tv.debugSetActiveVaultForTest(
      chatId: -1003,
      title: 'Phim AI',
      entries: [
        VaultEntry(
          messageId: 1,
          path: '/Phim lẻ/Hành động/Clip_1.mp4',
          size: 1024,
          sha256: 'a',
          mtime: now,
        ),
        VaultEntry(
          messageId: 2,
          path: '/Phim lẻ/Secret_clip.mp4.tvenc',
          size: 2048,
          sha256: 'b',
          mtime: now,
          enc: const VaultEncryptionMeta(origExt: 'mp4'),
        ),
        VaultEntry(
          messageId: 3,
          path: '/Ảnh/Poster.gif',
          size: 512,
          sha256: 'c',
          mtime: now,
        ),
      ],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    // Root folders appear directly on Home screen below Hero.
    expect(find.text('Phim lẻ'), findsOneWidget);
    expect(find.text('Ảnh'), findsOneWidget);
    expect(find.text('2 mục'), findsOneWidget);
    expect(find.text('1 mục'), findsOneWidget);

    // Clicking a root folder on Home jumps straight into '/Phim lẻ/'.
    await tester.tap(find.text('Phim lẻ'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Phim AI  ›  /Phim lẻ/'), findsOneWidget);
    expect(find.text('Hành động'), findsOneWidget);
    expect(find.text('Secret_clip.mp4'), findsOneWidget);

    // Going deeper into '/Phim lẻ/Hành động/' works cleanly.
    await tester.tap(find.text('Hành động'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Phim AI  ›  /Phim lẻ/Hành động/'), findsOneWidget);
    expect(find.text('Clip_1.mp4'), findsOneWidget);

    // Going back up returns to parent folder, then root.
    await tester.tap(find.text('Lên một cấp'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Phim AI  ›  /Phim lẻ/'), findsOneWidget);

    await tester.tap(find.text('Lên một cấp'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Phim AI  ›  /'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Back and ArrowUp from TvSearchView return to Home and menu bar',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    tv.debugSetActiveVaultForTest(
      chatId: -1003,
      title: 'Phim AI',
      entries: [
        VaultEntry(
          messageId: 1,
          path: '/Phim/Clip.mp4',
          size: 1024,
          sha256: 'a',
          mtime: DateTime.utc(2027, 1, 2),
        ),
      ],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    // Open Search tab
    await tester.tap(find.text('Tìm kiếm'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(TextField), findsOneWidget);

    // Pressing Escape (same handler as GoBack) from Search returns to Home.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Duyệt thư mục'), findsOneWidget);

    // Open Search again and verify ArrowUp also returns to menu/Home.
    await tester.tap(find.text('Tìm kiếm'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(TextField), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Duyệt thư mục'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('pickRepresentativeVideoForFolder prefers direct streamable video and skips ignored files', () {
    final now = DateTime.utc(2027, 1, 2);
    final entries = [
      VaultEntry(
        messageId: 1,
        path: '/Movies/poster.jpg',
        size: 100,
        sha256: 'a',
        mtime: now,
      ),
      VaultEntry(
        messageId: 2,
        path: '/Movies/Sub/nested_a.mp4',
        size: 100,
        sha256: 'b',
        mtime: now,
      ),
      VaultEntry(
        messageId: 3,
        path: '/Movies/secret.mp4.tvenc',
        size: 100,
        sha256: 'c',
        mtime: now,
        enc: const VaultEncryptionMeta(origExt: 'mp4'),
      ),
      VaultEntry(
        messageId: 4,
        path: '/Movies/z_direct.mp4',
        size: 100,
        sha256: 'd',
        mtime: now,
      ),
      VaultEntry(
        messageId: 5,
        path: '/Movies/a_direct.mp4',
        size: 100,
        sha256: 'e',
        mtime: now,
      ),
      VaultEntry(
        messageId: 6,
        path: '/Movies/.trash/ignored.mp4',
        size: 100,
        sha256: 'f',
        mtime: now,
      ),
      VaultEntry(
        messageId: 7,
        path: '/EmptyImages/cover.png',
        size: 100,
        sha256: 'g',
        mtime: now,
      ),
    ];

    expect(
      pickRepresentativeVideoForFolder(entries, '/Movies/')?.messageId,
      5,
    );
    expect(
      pickRepresentativeVideoForFolder(entries, '/Movies/Sub/')?.messageId,
      2,
    );
    expect(
      pickRepresentativeVideoForFolder(entries, '/EmptyImages/'),
      isNull,
    );
  });

  testWidgets('TV Home and Folders mount VaultCoverThumbnail and VaultVideoThumbnail appropriately',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final now = DateTime.utc(2027, 1, 2);
    tv.debugSetActiveVaultForTest(
      chatId: -1003,
      title: 'Media Vault',
      entries: [
        VaultEntry(
          messageId: 10,
          path: '/WithCover/cover.jpg',
          size: 512,
          sha256: 'c1',
          mtime: now,
        ),
        VaultEntry(
          messageId: 11,
          path: '/WithCover/clip.mp4',
          size: 2048,
          sha256: 'v1',
          mtime: now,
        ),
        VaultEntry(
          messageId: 20,
          path: '/OnlyVideos/ep1.mp4',
          size: 4096,
          sha256: 'v2',
          mtime: now,
        ),
      ],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    // On Home: Hero backdrop + 'WithCover' folder + 'Recently added' rail mount cover & video thumbnails.
    expect(find.byType(VaultCoverThumbnail), findsWidgets);
    expect(find.byType(VaultVideoThumbnail), findsWidgets);

    // Navigate into 'WithCover' folder: image uses VaultCoverThumbnail, video uses VaultVideoThumbnail.
    await tester.tap(find.text('WithCover'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(VaultCoverThumbnail), findsOneWidget);
    expect(find.byType(VaultVideoThumbnail), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('computeSubfolderRepresentativeVideos computes direct-first videos in one pass', () {
    final now = DateTime.utc(2027, 1, 2);
    final entries = [
      VaultEntry(
        messageId: 1,
        path: '/Root/FolderA/Sub/nested.mp4',
        size: 100,
        sha256: 'a',
        mtime: now,
      ),
      VaultEntry(
        messageId: 2,
        path: '/Root/FolderA/z_direct.mp4',
        size: 100,
        sha256: 'b',
        mtime: now,
      ),
      VaultEntry(
        messageId: 3,
        path: '/Root/FolderA/a_direct.mp4',
        size: 100,
        sha256: 'c',
        mtime: now,
      ),
      VaultEntry(
        messageId: 4,
        path: '/Root/FolderB/Sub/only_nested.mp4',
        size: 100,
        sha256: 'd',
        mtime: now,
      ),
      VaultEntry(
        messageId: 5,
        path: '/Root/FolderC/secret.mp4.tvenc',
        size: 100,
        sha256: 'e',
        mtime: now,
        enc: const VaultEncryptionMeta(origExt: 'mp4'),
      ),
    ];

    final map = computeSubfolderRepresentativeVideos(entries, '/Root/');
    expect(map['FolderA']?.messageId, 3);
    expect(map['FolderB']?.messageId, 4);
    expect(map.containsKey('FolderC'), isFalse);
  });

  testWidgets('TV theme toggle switches dark/light mode and persists across reload',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    tv.debugSetActiveVaultForTest(
      chatId: -1003,
      title: 'Phim Gia Đình',
      entries: [
        VaultEntry(
          messageId: 1,
          path: '/Phim/Demo.mp4',
          size: 1024,
          sha256: 'a',
          mtime: DateTime.utc(2027, 1, 2),
        ),
      ],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    expect(tv.themeMode, ThemeMode.dark);
    expect(find.text('Giao diện sáng'), findsOneWidget);
    expect(find.text('Mới thêm gần đây'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('tv_theme_toggle_btn')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(tv.themeMode, ThemeMode.light);
    expect(find.text('Giao diện tối'), findsOneWidget);

    // Reload a fresh TvSessionProvider backed by the same storage and confirm persistence.
    final tv2 = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
    );
    await tester.runAsync(() => tv2.start());
    addTearDown(tv2.dispose);
    expect(tv2.themeMode, ThemeMode.light);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TvFoldersView filter chips narrow grid by folder, video, and image at 1080p',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1920, 1080));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final now = DateTime.utc(2027, 1, 2);
    tv.debugSetActiveVaultForTest(
      chatId: -1003,
      title: 'Kho Phim',
      entries: [
        VaultEntry(
          messageId: 1,
          path: '/SubDir/Inside.mp4',
          size: 100,
          sha256: 'a',
          mtime: now,
        ),
        VaultEntry(
          messageId: 2,
          path: '/RootVideo.mp4',
          size: 200,
          sha256: 'b',
          mtime: now,
        ),
        VaultEntry(
          messageId: 3,
          path: '/RootPhoto.jpg',
          size: 300,
          sha256: 'c',
          mtime: now,
        ),
      ],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('Thư mục').first);
    await tester.pump(const Duration(milliseconds: 100));

    // All shows folder + video + image.
    expect(find.text('SubDir'), findsOneWidget);
    expect(find.text('RootVideo.mp4'), findsOneWidget);
    expect(find.text('RootPhoto.jpg'), findsOneWidget);

    // Filter to Video only.
    await tester.tap(find.text('Video'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('SubDir'), findsNothing);
    expect(find.text('RootVideo.mp4'), findsOneWidget);
    expect(find.text('RootPhoto.jpg'), findsNothing);

    // Filter to Ảnh only.
    await tester.tap(find.text('Ảnh'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('SubDir'), findsNothing);
    expect(find.text('RootVideo.mp4'), findsNothing);
    expect(find.text('RootPhoto.jpg'), findsOneWidget);

    // Filter back to Tất cả.
    await tester.tap(find.text('Tất cả'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('SubDir'), findsOneWidget);
    expect(find.text('RootVideo.mp4'), findsOneWidget);
    expect(find.text('RootPhoto.jpg'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TvHomeView shows loading progress while switching vaults and TvFoldersView keys grid by folder',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final now = DateTime.utc(2027, 1, 2);
    tv.debugSetActiveVaultForTest(
      chatId: -1004,
      title: 'Anime',
      entries: [
        VaultEntry(
          messageId: 1,
          path: '/Naruto/Ep01.mp4',
          size: 1024,
          sha256: 'a',
          mtime: now,
        ),
        VaultEntry(
          messageId: 2,
          path: '/Naruto/Ep02.mp4',
          size: 1024,
          sha256: 'b',
          mtime: now,
        ),
      ],
    );

    tv.debugSetLoadingVaultForTest(
      loading: true,
      stage: 'Đang đồng bộ Anime...',
      scanned: 120,
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Đang đồng bộ Anime...'), findsOneWidget);
    expect(find.text('120 mục đã quét'), findsOneWidget);

    tv.debugSetLoadingVaultForTest(loading: false);
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('Thư mục').first);
    await tester.pump(const Duration(milliseconds: 100));

    final rootGrid = tester.widget<GridView>(find.byType(GridView));
    expect((rootGrid.key as ValueKey<String>).value, startsWith('/|'));

    await tester.tap(find.text('Naruto'));
    await tester.pump(const Duration(milliseconds: 100));

    final nestedGrid = tester.widget<GridView>(find.byType(GridView));
    expect((nestedGrid.key as ValueKey<String>).value, startsWith('/Naruto/|'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('D-pad Enter drills down /GDrive/ -> /GDrive/Anime/ -> files without losing focus',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final now = DateTime.utc(2027, 1, 2);
    tv.debugSetActiveVaultForTest(
      chatId: -1005,
      title: 'Phim AI',
      entries: [
        VaultEntry(
          messageId: 1,
          path: '/GDrive/Anime/Ep01.mp4',
          size: 1024,
          sha256: 'a',
          mtime: now,
        ),
        VaultEntry(
          messageId: 2,
          path: '/GDrive/Anime/Ep02.mp4',
          size: 1024,
          sha256: 'b',
          mtime: now,
        ),
      ],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    // Open Folders tab. Focus should automatically land on the first folder ('GDrive').
    await tester.tap(find.text('Thư mục').first);
    await tester.pumpAndSettle();
    expect(find.text('GDrive'), findsOneWidget);

    // Press Enter to open /GDrive/.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Phim AI  ›  /GDrive/'), findsOneWidget);
    expect(find.text('Anime'), findsOneWidget);

    // Press Enter again (without tapping!) to open /GDrive/Anime/.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Phim AI  ›  /GDrive/Anime/'), findsOneWidget);
    expect(find.text('Ep01.mp4'), findsOneWidget);
    expect(find.text('Ep02.mp4'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TvVideoPlayerScreen Back never double-pops root TvShellScreen',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final entry = VaultEntry(
      messageId: 1,
      path: '/Movies/Sample.mp4',
      size: 1024,
      sha256: 'a',
      mtime: DateTime.utc(2027, 1, 2),
    );
    tv.debugSetActiveVaultForTest(
      chatId: -1006,
      title: 'Cinema',
      entries: [entry],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pumpAndSettle();

    // Push TvVideoPlayerScreen on top of TvShellScreen (tdClient is null -> error state with Back button).
    final navContext = tester.element(find.text('Cinema').first);
    Navigator.of(navContext).push(
      MaterialPageRoute<void>(
        builder: (_) => TvVideoPlayerScreen(chatId: -1006, entry: entry),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Quay lại'), findsOneWidget);

    // Send Escape twice rapidly; root TvShellScreen must remain visible.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('Quay lại'), findsNothing);
    expect(find.text('Trang chủ'), findsOneWidget);
    expect(find.text('Thư mục'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TvSearchView ArrowDown moves focus from TextField to first result and Enter opens video',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    tv.debugSetActiveVaultForTest(
      chatId: -1007,
      title: 'Phim AI',
      entries: [
        VaultEntry(
          messageId: 10,
          path: '/Anime/OnePiece.mp4',
          size: 1024,
          sha256: 'a',
          mtime: DateTime.utc(2027, 1, 2),
        ),
      ],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('Tìm kiếm'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('OnePiece.mp4'), findsOneWidget);

    // ArrowDown moves focus out of the search box onto the first result card.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();

    // Enter activates the focused result card and opens TvVideoPlayerScreen.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(TvVideoPlayerScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TvVideoPlayerScreen D-pad Right navigates OSD to Subtitles modal and Escape closes modal',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final entry = VaultEntry(
      messageId: 1,
      path: '/Movies/SubTest.mp4',
      size: 1024,
      sha256: 'a',
      mtime: DateTime.utc(2027, 1, 2),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: tv),
        ],
        child: MaterialApp(
          home: TvVideoPlayerScreen(
            chatId: -1008,
            entry: entry,
            forceControlsForTest: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Focus starts on Play/Pause. Pressing Right once reaches 'Phụ đề'.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();

    // Enter opens the Subtitles modal.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Tắt phụ đề'), findsOneWidget);
    expect(find.text('Cỡ chữ phụ đề'), findsOneWidget);

    // Escape closes the modal while keeping the player screen mounted.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Tắt phụ đề'), findsNothing);
    expect(find.byType(TvVideoPlayerScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TvVideoPlayerScreen 3-step Back: closes modal -> hides OSD -> exits player',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final entry = VaultEntry(
      messageId: 1,
      path: '/Movies/ThreeStepBack.mp4',
      size: 1024,
      sha256: 'a',
      mtime: DateTime.utc(2027, 1, 2),
    );
    tv.debugSetActiveVaultForTest(
      chatId: -1009,
      title: 'Cinema',
      entries: [entry],
    );

    await tester.pumpWidget(buildApp(tv, settings));
    await tester.pumpAndSettle();

    final navContext = tester.element(find.text('Cinema').first);
    Navigator.of(navContext).push(
      MaterialPageRoute<void>(
        builder: (_) => TvVideoPlayerScreen(
          chatId: -1009,
          entry: entry,
          forceControlsForTest: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Open Subtitles modal via D-pad Right -> Enter.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Tắt phụ đề'), findsOneWidget);

    // Back #1: closes modal, OSD stays visible, player stays mounted.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Tắt phụ đề'), findsNothing);
    expect(find.text('Phụ đề'), findsOneWidget);
    expect(find.byType(TvVideoPlayerScreen), findsOneWidget);

    // Back #2 (after debounce window): hides OSD, player STILL stays mounted.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Phụ đề'), findsNothing);
    expect(find.byType(TvVideoPlayerScreen), findsOneWidget);

    // Back #3 (after debounce window): exits player cleanly back to TvShellScreen.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TvVideoPlayerScreen), findsNothing);
    expect(find.text('Trang chủ'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TvVideoPlayerScreen discovers external .vi.srt subtitle matching movie filename',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsProvider();
    final tv = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
      lanHostResolver: () async => '192.168.1.50',
    );
    await tester.runAsync(() => tv.start());
    addTearDown(tv.dispose);

    final now = DateTime.utc(2027, 1, 2);
    final movie = VaultEntry(
      messageId: 101,
      path: '/Anime/5 Centimeters Per Second (2007).mp4',
      size: 1024 * 1024,
      sha256: 'm1',
      mtime: now,
    );
    final viSub = VaultEntry(
      messageId: 102,
      path: '/Anime/5 Centimeters Per Second (2007).vi.srt',
      size: 12000,
      sha256: 's1',
      mtime: now,
    );
    tv.debugSetActiveVaultForTest(
      chatId: -1010,
      title: 'Anime',
      entries: [movie, viSub],
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: tv),
        ],
        child: MaterialApp(
          home: TvVideoPlayerScreen(
            chatId: -1010,
            entry: movie,
            forceControlsForTest: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Navigate OSD Right -> Enter to open Subtitles modal.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.text('Tắt phụ đề'), findsOneWidget);
    expect(find.text('VI · SRT'), findsOneWidget);
    expect(find.text('Font chữ phụ đề'), findsOneWidget);
    expect(find.text('Be Vietnam Pro'), findsOneWidget);

    await tester.tap(find.text('Be Vietnam Pro'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(tv.subtitleFont, VideoSubtitleFont.beVietnamPro);

    // Confirm persistence on a fresh TvSessionProvider.
    final tv2 = TvSessionProvider(
      storage: storage,
      supportDirectory: () async => tempDir,
      enableLanServer: false,
    );
    await tester.runAsync(() => tv2.start());
    addTearDown(tv2.dispose);
    expect(tv2.subtitleFont, VideoSubtitleFont.beVietnamPro);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
