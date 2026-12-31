import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/telegram/bot_pool_store.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('bot_pool_store_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('isValidBotToken and maskBotToken validate and hide secret', () {
    expect(isValidBotToken('123456:ABCdef_1234567890-xyz'), isTrue);
    expect(isValidBotToken('not-a-token'), isFalse);
    expect(isValidBotToken('123:short'), isFalse);
    expect(
      maskBotToken('123456:ABCdef_1234567890-wxyz'),
      '123456:***wxyz',
    );
  });

  test('persists add, duplicate rejection, toggle, updateBotMeta, and remove', () {
    const token = '123456:ABCdef_1234567890-wxyz';
    final store = BotPoolStore(tempDir.path);
    expect(store.isEnabled, isFalse);

    store.setEnabled(true);
    final added = store.addBot(token: token, name: 'Bot 1');
    expect(added.maskedToken, '123456:***wxyz');
    expect(added.name, 'Bot 1');
    expect(added.enabled, isTrue);

    expect(() => store.addBot(token: token), throwsStateError);
    expect(() => store.addBot(token: 'bad'), throwsFormatException);

    store.updateBotMeta(added.id, username: '@my_upload_bot');
    store.toggleBot(added.id, false);

    final reloaded = BotPoolStore(tempDir.path);
    expect(reloaded.isEnabled, isTrue);
    final bots = reloaded.getPublicBots();
    expect(bots, hasLength(1));
    expect(bots.first.username, 'my_upload_bot');
    expect(bots.first.enabled, isFalse);
    expect(reloaded.getBotToken(added.id), token);

    expect(reloaded.removeBot(added.id), isTrue);
    expect(reloaded.removeBot('missing'), isFalse);
    expect(BotPoolStore(tempDir.path).getPublicBots(), isEmpty);
  });
}
