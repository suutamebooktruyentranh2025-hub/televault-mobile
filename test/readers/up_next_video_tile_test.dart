import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';
import 'package:televault/services/offline_thumbnail_service.dart';
import 'package:televault/widgets/readers/up_next_video_tile.dart';
import 'package:televault/widgets/vault_video_thumbnail.dart';

final _kSampleJpeg = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRof'
  'Hh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAAB'
  'AAAAAAAAAAAAAAAAAAAAB//EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8Af3//2Q==',
);

VaultEntry _videoEntry({
  required int messageId,
  required String name,
  bool encrypted = false,
}) {
  return VaultEntry(
    messageId: messageId,
    path: '/Videos/$name',
    size: 1024,
    sha256: '',
    mtime: DateTime.utc(2027, 1, 1),
    enc: encrypted ? const VaultEncryptionMeta(origExt: 'mp4') : null,
  );
}

void main() {
  late Directory tempDir;
  late Directory thumbDir;
  late TvencKeyService keyService;
  late OfflineThumbnailService thumbService;
  const chatId = -100123456;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('up_next_tile_test_');
    thumbDir = Directory(p.join(tempDir.path, 'thumbs'))
      ..createSync(recursive: true);
    final storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
      useFileStore: true,
    );
    keyService = TvencKeyService(
      storage: storage,
      accountKeyScope: 'up_next_test',
      pbkdf2Iterations: 1000,
    );
    thumbService = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
    );
  });

  tearDown(() async {
    thumbService.dispose();
    keyService.dispose();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Widget wrap(Widget child, {double width = 360, double textScale = 1.0}) {
    return MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 640),
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: SizedBox(width: width, child: child),
        ),
      ),
    );
  }

  testWidgets('renders full filename without truncation on narrow screen',
      (tester) async {
    const longName =
        'Tap_01_Hanh_Trinh_Kham_Pha_Cao_Nguyen_Da_Dong_Van_Ha_Giang_4K_HDR_60fps_Vietsub.mp4';
    final entry = _videoEntry(messageId: 10, name: longName);

    await tester.pumpWidget(
      wrap(
        UpNextVideoTile(
          chatId: chatId,
          entry: entry,
          isCurrent: false,
          thumbnailService: thumbService,
        ),
        width: 360,
        textScale: 1.2,
      ),
    );

    final textWidget = tester.widget<Text>(find.text(longName));
    expect(textWidget.data, longName);
    expect(textWidget.maxLines, isNull);
    expect(textWidget.overflow, isNull);
    expect(textWidget.softWrap, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows VaultVideoThumbnail placeholder and cached Image.memory',
      (tester) async {
    final entry = _videoEntry(messageId: 20, name: 'clip_with_thumb.mp4');
    await tester.pumpWidget(
      wrap(
        UpNextVideoTile(
          chatId: chatId,
          entry: entry,
          isCurrent: false,
          thumbnailService: thumbService,
        ),
      ),
    );

    expect(find.byType(VaultVideoThumbnail), findsOneWidget);
    expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    expect(find.byType(Image), findsNothing);

    await tester.runAsync(() async {
      await File(p.join(thumbDir.path, '${chatId}_20.jpg'))
          .writeAsBytes(_kSampleJpeg);
      await thumbService.requestVaultThumbnail(chatId, entry);
    });
    await tester.pump();
    await tester.pump();

    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('highlights current item and blocks tap when isCurrent is true',
      (tester) async {
    var tapped = 0;
    final entry = _videoEntry(messageId: 30, name: 'current_ep.mp4');

    await tester.pumpWidget(
      wrap(
        UpNextVideoTile(
          chatId: chatId,
          entry: entry,
          isCurrent: true,
          thumbnailService: thumbService,
          onTap: () => tapped++,
        ),
      ),
    );

    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.byType(UpNextVideoTile));
    await tester.pump();
    expect(tapped, 0);

    await tester.pumpWidget(
      wrap(
        UpNextVideoTile(
          chatId: chatId,
          entry: entry,
          isCurrent: false,
          thumbnailService: thumbService,
          onTap: () => tapped++,
        ),
      ),
    );

    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    await tester.tap(find.byType(UpNextVideoTile));
    await tester.pump();
    expect(tapped, 1);
  });

  testWidgets('shows lock badge for encrypted video and keeps placeholder locked',
      (tester) async {
    final entry = _videoEntry(
      messageId: 40,
      name: 'secret_clip.mp4.tvenc',
      encrypted: true,
    );

    await tester.pumpWidget(
      wrap(
        UpNextVideoTile(
          chatId: chatId,
          entry: entry,
          isCurrent: false,
          thumbnailService: thumbService,
        ),
      ),
    );

    expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
    expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });
}
