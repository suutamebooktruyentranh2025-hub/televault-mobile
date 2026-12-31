import 'package:flutter_test/flutter_test.dart';
import 'package:televault/utils/bot_error_display.dart';
import 'package:televault/utils/transfer_concurrency.dart';

void main() {
  String fakeT(String key, [Map<String, String>? params]) =>
      params == null ? key : '$key:${params.values.join(",")}';

  test('isBotAccessError detects channel permission errors', () {
    expect(isBotAccessError('CHAT_WRITE_FORBIDDEN'), isTrue);
    expect(isBotAccessError('Not enough rights to send'), isTrue);
    expect(isBotAccessError('FLOOD_WAIT_30'), isFalse);
  });

  test('formatBotLastError maps access, flood wait, auth, and unknown errors', () {
    expect(
      formatBotLastError('CHAT_WRITE_FORBIDDEN', fakeT),
      'upload_boost_bot_err_no_rights',
    );
    expect(
      formatBotLastError('FLOOD_WAIT_42', fakeT),
      'upload_boost_bot_err_flood_wait:42',
    );
    expect(
      formatBotLastError('Retry after 15', fakeT),
      'upload_boost_bot_err_flood_wait:15',
    );
    expect(
      formatBotLastError('Unauthorized bot token', fakeT),
      'upload_boost_bot_err_auth',
    );
    expect(formatBotLastError('something else', fakeT), 'something else');
    expect(formatBotLastError('   ', fakeT), isNull);
  });

  test('buildConcurrentTransferOptions scales with enabled bots and clamps to 20', () {
    final zero = buildConcurrentTransferOptions(enabledBotCount: 0, currentValue: 2);
    expect(zero.dynamicMax, 5);
    expect(zero.options, [1, 2, 3, 4, 5]);

    final eight = buildConcurrentTransferOptions(enabledBotCount: 8, currentValue: 2);
    expect(eight.dynamicMax, 8);
    expect(eight.options.length, 8);

    final many = buildConcurrentTransferOptions(enabledBotCount: 30, currentValue: 2);
    expect(many.dynamicMax, 20);
    expect(many.maxOption, 20);
  });
}
