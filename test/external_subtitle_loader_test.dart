import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';
import 'package:televault/services/readers/external_subtitle_loader.dart';
import 'package:televault/utils/video_subtitle_discovery.dart';

ExternalSubtitleCandidate _candidate({
  int messageId = 10,
  String displayName = 'movie.vi.srt',
  String extension = 'srt',
  String? localPath,
  bool isEncrypted = false,
  VaultEntry? entry,
}) {
  return ExternalSubtitleCandidate(
    id: 'msg:$messageId',
    messageId: messageId,
    vaultPath: '/Movies/$displayName',
    displayName: displayName,
    extension: extension,
    languageCode: 'vi',
    label: 'VI · SRT',
    matchKind: ExternalSubtitleMatchKind.languageSuffix,
    isEncrypted: isEncrypted,
    localPath: localPath,
    entry: entry,
  );
}

class _FakeTvencKeyService extends TvencKeyService {
  _FakeTvencKeyService(this.key, Directory tempDir)
      : super(
          storage: AppSecureStorage(supportDirectory: () async => tempDir),
          accountKeyScope: 'test-sub-loader',
          pbkdf2Iterations: 1000,
        );

  final TvencDerivedFileKey? key;

  @override
  Future<TvencDerivedFileKey?> tryResolveFileKeyForHeader(
    TvencHeader header,
  ) async {
    return key == null
        ? null
        : TvencDerivedFileKey(
            aesKeyBytes: Uint8List.fromList(key!.aesKeyBytes),
            verificationTag: Uint8List.fromList(key!.verificationTag),
          );
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('televault_sub_loader_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('returns existing candidate localPath without vault download', () async {
    final subFile = File(p.join(tempDir.path, 'movie.vi.srt'));
    await subFile.writeAsString('1\n00:00:01,000 --> 00:00:02,000\nXin chào\n');

    final loader = ExternalSubtitleLoader(
      chatId: 1,
      tempDir: tempDir,
    );
    addTearDown(loader.dispose);

    final resolved = await loader.resolveToLocalFile(
      _candidate(localPath: subFile.path),
    );
    expect(resolved, subFile.path);
  });

  test('returns null for missing localPath when no vault or offline service exists', () async {
    final loader = ExternalSubtitleLoader(
      chatId: 1,
      tempDir: tempDir,
    );
    addTearDown(loader.dispose);

    final resolved = await loader.resolveToLocalFile(
      _candidate(localPath: p.join(tempDir.path, 'missing.srt')),
    );
    expect(resolved, isNull);
  });

  test('decrypts encrypted .tvenc subtitle to temp file with extension and deletes on dispose', () async {
    final plainText = '1\n00:00:00,500 --> 00:00:02,000\nHello encrypted sub\n';
    final plainFile = File(p.join(tempDir.path, 'plain.srt'));
    await plainFile.writeAsString(plainText);

    final encFile = File(p.join(tempDir.path, 'enc.srt.tvenc'));
    final masterSecret = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));

    await TvencCipher.encryptFile(
      source: plainFile,
      dest: encFile,
      originChatId: -100123456,
      masterSecret: masterSecret,
      meta: const TvencEmbeddedMeta(
        originalName: 'movie.vi.srt',
        mimeType: 'application/x-subrip',
      ),
    );

    final raf = await encFile.open(mode: FileMode.read);
    final TvencDerivedFileKey derived;
    try {
      final header = await TvencCipher.readHeader(raf);
      final raw = await deriveTvencFileKey(masterSecret, header.fileSalt);
      derived = TvencDerivedFileKey(
        aesKeyBytes: raw.aesKeyBytes,
        verificationTag: raw.verificationTag,
      );
    } finally {
      await raf.close();
    }

    final keyService = _FakeTvencKeyService(derived, tempDir);
    final loader = ExternalSubtitleLoader(
      chatId: 1,
      tvencKeyService: keyService,
      tempDir: tempDir,
    );

    final decryptedPath = await loader.resolveToLocalFile(
      _candidate(localPath: encFile.path, isEncrypted: true, extension: 'srt'),
    );

    expect(decryptedPath, isNotNull);
    expect(decryptedPath!.endsWith('.srt'), isTrue);
    expect(decryptedPath, isNot(encFile.path));
    expect(await File(decryptedPath).readAsString(), plainText);

    await loader.dispose();
    expect(File(decryptedPath).existsSync(), isFalse);
  });

  test('returns null for encrypted subtitle when key service returns null (locked)', () async {
    final plainFile = File(p.join(tempDir.path, 'plain.srt'));
    await plainFile.writeAsString('1\n00:00:00,500 --> 00:00:02,000\nLocked\n');

    final encFile = File(p.join(tempDir.path, 'locked.srt.tvenc'));
    final masterSecret = Uint8List.fromList(List<int>.generate(32, (i) => i + 3));
    await TvencCipher.encryptFile(
      source: plainFile,
      dest: encFile,
      originChatId: -100123456,
      masterSecret: masterSecret,
      meta: const TvencEmbeddedMeta(
        originalName: 'locked.srt',
        mimeType: 'application/x-subrip',
      ),
    );

    final loader = ExternalSubtitleLoader(
      chatId: 1,
      tvencKeyService: _FakeTvencKeyService(null, tempDir),
      tempDir: tempDir,
    );
    addTearDown(loader.dispose);

    final resolved = await loader.resolveToLocalFile(
      _candidate(localPath: encFile.path, isEncrypted: true),
    );
    expect(resolved, isNull);
  });

  test('returns null when disposed', () async {
    final subFile = File(p.join(tempDir.path, 'movie.vi.srt'));
    await subFile.writeAsString('test');
    final loader = ExternalSubtitleLoader(chatId: 1, tempDir: tempDir);
    await loader.dispose();

    final resolved = await loader.resolveToLocalFile(
      _candidate(localPath: subFile.path),
    );
    expect(resolved, isNull);
  });
}
