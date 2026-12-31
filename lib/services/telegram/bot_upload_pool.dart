import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'bot_pool_store.dart';
import 'td_client.dart';
import 'vault_permissions.dart';

const int _kSupergroupOffset = 1000000000000;
const int _kDayMs = 24 * 60 * 60 * 1000;
const int _kSlowBotMinBytes = 5 * 1024 * 1024;
const int _kSlowBotSpeedBps = 250 * 1024;
const int _kSlowBotCooldownMs = 60 * 1000;

/// Converts a TDLib channel/supergroup `chat_id` (`-100XXXXXXXXXX`) to its `supergroup_id`.
int? chatIdToSupergroupId(int chatId) {
  if (chatId >= -_kSupergroupOffset) return null;
  final sgId = chatId.abs() - _kSupergroupOffset;
  return sgId > 0 ? sgId : null;
}

typedef BotClientFactory = Future<TdSender> Function({
  required String botId,
  required String tdDir,
  required String filesDir,
});

typedef BotClientCloser = Future<void> Function(TdSender client);

typedef BotApiCredentialsProvider = ({int apiId, String apiHash})? Function();

enum BotWorkerStatus { starting, ready, cooldown, error, disabled, stopped }

class BotWorkerSnapshot {
  final String id;
  final String name;
  final String username;
  final String maskedToken;
  final bool enabled;
  final BotWorkerStatus status;
  final int cooldownRemainingSec;
  final int activeUploads;
  final int uploadedBytes24h;
  final String? lastError;

  const BotWorkerSnapshot({
    required this.id,
    required this.name,
    required this.username,
    required this.maskedToken,
    required this.enabled,
    required this.status,
    required this.cooldownRemainingSec,
    required this.activeUploads,
    required this.uploadedBytes24h,
    this.lastError,
  });
}

class BotPoolSnapshot {
  final bool enabled;
  final List<BotWorkerSnapshot> bots;

  const BotPoolSnapshot({
    required this.enabled,
    required this.bots,
  });

  static const empty = BotPoolSnapshot(enabled: false, bots: []);

  int get enabledBotCount => bots.where((b) => b.enabled).length;
}

class BotTestResult {
  final bool ok;
  final String username;
  final String name;
  final bool? canPost;
  final String? error;

  const BotTestResult({
    required this.ok,
    this.username = '',
    this.name = '',
    this.canPost,
    this.error,
  });
}

class _UploadEvent {
  final int tsMs;
  final int bytes;
  const _UploadEvent(this.tsMs, this.bytes);
}

class _BotWorkerState {
  final String botId;
  TdSender? client;
  bool ready = false;
  BotWorkerStatus status = BotWorkerStatus.starting;
  String? lastError;
  int lastErrorAtMs = 0;
  int cooldownUntilMs = 0;
  int slowCooldownUntilMs = 0;
  int activeUploads = 0;
  final inaccessibleChats = <int>{};
  final resolvedChats = <int>{};
  final uploadEvents = <_UploadEvent>[];
  Future<void>? bootFuture;

  _BotWorkerState(this.botId);
}

class BotUploadLease {
  final String botId;
  final String uploaderLabel;
  final TdSender client;
  final void Function() _onRelease;
  final void Function(int bytes, double speedBps) _onSuccess;
  final void Function(int waitSec) _onFlood;
  final void Function(int chatId, String reason) _onInaccessible;
  final void Function(String reason)? _onError;
  bool _released = false;

  BotUploadLease({
    required this.botId,
    required this.uploaderLabel,
    required this.client,
    required void Function() onRelease,
    required void Function(int bytes, double speedBps) onSuccess,
    required void Function(int waitSec) onFlood,
    required void Function(int chatId, String reason) onInaccessible,
    void Function(String reason)? onError,
  })  : _onRelease = onRelease,
        _onSuccess = onSuccess,
        _onFlood = onFlood,
        _onInaccessible = onInaccessible,
        _onError = onError;

  void release() {
    if (_released) return;
    _released = true;
    _onRelease();
  }

  void reportSuccess({int bytes = 0, double speedBps = 0}) =>
      _onSuccess(bytes, speedBps);

  void reportFlood(int waitSec) => _onFlood(waitSec);

  void reportInaccessible(int chatId, String reason) =>
      _onInaccessible(chatId, reason);

  void reportError(String reason) => _onError?.call(reason);
}

/// Manages a pool of TDLib bot upload workers multiplexed over the app's TDLib isolate.
class BotUploadPool {
  final BotPoolStore store;
  final String rootDataDir;
  final BotApiCredentialsProvider getApiCredentials;
  final bool legacyTdApi;
  final BotClientFactory _createClient;
  final BotClientCloser _closeClient;
  final int Function() _nowMs;
  final void Function()? onChange;
  final Duration authTimeout;

  final _workers = <String, _BotWorkerState>{};
  int _rrCursor = 0;
  bool _disposed = false;

  BotUploadPool({
    required this.store,
    required this.rootDataDir,
    required this.getApiCredentials,
    required BotClientFactory createClient,
    BotClientCloser? closeClient,
    this.legacyTdApi = true,
    int Function()? nowMs,
    this.onChange,
    this.authTimeout = const Duration(seconds: 25),
  })  : _createClient = createClient,
        _closeClient = closeClient ?? _defaultCloseClient,
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static Future<void> _defaultCloseClient(TdSender client) async {
    if (client is TdSubClient) {
      await client.close();
      return;
    }
    try {
      await client.send({'@type': 'close'}).timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  bool get isEnabled => !_disposed && store.isEnabled;

  void _notify() => onChange?.call();

  void _pruneEvents(_BotWorkerState worker, int nowMs) {
    final cutoff = nowMs - _kDayMs;
    worker.uploadEvents.removeWhere((e) => e.tsMs < cutoff);
  }

  int _bytes24h(_BotWorkerState worker, int nowMs) {
    _pruneEvents(worker, nowMs);
    var total = 0;
    for (final ev in worker.uploadEvents) {
      total += ev.bytes;
    }
    return total;
  }

  static String _maskTokenInError(Object error, String token) {
    final raw = error.toString();
    if (token.isEmpty) return raw;
    return raw.replaceAll(token, '***');
  }

  String _extractUsername(Map<String, dynamic> me) {
    final usernames = me['usernames'] as Map<String, dynamic>?;
    final editable = (usernames?['editable_username'] as String?) ??
        (me['username'] as String?) ??
        '';
    return editable.trim().replaceFirst(RegExp(r'^@+'), '');
  }

  Map<String, dynamic> _buildBotTdlibParams({
    required int apiId,
    required String apiHash,
    required String tdDir,
    required String filesDir,
  }) {
    final body = <String, dynamic>{
      'use_test_dc': false,
      'database_directory': tdDir,
      'files_directory': filesDir,
      'database_encryption_key': '',
      'use_file_database': true,
      'use_chat_info_database': false,
      'use_message_database': false,
      'use_secret_chats': false,
      'api_id': apiId,
      'api_hash': apiHash,
      'system_language_code': 'vi',
      'device_model': 'TeleVault Bot Worker',
      'system_version': Platform.operatingSystem,
      'application_version': '1.0.0',
    };
    if (legacyTdApi) {
      return {'@type': 'setTdlibParameters', 'parameters': body};
    }
    return {'@type': 'setTdlibParameters', ...body};
  }

  Future<void> _authenticateBotClient(
    TdSender client, {
    required String token,
    required int apiId,
    required String apiHash,
    required String tdDir,
    required String filesDir,
  }) async {
    final completer = Completer<void>();
    var paramsSent = false;
    var encryptionKeySent = false;
    var tokenSent = false;

    void finish([Object? err]) {
      if (completer.isCompleted) return;
      if (err != null) {
        completer.completeError(err);
      } else {
        completer.complete();
      }
    }

    Future<void> handleState(String? st) async {
      if (completer.isCompleted || st == null) return;
      switch (st) {
        case 'authorizationStateReady':
          finish();
        case 'authorizationStateWaitTdlibParameters':
          if (paramsSent) return;
          paramsSent = true;
          try {
            await client.send(_buildBotTdlibParams(
              apiId: apiId,
              apiHash: apiHash,
              tdDir: tdDir,
              filesDir: filesDir,
            ));
          } catch (e) {
            finish(e);
          }
        case 'authorizationStateWaitEncryptionKey':
          if (encryptionKeySent) return;
          encryptionKeySent = true;
          try {
            await client.send({
              '@type': 'checkDatabaseEncryptionKey',
              'encryption_key': '',
            });
          } catch (e) {
            finish(e);
          }
        case 'authorizationStateWaitPhoneNumber':
          if (tokenSent) return;
          tokenSent = true;
          try {
            await client.send({
              '@type': 'checkAuthenticationBotToken',
              'token': token,
            });
          } catch (e) {
            finish(e);
          }
        case 'authorizationStateClosed':
        case 'authorizationStateClosing':
          finish(StateError('Bot TDLib client closed before ready'));
      }
    }

    final sub = client.updates.listen((u) {
      if (u['@type'] != 'updateAuthorizationState') return;
      final stateObj = u['authorization_state'] as Map<String, dynamic>?;
      unawaited(handleState(stateObj?['@type'] as String?));
    });
    final timer = Timer(authTimeout, () {
      finish(TimeoutException('Bot authentication timed out'));
    });

    try {
      // Trigger initial updateAuthorizationState for TDLib clients.
      try {
        final state = await client.send({'@type': 'getAuthorizationState'});
        unawaited(handleState(state['@type'] as String?));
      } catch (_) {
        unawaited(handleState('authorizationStateWaitTdlibParameters'));
      }
      await completer.future;
    } finally {
      timer.cancel();
      await sub.cancel();
    }
  }

  Future<_BotWorkerState?> _bootWorker(StoredUploadBot bot) async {
    if (_disposed) return null;
    final existing = _workers[bot.id];
    if (existing != null && existing.ready && existing.client != null) {
      return existing;
    }
    if (existing?.bootFuture != null) {
      await existing!.bootFuture;
      return _workers[bot.id];
    }

    final creds = getApiCredentials();
    if (creds == null || creds.apiId <= 0 || creds.apiHash.isEmpty) {
      final errWorker = _BotWorkerState(bot.id)
        ..status = BotWorkerStatus.error
        ..lastError = 'Telegram API credentials unavailable';
      _workers[bot.id] = errWorker;
      _notify();
      return errWorker;
    }

    final worker = _BotWorkerState(bot.id);
    if (existing != null) {
      worker.uploadEvents.addAll(existing.uploadEvents);
    }
    _workers[bot.id] = worker;
    _notify();

    worker.bootFuture = () async {
      TdSender? client;
      try {
        final tdDir = p.join(rootDataDir, 'bots', bot.id, 'td');
        final filesDir = p.join(tdDir, 'files');
        await Directory(filesDir).create(recursive: true);

        client = await _createClient(
          botId: bot.id,
          tdDir: tdDir,
          filesDir: filesDir,
        );
        if (_disposed || !identical(_workers[bot.id], worker)) {
          await _closeClient(client);
          return;
        }
        worker.client = client;

        await _authenticateBotClient(
          client,
          token: bot.token,
          apiId: creds.apiId,
          apiHash: creds.apiHash,
          tdDir: tdDir,
          filesDir: filesDir,
        );
        if (_disposed || !identical(_workers[bot.id], worker)) {
          await _closeClient(client);
          return;
        }

        final me = await client.send({'@type': 'getMe'});
        if (_disposed || !identical(_workers[bot.id], worker)) {
          await _closeClient(client);
          return;
        }
        final username = _extractUsername(me);
        final fullName = [
          (me['first_name'] as String?) ?? '',
          (me['last_name'] as String?) ?? '',
        ].where((s) => s.trim().isNotEmpty).join(' ').trim();
        store.updateBotMeta(
          bot.id,
          username: username,
          name: bot.name.isNotEmpty ? bot.name : fullName,
        );
        worker.ready = true;
        worker.status = BotWorkerStatus.ready;
        worker.lastError = null;
      } catch (e) {
        worker.ready = false;
        worker.status = BotWorkerStatus.error;
        worker.lastError = _maskTokenInError(e, bot.token);
        worker.lastErrorAtMs = _nowMs();
        if (client != null) {
          try {
            await _closeClient(client);
          } catch (_) {}
        }
        worker.client = null;
      } finally {
        worker.bootFuture = null;
        _notify();
      }
    }();

    await worker.bootFuture;
    return worker;
  }

  Future<bool> _ensureChatResolved(_BotWorkerState worker, int chatId) async {
    final client = worker.client;
    if (client == null) return false;
    if (worker.resolvedChats.contains(chatId)) return true;
    try {
      await client.send({'@type': 'getChat', 'chat_id': chatId});
      worker.resolvedChats.add(chatId);
      return true;
    } catch (_) {
      final sgId = chatIdToSupergroupId(chatId);
      if (sgId == null) return false;
      try {
        await client.send({
          '@type': 'createSupergroupChat',
          'supergroup_id': sgId,
          'force': false,
        });
        await client.send({'@type': 'getChat', 'chat_id': chatId});
        worker.resolvedChats.add(chatId);
        return true;
      } catch (_) {
        try {
          await client.send({'@type': 'getSupergroup', 'supergroup_id': sgId});
          await client.send({
            '@type': 'createSupergroupChat',
            'supergroup_id': sgId,
            'force': true,
          });
          await client.send({'@type': 'getChat', 'chat_id': chatId});
          worker.resolvedChats.add(chatId);
          return true;
        } catch (_) {
          return false;
        }
      }
    }
  }

  Future<void> syncClients() async {
    if (_disposed) return;
    final enabledPool = store.isEnabled;
    final bots = store.getInternalBots();
    final activeIds = enabledPool
        ? bots.where((b) => b.enabled).map((b) => b.id).toSet()
        : <String>{};

    for (final botId in _workers.keys.toList(growable: false)) {
      if (!activeIds.contains(botId)) {
        await stopWorker(botId);
      }
    }

    if (!enabledPool) {
      _notify();
      return;
    }

    await Future.wait(
      bots.where((b) => activeIds.contains(b.id)).map(_bootWorker),
    );
    _notify();
  }

  Future<void> stopWorker(String botId) async {
    final worker = _workers.remove(botId);
    if (worker == null) return;
    worker.ready = false;
    worker.status = BotWorkerStatus.stopped;
    final client = worker.client;
    worker.client = null;
    if (client != null) {
      try {
        await _closeClient(client);
      } catch (_) {}
    }
    _notify();
  }

  Future<BotUploadLease?> acquireBot(
    int chatId, {
    Set<String>? excludeBotIds,
  }) async {
    if (!isEnabled) return null;
    final bots =
        store.getInternalBots().where((b) => b.enabled).toList(growable: false);
    if (bots.isEmpty) return null;

    final nowMs = _nowMs();
    for (final bot in bots) {
      if (excludeBotIds?.contains(bot.id) == true) continue;
      final existingWorker = _workers[bot.id];
      final shouldRetryError = existingWorker != null &&
          existingWorker.status == BotWorkerStatus.error &&
          existingWorker.bootFuture == null &&
          (nowMs - existingWorker.lastErrorAtMs) >= 30000;
      if (existingWorker == null || shouldRetryError) {
        unawaited(_bootWorker(bot));
      }
    }

    List<({
      _BotWorkerState worker,
      int activeUploads,
      bool isSlow,
      int slowCooldownUntilMs,
      int bytes24h,
      int order,
    })> collectCandidates() {
      final ts = _nowMs();
      final list = <({
        _BotWorkerState worker,
        int activeUploads,
        bool isSlow,
        int slowCooldownUntilMs,
        int bytes24h,
        int order,
      })>[];
      for (var i = 0; i < bots.length; i++) {
        final bot = bots[i];
        if (excludeBotIds?.contains(bot.id) == true) continue;
        final worker = _workers[bot.id];
        if (worker == null || !worker.ready || worker.client == null) continue;
        if (worker.cooldownUntilMs > ts) continue;
        if (worker.inaccessibleChats.contains(chatId)) continue;
        list.add((
          worker: worker,
          activeUploads: worker.activeUploads,
          isSlow: worker.slowCooldownUntilMs > ts,
          slowCooldownUntilMs: worker.slowCooldownUntilMs,
          bytes24h: _bytes24h(worker, ts),
          order: (i - _rrCursor + bots.length) % bots.length,
        ));
      }
      return list;
    }

    final waited = <Future<void>>{};
    var candidates = collectCandidates();
    while (!candidates.any((c) => c.activeUploads == 0 && !c.isSlow)) {
      final pending = <Future<void>>[];
      for (final bot in bots) {
        if (excludeBotIds?.contains(bot.id) == true) continue;
        final bf = _workers[bot.id]?.bootFuture;
        if (bf != null && !waited.contains(bf)) {
          pending.add(bf);
        }
      }
      if (pending.isEmpty) break;
      await Future.any(pending.map((f) async {
        try {
          await f;
        } finally {
          waited.add(f);
        }
      }));
      if (_disposed) return null;
      candidates = collectCandidates();
    }

    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final activeCmp = a.activeUploads.compareTo(b.activeUploads);
      if (activeCmp != 0) return activeCmp;
      final slowCmp = (a.isSlow ? 1 : 0).compareTo(b.isSlow ? 1 : 0);
      if (slowCmp != 0) return slowCmp;
      if (a.isSlow && b.isSlow) {
        final slowUntilCmp =
            a.slowCooldownUntilMs.compareTo(b.slowCooldownUntilMs);
        if (slowUntilCmp != 0) return slowUntilCmp;
      }
      final bytesCmp = a.bytes24h.compareTo(b.bytes24h);
      if (bytesCmp != 0) return bytesCmp;
      return a.order.compareTo(b.order);
    });

    final chosen = candidates.first.worker;
    _rrCursor = (_rrCursor + 1) % bots.length;
    chosen.activeUploads++;

    final resolved = await _ensureChatResolved(chosen, chatId);
    if (!resolved) {
      chosen.activeUploads =
          chosen.activeUploads > 0 ? chosen.activeUploads - 1 : 0;
      chosen.inaccessibleChats.add(chatId);
      chosen.lastError =
          'Bot cannot access this channel (add bot as channel Admin)';
      _notify();
      final nextExcluded = <String>{...?excludeBotIds, chosen.botId};
      return acquireBot(chatId, excludeBotIds: nextExcluded);
    }

    final pub = store
        .getPublicBots()
        .where((b) => b.id == chosen.botId)
        .firstOrNull;
    final uploaderLabel = pub != null && pub.username.isNotEmpty
        ? '@${pub.username}'
        : (pub != null && pub.name.isNotEmpty
            ? pub.name
            : (pub?.maskedToken ?? chosen.botId));

    return BotUploadLease(
      botId: chosen.botId,
      uploaderLabel: uploaderLabel,
      client: chosen.client!,
      onRelease: () {
        chosen.activeUploads =
            chosen.activeUploads > 0 ? chosen.activeUploads - 1 : 0;
        _notify();
      },
      onSuccess: (bytes, speedBps) {
        final ts = _nowMs();
        if (bytes > 0) {
          chosen.uploadEvents.add(_UploadEvent(ts, bytes));
          _pruneEvents(chosen, ts);
        }
        if (speedBps > 0) {
          if (bytes >= _kSlowBotMinBytes && speedBps < _kSlowBotSpeedBps) {
            chosen.slowCooldownUntilMs = ts + _kSlowBotCooldownMs;
          } else if (speedBps >= _kSlowBotSpeedBps) {
            chosen.slowCooldownUntilMs = 0;
          }
        }
        chosen.lastError = null;
        if (chosen.cooldownUntilMs <= ts) {
          chosen.status = BotWorkerStatus.ready;
        }
        _notify();
      },
      onFlood: (waitSec) {
        final ts = _nowMs();
        final safeWait = waitSec < 1 ? 30 : waitSec;
        final until = ts + (safeWait + 5) * 1000;
        if (until > chosen.cooldownUntilMs) {
          chosen.cooldownUntilMs = until;
        }
        chosen.status = BotWorkerStatus.cooldown;
        chosen.lastError = 'FLOOD_WAIT_$safeWait';
        _notify();
      },
      onInaccessible: (targetChatId, reason) {
        chosen.inaccessibleChats.add(targetChatId);
        final token = store.getBotToken(chosen.botId) ?? '';
        chosen.lastError = _maskTokenInError(reason, token);
        chosen.lastErrorAtMs = _nowMs();
        _notify();
      },
      onError: (reason) {
        final token = store.getBotToken(chosen.botId) ?? '';
        chosen.lastError = _maskTokenInError(reason, token);
        chosen.lastErrorAtMs = _nowMs();
        _notify();
      },
    );
  }

  Future<BotTestResult> testBot(String botId, {int? chatId}) async {
    final bot =
        store.getInternalBots().where((b) => b.id == botId).firstOrNull;
    if (bot == null) {
      return const BotTestResult(ok: false, error: 'Bot not found');
    }

    final wasRunning = _workers.containsKey(botId);
    final worker = await _bootWorker(bot);
    if (worker == null || !worker.ready || worker.client == null) {
      return BotTestResult(
        ok: false,
        error: worker?.lastError ?? 'Bot authentication failed',
      );
    }

    final pub = store.getPublicBots().where((b) => b.id == botId).firstOrNull;
    bool? canPost;
    if (chatId != null) {
      final resolved = await _ensureChatResolved(worker, chatId);
      if (!resolved) {
        canPost = false;
      } else {
        final sgId = chatIdToSupergroupId(chatId);
        if (sgId != null) {
          try {
            final sg = await worker.client!.send({
              '@type': 'getSupergroup',
              'supergroup_id': sgId,
            });
            final status = sg['status'] as Map<String, dynamic>?;
            canPost = isWritableSupergroupStatus(status);
          } catch (_) {
            canPost = false;
          }
        } else {
          canPost = true;
        }
      }
      if (canPost) {
        worker.inaccessibleChats.remove(chatId);
        worker.lastError = null;
      } else {
        worker.inaccessibleChats.add(chatId);
        worker.lastError =
            'Bot cannot access this channel (add bot as channel Admin)';
      }
      _notify();
    }

    if (!wasRunning && (!store.isEnabled || !bot.enabled)) {
      await stopWorker(botId);
    }

    return BotTestResult(
      ok: true,
      username: pub?.username ?? '',
      name: pub?.name ?? '',
      canPost: canPost,
    );
  }

  BotPoolSnapshot getSnapshot() {
    final nowMs = _nowMs();
    final enabledPool = store.isEnabled;
    final bots = store.getPublicBots().map((bot) {
      final worker = _workers[bot.id];
      final cooldownUntil =
          worker != null && worker.cooldownUntilMs > nowMs
              ? worker.cooldownUntilMs
              : 0;
      BotWorkerStatus status;
      if (!bot.enabled || !enabledPool) {
        status = BotWorkerStatus.disabled;
      } else if (worker == null) {
        status = BotWorkerStatus.stopped;
      } else if (cooldownUntil > 0) {
        status = BotWorkerStatus.cooldown;
      } else {
        status = worker.status;
      }
      return BotWorkerSnapshot(
        id: bot.id,
        name: bot.name,
        username: bot.username,
        maskedToken: bot.maskedToken,
        enabled: bot.enabled,
        status: status,
        cooldownRemainingSec: cooldownUntil > 0
            ? ((cooldownUntil - nowMs) / 1000).ceil()
            : 0,
        activeUploads: worker?.activeUploads ?? 0,
        uploadedBytes24h: worker != null ? _bytes24h(worker, nowMs) : 0,
        lastError: worker?.lastError,
      );
    }).toList(growable: false);
    return BotPoolSnapshot(enabled: enabledPool, bots: bots);
  }

  Future<void> dispose() async {
    _disposed = true;
    final ids = _workers.keys.toList(growable: false);
    await Future.wait(ids.map(stopWorker));
  }
}
