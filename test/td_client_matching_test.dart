import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/telegram/td_client.dart';

void main() {
  test('classify: object with @extra is a response', () {
    final r = classifyIncoming({'@type': 'ok', '@extra': 'req-1'});
    expect(r.extra, 'req-1');
    expect(r.isUpdate, isFalse);
  });

  test('classify: object without @extra is an update', () {
    final r = classifyIncoming({'@type': 'updateNewMessage'});
    expect(r.extra, isNull);
    expect(r.isUpdate, isTrue);
  });

  test('TdError detected from response', () {
    expect(isTdError({'@type': 'error', 'code': 429, 'message': 'Too Many Requests'}), isTrue);
    expect(isTdError({'@type': 'ok'}), isFalse);
  });

  test('TdSubClient routes responses, updates, errors, and cleans up on close', () async {
    final sent = <(int, Map<String, dynamic>)>[];
    final disposed = <int>[];
    late final TdSubClient sub;
    sub = TdSubClient(
      clientId: 7,
      sendRaw: (id, raw) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        sent.add((id, decoded));
        if (decoded['@type'] == 'getMe') {
          Timer.run(() => sub.handleIncoming({
                '@type': 'user',
                'id': 99,
                '@extra': decoded['@extra'],
              }));
        } else if (decoded['@type'] == 'failMe') {
          Timer.run(() => sub.handleIncoming({
                '@type': 'error',
                'code': 401,
                'message': 'Unauthorized',
                '@extra': decoded['@extra'],
              }));
        } else if (decoded['@type'] == 'close') {
          Timer.run(() => sub.handleIncoming({
                '@type': 'ok',
                '@extra': decoded['@extra'],
              }));
        }
      },
      onDispose: disposed.add,
    );
    final updates = <Map<String, dynamic>>[];
    final subListen = sub.updates.listen(updates.add);

    final me = await sub.send({'@type': 'getMe'});
    expect(me['id'], 99);
    expect(sent.first.$1, 7);

    sub.handleIncoming({'@type': 'updateAuthorizationState', 'state': 'ready'});
    await Future<void>.delayed(Duration.zero);
    expect(updates, hasLength(1));

    await expectLater(
      sub.send({'@type': 'failMe'}),
      throwsA(isA<TdException>().having((e) => e.code, 'code', 401)),
    );

    await sub.close();
    expect(disposed, [7]);
    await expectLater(sub.send({'@type': 'getMe'}), throwsA(isA<StateError>()));
    await subListen.cancel();
  });
}
