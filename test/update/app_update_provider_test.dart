import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/providers/app_update_provider.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/update/app_update_checker.dart';

import '../helpers/test_db.dart';

http.Response _utf8Json(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

AppUpdateChecker _mockChecker(
  String remoteTag, {
  int statusCode = 200,
  void Function()? onCall,
}) {
  return AppUpdateChecker(
    httpClient: MockClient((_) async {
      onCall?.call();
      if (statusCode != 200) return http.Response('', statusCode);
      return _utf8Json(
        '{"tag_name":"$remoteTag","published_at":"2026-12-19T00:00:00Z","body":"- [Mới] Demo"}',
      );
    }),
  );
}

void main() {
  late IndexDb db;
  late String dbPath;

  setUp(() async {
    sqfliteFfiInit();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
  });

  tearDown(() async {
    await db.close();
    await deleteTestDb(dbPath);
  });

  test('silent check schedules announcement dialog once and persists skip/acknowledge', () async {
    final provider = AppUpdateProvider(
      checker: _mockChecker('v1.2.0'),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    await provider.attachDb(db);
    await provider.checkSilently();

    expect(provider.updateAvailable, isTrue);
    expect(provider.remoteVersion, '1.2.0');
    expect(provider.shouldShowBanner, isTrue);
    expect(provider.announcementDialogPending, isTrue);

    await provider.acknowledgeUpdateAnnouncement();
    expect(provider.announcementDialogPending, isFalse);
    expect(await db.getAcknowledgedUpdateVersion(), '1.2.0');
    expect(provider.shouldShowBanner, isFalse);

    await provider.checkSilently();
    expect(provider.announcementDialogPending, isFalse);

    await provider.skipUpdateVersion('1.2.0');
    expect(await db.getSkippedUpdateVersion(), '1.2.0');
    expect(provider.shouldShowBanner, isFalse);
    provider.dispose();
  });

  test('newer version overrides previously dismissed/skipped version', () async {
    var remote = 'v1.1.0';
    final provider = AppUpdateProvider(
      checker: AppUpdateChecker(
        httpClient: MockClient((_) async => _utf8Json(
              '{"tag_name":"$remote","body":"- [Cải tiến] Faster"}',
            )),
      ),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    await provider.attachDb(db);
    await provider.checkSilently();
    await provider.skipUpdateVersion('1.1.0');
    expect(provider.shouldShowBanner, isFalse);

    remote = 'v1.2.0';
    await provider.checkSilently();
    expect(provider.shouldShowBanner, isTrue);
    expect(provider.announcementDialogPending, isTrue);
    provider.dispose();
  });

  test('maybeCheckUpdateAfterResume respects throttle window and autoCheckUpdates toggle', () async {
    var calls = 0;
    var clock = DateTime.utc(2026, 12, 19, 10, 0);
    final provider = AppUpdateProvider(
      checker: _mockChecker('v1.2.0', onCall: () => calls++),
      versionLoader: () async => '1.0.0',
      now: () => clock,
      resumeThrottle: const Duration(hours: 6),
      autoCheckOnAttach: false,
    );
    await provider.attachDb(db);

    await provider.maybeCheckUpdateAfterResume();
    expect(calls, 1);

    clock = clock.add(const Duration(hours: 2));
    await provider.maybeCheckUpdateAfterResume();
    expect(calls, 1);

    clock = clock.add(const Duration(hours: 5));
    await provider.maybeCheckUpdateAfterResume();
    expect(calls, 2);

    await provider.setAutoCheckUpdates(false);
    expect(await db.getAutoCheckUpdates(), isFalse);
    clock = clock.add(const Duration(hours: 10));
    await provider.maybeCheckUpdateAfterResume();
    expect(calls, 2);
    provider.dispose();
  });

  test('manual checkForUpdatesNow returns result and surfaces AppUpdateException', () async {
    final okProvider = AppUpdateProvider(
      checker: _mockChecker('v1.0.0'),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    final res = await okProvider.checkForUpdatesNow();
    expect(res.hasUpdate, isFalse);
    expect(res.currentVersion, '1.0.0');
    okProvider.dispose();

    final errProvider = AppUpdateProvider(
      checker: _mockChecker('v1.2.0', statusCode: 429),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    await expectLater(
      errProvider.checkForUpdatesNow(),
      throwsA(isA<AppUpdateException>().having((e) => e.code, 'code', 'rate_limited')),
    );
    errProvider.dispose();
  });

  test('checkForUpdatesNow shares an in-flight checkSilently request', () async {
    var calls = 0;
    final gate = Completer<void>();
    final provider = AppUpdateProvider(
      checker: AppUpdateChecker(
        httpClient: MockClient((_) async {
          calls++;
          await gate.future;
          return _utf8Json('{"tag_name":"v1.3.0","body":"- [Mới] Shared"}');
        }),
      ),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    addTearDown(provider.dispose);

    final silent = provider.checkSilently();
    final manual = provider.checkForUpdatesNow();
    gate.complete();

    await silent;
    final res = await manual;
    expect(calls, 1);
    expect(res.remoteVersion, '1.3.0');
    expect(provider.announcementDialogPending, isFalse);
  });

  test('maybeCheckUpdateAfterResume does not consume throttle after transient failure', () async {
    var calls = 0;
    var shouldFail = true;
    final clock = DateTime.utc(2026, 12, 19, 12, 0);
    final provider = AppUpdateProvider(
      checker: AppUpdateChecker(
        httpClient: MockClient((_) async {
          calls++;
          if (shouldFail) return http.Response('', 503);
          return _utf8Json('{"tag_name":"v1.2.0"}');
        }),
      ),
      versionLoader: () async => '1.0.0',
      now: () => clock,
      resumeThrottle: const Duration(hours: 6),
      autoCheckOnAttach: false,
    );
    addTearDown(provider.dispose);
    await provider.attachDb(db);

    await provider.maybeCheckUpdateAfterResume();
    expect(calls, 1);

    shouldFail = false;
    await provider.maybeCheckUpdateAfterResume();
    expect(calls, 2);

    // Succeeds once -> subsequent call inside throttle window is skipped.
    await provider.maybeCheckUpdateAfterResume();
    expect(calls, 2);
  });

  test('attachDb handles dirty writes, account DB switches, and dispose safely', () async {
    final db2Path = nextTestDbPath();
    final db2 = await IndexDb.open(databaseFactoryFfi, db2Path);
    addTearDown(() async {
      await db2.close();
      await deleteTestDb(db2Path);
    });
    await db2.setAcknowledgedUpdateVersion('1.2.0');

    final provider = AppUpdateProvider(
      checker: _mockChecker('v1.2.0'),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );

    // Start attachDb and immediately mutate autoCheckUpdates before await completes.
    final attachFuture = provider.attachDb(db);
    await provider.setAutoCheckUpdates(false);
    await attachFuture;
    expect(provider.autoCheckUpdates, isFalse);

    await provider.checkSilently();
    expect(provider.announcementDialogPending, isTrue);

    // Switching to an account DB that already acknowledged v1.2.0 clears pending flag.
    await provider.attachDb(db2);
    expect(provider.announcementDialogPending, isFalse);
    expect(provider.acknowledgedUpdateVersion, '1.2.0');

    // Disposing while attachDb is pending does not throw.
    final provider2 = AppUpdateProvider(
      checker: _mockChecker('v1.2.0'),
      versionLoader: () async => '1.0.0',
      autoCheckOnAttach: false,
    );
    final pendingAttach = provider2.attachDb(db);
    provider2.dispose();
    await pendingAttach;
  });
}
