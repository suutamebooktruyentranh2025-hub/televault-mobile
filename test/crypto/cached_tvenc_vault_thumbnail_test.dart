import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';
import 'package:televault/services/offline_thumbnail_service.dart';
import 'package:televault/widgets/vault_browser_views.dart';

// 1x1 transparent PNG
final Uint8List _oneByOnePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

Future<File> _writeEncryptedFixture(
  Directory dir,
  TvencKeyService keyService, {
  required int chatId,
  required String name,
  required String passphrase,
}) async {
  await keyService.savePassphrase(passphrase, primaryChatId: chatId);
  final master = await keyService.tryResolveMasterSecretForChat(chatId);
  final plainFile = File('${dir.path}/$name');
  await plainFile.writeAsBytes(Uint8List.fromList(List<int>.filled(1024, 7)));
  final encFile = File('${dir.path}/$name.tvenc');
  await TvencCipher.encryptFile(
    source: plainFile,
    dest: encFile,
    masterSecret: master!,
    originChatId: chatId,
    meta: TvencEmbeddedMeta(originalName: name, mimeType: 'video/mp4'),
    chunkPlaintextSize: 1024,
  );
  return encFile;
}

void main() {
  const chatId = -100123456;
  const passphrase = 'correct-horse-battery-staple';
  late Directory tempDir;
  late TvencKeyService keyService;
  late OfflineThumbnailService thumbService;
  late int capturerCalls;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cached_tvenc_thumb_test_');
    capturerCalls = 0;
    keyService = TvencKeyService(
      storage: AppSecureStorage(supportDirectory: () async => tempDir),
      accountKeyScope: 'test_scope',
      pbkdf2Iterations: 1000,
      defaultPolicy: TvencAutoLockPolicy.after5Min,
    );
    thumbService = OfflineThumbnailService(
      imageCache: PaintingBinding.instance.imageCache,
      thumbRootDir: '${tempDir.path}/thumbs',
      keyService: keyService,
      frameCapturer: (_) async {
        capturerCalls++;
        return _oneByOnePng;
      },
    );
  });

  tearDown(() {
    thumbService.dispose();
    keyService.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets(
    'ordinary video shows one cached frame in both views even while locked',
    (tester) async {
      final video = File('${tempDir.path}/movie.mp4')
        ..writeAsBytesSync([1, 2, 3]);
      final entry = VaultEntry(
        messageId: 87,
        path: '/movie.mp4',
        size: 3,
        sha256: '',
        mtime: DateTime.utc(2026),
        localPath: video.path,
      );
      await tester.runAsync(() => keyService.lockDevice());
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppSettingsProvider()),
            ChangeNotifierProvider<OfflineThumbnailService>.value(
              value: thumbService,
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  VaultFileListRow(
                    entry: entry,
                    chatId: chatId,
                    selected: false,
                    onTap: () {},
                    onSecondaryTapUp: (_) {},
                    onAction: (_) {},
                  ),
                  SizedBox(
                    width: 180,
                    height: 180,
                    child: VaultFileGridTile(
                      entry: entry,
                      chatId: chatId,
                      selected: false,
                      onTap: () {},
                      onSecondaryTapUp: (_) {},
                      onAction: (_) {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 40 && find.byType(Image).evaluate().length < 2; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      expect(find.byType(Image), findsNWidgets(2));
      expect(capturerCalls, 1);
    },
  );

  testWidgets(
    'cached TVENC1 video shows thumbnail in list and grid only while unlocked',
    (tester) async {
      final encFile = await tester.runAsync(
        () => _writeEncryptedFixture(
          tempDir,
          keyService,
          chatId: chatId,
          name: 'secret.mp4',
          passphrase: passphrase,
        ),
      );
      await tester.runAsync(() => keyService.lockDevice());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );

      final cachedEntry = VaultEntry(
        messageId: 42,
        path: '/secret.mp4.tvenc',
        size: encFile!.lengthSync(),
        sha256: 'sha42',
        mtime: DateTime.utc(2026, 6, 1),
        localPath: encFile.path,
      );
      final uncachedEntry = VaultEntry(
        messageId: 43,
        path: '/remote.mp4.tvenc',
        size: 1024,
        sha256: 'sha43',
        mtime: DateTime.utc(2026, 6, 1),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppSettingsProvider()),
            ChangeNotifierProvider<OfflineThumbnailService>.value(
              value: thumbService,
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  VaultFileListRow(
                    entry: cachedEntry,
                    chatId: chatId,
                    selected: false,
                    onTap: () {},
                    onSecondaryTapUp: (_) {},
                    onAction: (_) {},
                  ),
                  SizedBox(
                    height: 180,
                    width: 180,
                    child: VaultFileGridTile(
                      entry: cachedEntry,
                      chatId: chatId,
                      selected: false,
                      onTap: () {},
                      onSecondaryTapUp: (_) {},
                      onAction: (_) {},
                    ),
                  ),
                  VaultFileListRow(
                    entry: uncachedEntry,
                    chatId: chatId,
                    selected: false,
                    onTap: () {},
                    onSecondaryTapUp: (_) {},
                    onAction: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Locked: zero thumbnail images and zero decoder calls.
      expect(find.byType(Image), findsNothing);
      expect(capturerCalls, 0);

      // Unlock vault: thumbnail is generated, encrypted to disk, and displayed.
      await tester.runAsync(
        () => keyService.savePassphrase(passphrase, primaryChatId: chatId),
      );
      for (var i = 0; i < 40 && find.byType(Image).evaluate().length < 2; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      expect(find.byType(Image), findsNWidgets(2));
      expect(capturerCalls, greaterThanOrEqualTo(1));

      final decoded = tester.widget<Image>(find.byType(Image).first).image;
      // Lock vault: thumbnails vanish immediately.
      await tester.runAsync(() => keyService.lockDevice());
      for (var i = 0; i < 20 && find.byType(Image).evaluate().isNotEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.byType(Image), findsNothing);
      expect(PaintingBinding.instance.imageCache.containsKey(decoded), isFalse);
    },
  );
}
