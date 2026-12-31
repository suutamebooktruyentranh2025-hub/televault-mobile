import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/locale/app_strings.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/widgets/crypto/encrypted_upload_dialog.dart';
import 'package:televault/widgets/crypto/vault_passphrase_dialog.dart';
import 'package:televault/widgets/entry_tile.dart';

Future<AppSettingsProvider> _createSettingsProvider(AppLocale locale) async {
  final provider = AppSettingsProvider();
  await provider.setLocale(locale);
  return provider;
}

void main() {
  late Directory tempDir;
  late AppSecureStorage storage;
  late TvencKeyService keyService;
  late TvencHeader sampleHeader;

  const originChatId = -100123456;
  const correctPassphrase = 'correct-horse-battery';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tvenc_dialog_test_');
    storage = AppSecureStorage(supportDirectory: () async => tempDir);
    keyService = TvencKeyService(
      storage: storage,
      accountKeyScope: 'test_dialog_scope',
      pbkdf2Iterations: 1000,
    );

    final src = File('${tempDir.path}/sample.mp4');
    await src.writeAsBytes(Uint8List.fromList(List.generate(512, (i) => i % 256)));
    final enc = File('${tempDir.path}/sample.mp4.tvenc');
    final master = await keyService.deriveMasterSecret(
      correctPassphrase,
      originChatId: originChatId,
    );
    await TvencCipher.encryptFile(
      source: src,
      dest: enc,
      originChatId: originChatId,
      masterSecret: master,
      meta: const TvencEmbeddedMeta(
        originalName: 'sample.mp4',
        mimeType: 'video/mp4',
      ),
      chunkPlaintextSize: 256,
    );
    final raf = await enc.open(mode: FileMode.read);
    try {
      sampleHeader = await TvencCipher.readHeader(raf);
    } finally {
      await raf.close();
    }
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets('library tries biometrics first and offers password on cancel', (tester) async {
    const channel = MethodChannel('com.televault.televault/tvenc');
    final messenger = tester.binding.defaultBinaryMessenger;
    Uint8List? stored;
    var cancel = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'available') return true;
      if (call.method == 'store') {
        stored = Uint8List.fromList(call.arguments['key'] as Uint8List);
        return true;
      }
      if (call.method == 'read') return cancel ? null : stored;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.runAsync(() async {
      await keyService.setBiometricsEnabled(true);
      await keyService.unlockHeaderWithPassphrase(
        sampleHeader, correctPassphrase, rememberInKeychain: true,
      );
      await keyService.lockDevice();
    });
    TvencDerivedFileKey? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) => TextButton(
        onPressed: () async {
          result = await showUnlockEncryptedVideoDialog(context,
            keyService: keyService, header: sampleHeader, librarySession: true);
        },
        child: const Text('open'),
      ))),
    ));
    Future<void> open() async {
      await tester.tap(find.text('open'));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
        if (result != null || find.byType(Dialog).evaluate().isNotEmpty) break;
      }
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.byType(TextField), findsOneWidget);
    expect(result, isNull);
    await tester.tap(find.text(viStrings()['action_cancel']!));
    await tester.pumpAndSettle();
    cancel = false;
    await open();
    expect(find.byType(Dialog), findsNothing);
    expect(result, isNotNull);
    expect(await tester.runAsync(keyService.isUnlocked), isTrue);
  });

  testWidgets('ensureVaultPassphraseConfigured shows 2-field setup first, then 1-field unlock after lockDevice', (tester) async {
    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await ensureVaultPassphraseConfigured(
                context,
                keyService: keyService,
                primaryChatId: originChatId,
              );
            },
            child: const Text('ensure'),
          ),
        ),
      ),
    ));

    // First time: 2 fields (passphrase + confirm).
    await tester.tap(find.text('ensure'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).at(0), correctPassphrase);
    await tester.enterText(find.byType(TextField).at(1), correctPassphrase);
    await tester.tap(find.text(viStrings()['tvenc_action_save_passphrase']!));
    for (var i = 0; i < 40 && result == null; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(result, isTrue);

    // Lock device: subsequent ensure shows 1-field unlock dialog, NOT 2-field setup.
    await tester.runAsync(keyService.lockDevice);
    result = null;
    await tester.tap(find.text('ensure'));
    for (var i = 0; i < 40 && find.byType(TextField).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'wrong-pass');
    await tester.tap(find.text(viStrings()['tvenc_action_unlock']!));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      if (find.text(viStrings()['tvenc_error_wrong_passphrase']!).evaluate().isNotEmpty) break;
    }
    expect(find.text(viStrings()['tvenc_error_wrong_passphrase']!), findsOneWidget);
    expect(result, isNull);

    await tester.enterText(find.byType(TextField), correctPassphrase);
    await tester.tap(find.text(viStrings()['tvenc_action_unlock']!));
    for (var i = 0; i < 40 && result == null; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(result, isTrue);
    expect(await tester.runAsync(keyService.isUnlocked), isTrue);
  });

  testWidgets('ensureVaultPassphraseConfigured unlocks directly via biometrics when enrolled', (tester) async {
    const channel = MethodChannel('com.televault.televault/tvenc');
    final messenger = tester.binding.defaultBinaryMessenger;
    Uint8List? stored;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'available') return true;
      if (call.method == 'store') {
        stored = Uint8List.fromList(call.arguments['key'] as Uint8List);
        return true;
      }
      if (call.method == 'read') return stored;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.runAsync(() async {
      await keyService.setBiometricsEnabled(true);
      await keyService.savePassphrase(correctPassphrase, primaryChatId: originChatId);
      await keyService.lockDevice();
    });

    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await ensureVaultPassphraseConfigured(
                context,
                keyService: keyService,
                primaryChatId: originChatId,
              );
            },
            child: const Text('ensure-bio'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('ensure-bio'));
    for (var i = 0; i < 40 && result == null; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(result, isTrue);
    expect(await tester.runAsync(keyService.isUnlocked), isTrue);
  });

  testWidgets('ensureVaultPassphraseConfigured skips biometrics when already unlocked for chat', (tester) async {
    const channel = MethodChannel('com.televault.televault/tvenc');
    final messenger = tester.binding.defaultBinaryMessenger;
    Uint8List? stored;
    var readCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'available') return true;
      if (call.method == 'store') {
        stored = Uint8List.fromList(call.arguments['key'] as Uint8List);
        return true;
      }
      if (call.method == 'read') {
        readCalls++;
        return stored;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.runAsync(() async {
      await keyService.setBiometricsEnabled(true);
      await keyService.savePassphrase(correctPassphrase, primaryChatId: originChatId);
      await keyService.lockDevice();
      expect(await keyService.unlockVaultWithBiometrics(primaryChatId: originChatId), isTrue);
    });
    expect(readCalls, 1);

    bool? sameChatResult;
    bool? otherChatResult;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Column(
            children: [
              TextButton(
                onPressed: () async {
                  sameChatResult = await ensureVaultPassphraseConfigured(
                    context,
                    keyService: keyService,
                    primaryChatId: originChatId,
                  );
                },
                child: const Text('same-chat'),
              ),
              TextButton(
                onPressed: () async {
                  otherChatResult = await ensureVaultPassphraseConfigured(
                    context,
                    keyService: keyService,
                    primaryChatId: originChatId + 1,
                  );
                },
                child: const Text('other-chat'),
              ),
            ],
          ),
        ),
      ),
    ));

    await tester.tap(find.text('same-chat'));
    for (var i = 0; i < 20 && sameChatResult == null; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(sameChatResult, isTrue);
    expect(readCalls, 1); // Did NOT prompt biometrics again!

    // For a different chat with only biometric master cached for originChatId,
    // it prompts instead of silently returning true with a null master secret.
    await tester.tap(find.text('other-chat'));
    for (var i = 0; i < 40 && find.byType(Dialog).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(otherChatResult, isNull);
    expect(find.byType(Dialog), findsOneWidget);
  });

  testWidgets(
    'showUnlockEncryptedVideoDialog shows inline error on wrong passphrase, '
    'then unlocks and saves to Keychain on matching passphrase',
    (tester) async {
      final settings = await _createSettingsProvider(AppLocale.vi);
      final vi = viStrings();
      TvencDerivedFileKey? result;

      await tester.pumpWidget(
        ChangeNotifierProvider<AppSettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    result = await showUnlockEncryptedVideoDialog(
                      context,
                      keyService: keyService,
                      header: sampleHeader,
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text(vi['tvenc_unlock_title']!), findsOneWidget);
      expect(find.text(vi['tvenc_autolock_label']!), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tvenc-unlock-autolock-dropdown')),
        findsOneWidget,
      );
      final checkbox = tester.widget<Checkbox>(find.byType(Checkbox));
      expect(checkbox.value, isTrue);

      // Wrong passphrase keeps dialog open with inline error.
      await tester.enterText(find.byType(TextField), 'wrong-pass');
      await tester.tap(find.text(vi['tvenc_action_unlock']!));
      await tester.pump();
      for (var i = 0; i < 40; i++) {
        if (find.text(vi['tvenc_error_wrong_passphrase']!).evaluate().isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text(vi['tvenc_unlock_title']!), findsOneWidget);
      expect(find.text(vi['tvenc_error_wrong_passphrase']!), findsOneWidget);
      expect(result, isNull);
      expect(await tester.runAsync(() => keyService.hasSavedPassphrase()), isFalse);

      // Matching passphrase closes dialog, returns valid key, and saves passphrase.
      await tester.enterText(find.byType(TextField), correctPassphrase);
      await tester.tap(find.text(vi['tvenc_action_unlock']!));
      await tester.pump();
      for (var i = 0; i < 40; i++) {
        if (result != null) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text(vi['tvenc_unlock_title']!), findsNothing);
      expect(result, isNotNull);
      expect(result!.verificationTag, equals(sampleHeader.keyVerificationTag));
      expect(await tester.runAsync(() => keyService.hasSavedPassphrase()), isTrue);
    },
  );

  testWidgets(
    'showEncryptedUploadOptionsDialog toggles TVENC1 and dismisses on Cancel / Escape',
    (tester) async {
      final settings = await _createSettingsProvider(AppLocale.vi);
      final vi = viStrings();
      bool? lastResult = false;
      var callCount = 0;

      await tester.pumpWidget(
        ChangeNotifierProvider<AppSettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    callCount++;
                    lastResult = await showEncryptedUploadOptionsDialog(
                      context,
                      videoNames: const ['Clip1.mp4', 'Clip2.mkv'],
                      totalBytes: 5 * 1024 * 1024,
                      destFolder: '/Videos/',
                    );
                  },
                  child: const Text('upload'),
                ),
              ),
            ),
          ),
        ),
      );

      // 1. Default ON -> Start returns true
      await tester.tap(find.text('upload'));
      await tester.pumpAndSettle();
      expect(find.text('Clip1.mp4'), findsOneWidget);
      expect(find.text(vi['tvenc_upload_encrypt_title']!), findsOneWidget);
      await tester.tap(find.text(vi['tvenc_upload_start']!));
      await tester.pumpAndSettle();
      expect(lastResult, isTrue);

      // 2. Toggle OFF -> Start returns false
      await tester.tap(find.text('upload'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('upload-encrypt-switch')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(vi['tvenc_upload_start']!));
      await tester.pumpAndSettle();
      expect(lastResult, isFalse);

      // 3. Cancel returns null
      lastResult = true;
      await tester.tap(find.text('upload'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(vi['action_cancel']!));
      await tester.pumpAndSettle();
      expect(lastResult, isNull);

      // 4. Escape dismisses and returns null
      lastResult = true;
      await tester.tap(find.text('upload'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(lastResult, isNull);
      expect(callCount, equals(4));
    },
  );

  testWidgets(
    'EntryTile hides .tvenc suffix and renders TVENC1 lock badge',
    (tester) async {
      final settings = await _createSettingsProvider(AppLocale.en);
      final entry = VaultEntry(
        messageId: 42,
        path: '/Videos/Clip.mp4.tvenc',
        size: 1024 * 1024,
        sha256: 'abc',
        mtime: DateTime.utc(2026, 12, 29),
        enc: const VaultEncryptionMeta(origExt: 'mp4'),
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<AppSettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: EntryTile(
                entry: entry,
                onTap: () {},
                onAction: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('Clip.mp4'), findsOneWidget);
      expect(find.text('Clip.mp4.tvenc'), findsNothing);
      expect(find.text('TVENC1'), findsOneWidget);
      expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
    },
  );
}
