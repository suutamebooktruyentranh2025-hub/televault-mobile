import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/telegram/bot_pool_store.dart';
import 'package:televault/services/telegram/bot_upload_pool.dart';
import 'package:televault/services/telegram/td_client.dart';

import 'helpers/scripted_td.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('bot_upload_pool_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  ScriptedTd makeReadyBotTd({
    required String username,
    bool accessible = true,
    bool canPost = true,
    String? failTokenMessage,
  }) {
    final td = ScriptedTd();
    td.onSend = (req) async {
      switch (req['@type']) {
        case 'getAuthorizationState':
          return {'@type': 'authorizationStateWaitPhoneNumber'};
        case 'checkAuthenticationBotToken':
          if (failTokenMessage != null) {
            throw TdException(401, failTokenMessage);
          }
          td.updateCtrl.add({
            '@type': 'updateAuthorizationState',
            'authorization_state': {'@type': 'authorizationStateReady'},
          });
          return {'@type': 'ok'};
        case 'getMe':
          return {
            '@type': 'user',
            'first_name': username,
            'usernames': {'editable_username': username},
          };
        case 'getChat':
        case 'createSupergroupChat':
          if (!accessible) throw TdException(400, 'Chat not found');
          return {'@type': 'chat', 'id': req['chat_id'] ?? -1001234567890};
        case 'getSupergroup':
          if (!accessible) throw TdException(400, 'Supergroup not found');
          return {
            '@type': 'supergroup',
            'status': {
              '@type': canPost
                  ? 'chatMemberStatusAdministrator'
                  : 'chatMemberStatusMember',
              if (canPost)
                'rights': {'can_post_messages': true},
            },
          };
        default:
          return {'@type': 'ok'};
      }
    };
    return td;
  }

  test('chatIdToSupergroupId converts channel ids correctly', () {
    expect(chatIdToSupergroupId(-1001234567890), 1234567890);
    expect(chatIdToSupergroupId(-500), isNull);
    expect(chatIdToSupergroupId(123), isNull);
  });

  test('masks raw bot token in error messages when auth fails', () async {
    const secretToken = '123456:SECRET_BOT_TOKEN_1234567890';
    final store = BotPoolStore(tempDir.path);
    store.setEnabled(true);
    final bot = store.addBot(token: secretToken);

    final pool = BotUploadPool(
      store: store,
      rootDataDir: tempDir.path,
      getApiCredentials: () => (apiId: 1, apiHash: 'hash'),
      createClient: ({required botId, required tdDir, required filesDir}) async =>
          makeReadyBotTd(
        username: 'badbot',
        failTokenMessage: 'Invalid token $secretToken',
      ),
    );
    addTearDown(pool.dispose);

    await pool.syncClients();
    final snap = pool.getSnapshot();
    expect(snap.bots.single.id, bot.id);
    expect(snap.bots.single.status, BotWorkerStatus.error);
    expect(snap.bots.single.lastError, isNot(contains(secretToken)));
    expect(snap.bots.single.lastError, contains('***'));
  });

  test('balances across bots by active uploads and rotates past inaccessible/flooded bot', () async {
    final store = BotPoolStore(tempDir.path);
    store.setEnabled(true);
    final b1 = store.addBot(token: '111111:TOKEN_ONE_1234567890123');
    final b2 = store.addBot(token: '222222:TOKEN_TWO_1234567890123');
    var nowMs = 1000000;

    final tds = <String, ScriptedTd>{
      b1.id: makeReadyBotTd(username: 'bot_one'),
      b2.id: makeReadyBotTd(username: 'bot_two'),
    };
    final pool = BotUploadPool(
      store: store,
      rootDataDir: tempDir.path,
      getApiCredentials: () => (apiId: 1, apiHash: 'hash'),
      createClient: ({required botId, required tdDir, required filesDir}) async =>
          tds[botId]!,
      nowMs: () => nowMs,
    );
    addTearDown(pool.dispose);

    await pool.syncClients();
    final lease1 = await pool.acquireBot(-1001234567890);
    final lease2 = await pool.acquireBot(-1001234567890);
    expect(lease1, isNotNull);
    expect(lease2, isNotNull);
    expect({lease1!.botId, lease2!.botId}, {b1.id, b2.id});

    lease1.reportFlood(30);
    lease1.release();
    lease2.release();

    final lease3 = await pool.acquireBot(-1001234567890);
    expect(lease3!.botId, lease2.botId);
    lease3.reportSuccess(bytes: 1024 * 1024, speedBps: 500 * 1024);
    lease3.release();

    final snap = pool.getSnapshot();
    final flooded = snap.bots.firstWhere((b) => b.id == lease1.botId);
    expect(flooded.status, BotWorkerStatus.cooldown);
    expect(flooded.cooldownRemainingSec, greaterThan(0));
    final healthy = snap.bots.firstWhere((b) => b.id == lease2.botId);
    expect(healthy.uploadedBytes24h, 1024 * 1024);

    // After cooldown expires, bot 1 is eligible again.
    nowMs += 60 * 1000;
    final lease4 = await pool.acquireBot(-1001234567890);
    expect(lease4!.botId, lease1.botId);
    lease4.release();
  });

  test('testBot checks auth and channel write rights', () async {
    final store = BotPoolStore(tempDir.path);
    store.setEnabled(false);
    final b1 = store.addBot(token: '333333:TOKEN_THR_1234567890123');

    final pool = BotUploadPool(
      store: store,
      rootDataDir: tempDir.path,
      getApiCredentials: () => (apiId: 1, apiHash: 'hash'),
      createClient: ({required botId, required tdDir, required filesDir}) async =>
          makeReadyBotTd(username: 'check_bot', canPost: false),
    );
    addTearDown(pool.dispose);

    final res = await pool.testBot(b1.id, chatId: -1001234567890);
    expect(res.ok, isTrue);
    expect(res.username, 'check_bot');
    expect(res.canPost, isFalse);

    // Enable and verify onInaccessible masks token & testBot persists error when enabled.
    const secret = '444444:SECRET_INACCESS_1234567890';
    store.setEnabled(true);
    final b2 = store.addBot(token: secret);
    final pool2 = BotUploadPool(
      store: store,
      rootDataDir: tempDir.path,
      getApiCredentials: () => (apiId: 1, apiHash: 'hash'),
      createClient: ({required botId, required tdDir, required filesDir}) async =>
          makeReadyBotTd(username: 'bot_mask', canPost: false),
    );
    addTearDown(pool2.dispose);
    await pool2.syncClients();
    final lease = await pool2.acquireBot(-1009999999999, excludeBotIds: {b1.id});
    lease!.reportInaccessible(-1009999999999, 'Failed with $secret');
    lease.release();
    final snap = pool2.getSnapshot().bots.firstWhere((b) => b.id == b2.id);
    expect(snap.lastError, isNot(contains(secret)));
    expect(snap.lastError, contains('***'));

    final res2 = await pool2.testBot(b2.id, chatId: -1008888888888);
    expect(res2.canPost, isFalse);
    final snap2 = pool2.getSnapshot().bots.firstWhere((b) => b.id == b2.id);
    expect(snap2.lastError, contains('Admin'));
  });

  test('reportError masks token and acquireBot retries errored worker after 30s cooldown', () async {
    const secret = '555555:SECRET_RETRY_12345678901';
    final store = BotPoolStore(tempDir.path)..setEnabled(true);
    final bot = store.addBot(token: secret);
    var nowMs = 100000;
    var attempt = 0;

    final pool = BotUploadPool(
      store: store,
      rootDataDir: tempDir.path,
      getApiCredentials: () => (apiId: 1, apiHash: 'hash'),
      nowMs: () => nowMs,
      createClient: ({required botId, required tdDir, required filesDir}) async {
        attempt++;
        if (attempt == 1) {
          throw StateError('Transient network error $secret');
        }
        return makeReadyBotTd(username: 'recovered_bot');
      },
    );
    addTearDown(pool.dispose);

    // First attempt fails -> worker enters error state.
    final firstLease = await pool.acquireBot(-1001234567890);
    expect(firstLease, isNull);
    expect(pool.getSnapshot().bots.single.status, BotWorkerStatus.error);
    expect(attempt, 1);

    // Before 30s cooldown expires, acquireBot does not retry.
    nowMs += 10000;
    expect(await pool.acquireBot(-1001234567890), isNull);
    expect(attempt, 1);

    // After 30s cooldown expires, acquireBot retries and succeeds.
    nowMs += 25000;
    final recovered = await pool.acquireBot(-1001234567890);
    expect(recovered, isNotNull);
    expect(recovered!.uploaderLabel, '@recovered_bot');
    expect(attempt, 2);

    // reportError masks raw token in lastError.
    recovered.reportError('Upload boom $secret');
    recovered.release();
    final errSnap = pool.getSnapshot().bots.firstWhere((b) => b.id == bot.id);
    expect(errSnap.lastError, isNot(contains(secret)));
    expect(errSnap.lastError, contains('***'));
  });
}
