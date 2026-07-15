# TDLib Encryption Key Recovery & Storage Hardening

## Context

On startup after a previous run on Android (`emulator-5554`), TeleVault fails to boot and renders:

- Title: `Không thể khởi động TeleVault`
- Error: `TdException(401, Wrong database encryption key)`
- Hint: `Thử: ./tool/reset_td_data.sh && ./tool/run_dev.sh`

## Verified Root Causes

1. **Android `FlutterSecureStorage` encryption-mode mismatch (`lib/app_bootstrap.dart`)**
   - `AppSecureStorage` uses `AndroidOptions(encryptedSharedPreferences: true)` (backing `TelegramApiCredentialsStore`).
   - `_loadOrCreateTdDbKey` bypassed `AppSecureStorage` and created bare `const FlutterSecureStorage()` (`encryptedSharedPreferences: false`).
   - Both instances share `FlutterSecureStorage.xml`. On Run #2+, `AppSecureStorage.read('televault_tg_api_local')` executes first and triggers `checkAndMigrateToEncrypted()` inside `flutter_secure_storage-9.2.4`, migrating and deleting `td_db_key` from unencrypted prefs into `EncryptedSharedPreferences`. Immediately afterward, `_loadOrCreateTdDbKey()` reads unencrypted prefs, receives `null`, generates a brand-new random 32-byte key, writes it back to unencrypted prefs, and passes it to TDLib — producing `TdException(401, Wrong database encryption key)` on every restart.
   - Forensics on `emulator-5554` confirmed both encrypted entries and a freshly rewritten unencrypted `VGhpcy..._td_db_key` in `shared_prefs/FlutterSecureStorage.xml`, while `files/accounts/default/td/{db.sqlite,td.binlog}` remained from the earlier session.
2. **Unhandled `401` on modern TDLib `setTdlibParameters` (`lib/services/telegram/auth_service.dart`)**
   - Modern TDLib (`>= 1.8.6`, `legacySetTdlibParameters == false`) passes `database_encryption_key` directly in `setTdlibParameters`. `_sendTdlibParameters()` only swallowed `code == 400`, letting raw `TdException(401, Wrong database encryption key)` escape.
3. **Leaked `_waitAuthState` subscription and 30s timeout timer (`lib/services/telegram/auth_service.dart`)**
   - When `_sendTdlibParameters()` or `checkDatabaseEncryptionKey` throws, the pre-registered auth-state waiter keeps listening and triggers an unhandled `TimeoutException: TDLib auth state timeout` 30s later (confirmed in `emulator-5554` logcat).
4. **`TdClient` isolate and DB lock leak on `bootstrap()` failure (`lib/app_bootstrap.dart`)**
   - When `auth.init()` or `IndexDb.open()` throws, `auth.dispose()` and `td.close()` were never called.
5. **Android Auto Backup enabled by default (`android/app/src/main/AndroidManifest.xml`)**
   - Missing `android:allowBackup="false"` lets Auto Backup restore TDLib DBs and prefs without the Android Keystore master key.
6. **Missing recovery UX & unwrapped boot paths (`lib/providers/session_provider.dart`, `lib/main.dart`, `lib/locale/app_strings.dart`)**
   - Devices whose original `td_db_key` was already overwritten cannot recover without wiping local `td/` data, yet `_ErrorCardScaffold` shows a desktop-only shell hint with no Retry or Reset actions.
   - `switchAccount()` and `signOutTelegram()` do not wrap `_startWithStoredOrDevCredentials()` in `try/catch`.

## Options Evaluated

1. **Manual-only fix (fix storage mode + friendly error text)** — Leaves already-affected devices permanently bricked until the user manually clears app data or runs a shell script. Rejected.
2. **Silent auto-wipe on 401** — Could wipe an unencrypted DB that only needed an empty key, and gives users no transparency about why they must sign in again. Rejected.
3. **Layered defense-in-depth (Selected)** — Fixes the root storage bug, classifies both modern & legacy 401 errors, fixes waiter and `TdClient` leaks, disables Android Auto Backup, tries non-destructive empty-key fallback before resetting only the unreadable `td/` directory (preserving `index.db`, settings, other accounts, and `TelegramApiCredentials`), surfaces a localized recovery notice on `AuthScreen`, and provides in-app Retry / Reset Local Session controls on boot failure.

## Contracts

### `TdDbKeyStore` (`lib/services/telegram/td_db_key_store.dart`)
- Uses `AppSecureStorage` exclusively on mobile (never bare `const FlutterSecureStorage()`).
- `emptyKeySentinel = '__televault_empty_td_key__'` distinguishes an intentionally unencrypted mobile DB from a missing key (and avoids `AppSecureStorage`'s empty-file-as-null behavior on macOS tests).
- `storageKeyForAccount(accountId)` returns `'td_db_key'` for `'default'`, else `'td_db_key_$accountId'`.
- `hasExistingTdDb(Directory tdDir)` checks recursively for `td.*`, `db.sqlite`, or `*.binlog`.
- `loadOrCreate(tdDir, accountId:)`, `markUnencrypted(tdDir, accountId:)`, `rotateKey(tdDir, accountId:)`, `clearKey(tdDir, accountId:)`.
- Desktop keeps `db_key` behavior (empty key on fresh dir after deleting any stale `db_key`, 64-char hex → base64 migration on existing DB, deleting `db_key` on `markUnencrypted`/`rotateKey`/`clearKey`).

### `AuthService` & `TdWrongEncryptionKeyException` (`lib/services/telegram/auth_service.dart`)
- `TdWrongEncryptionKeyException` wraps `TdException cause` with `static bool matches(TdException e)`.
- Optional `authStateTimeout` parameter (default `Duration(seconds: 30)`).
- Cancellable `_AuthStateWaiter` manages `Completer`, `StreamSubscription`, and `Timer`, ignoring raced errors after cancellation to prevent unhandled zone exceptions.
- `init()` and `_advancePastSetupStates()` register waiters before sending requests and always cancel waiters on failure or `dispose()`.
- Both `_sendTdlibParameters()` and `checkDatabaseEncryptionKey` throw `TdWrongEncryptionKeyException` when `TdWrongEncryptionKeyException.matches(e)` is true.

### `bootstrap()` Recovery & Cleanup (`lib/app_bootstrap.dart`)
- `Bootstrap` gains `final bool recoveredFromEncryptionKeyMismatch` (default `false`).
- `openTdSessionWithRecovery<TClient>(...)`:
  1. Attempt with stored `initialKey`.
  2. On `TdWrongEncryptionKeyException`, shut down attempt cleanly; if `initialKey.isNotEmpty`, retry with `''` and on success call `markUnencrypted` (`recovered: false`).
  3. On unrecoverable `TdWrongEncryptionKeyException`, shut down attempt cleanly, reset only `tdDir` (preserving `index.db` and sibling accounts), rotate key, and retry (`recovered: true`).
  4. On any non-encryption error, shut down attempt cleanly, keep `tdDir` intact, and rethrow.
- `resetAccountTdDirectory` / `resetActiveTdSession` clear only the active account's `td/` directory (recreating `td/files`) and active account key.
- `IndexDb.open` failure also shuts down TDLib cleanly before rethrowing.

### `SessionProvider` (`lib/providers/session_provider.dart`)
- Optional `bootstrapper` and `resetTdSession` callbacks for deterministic testing.
- Exposes `bootErrorIsEncryptionKey` and `authNoticeKey`.
- `_captureBootError` classifies encryption key errors and lands cleanly on `SessionPhase.auth`.
- Guarded `retryStart()` and `resetLocalTdSessionAndRetry()` methods with re-entry protection.
- `switchAccount()` and `signOutTelegram()` catch boot errors cleanly.
- `submitTelegramApiCredentials()` routes encryption key mismatches through `_captureBootError`.
- Successful recovery sets `authNoticeKey = 'tdlib_session_recovered_notice'`, cleared on `_guard`, `ready`, or `signOutAll`.

### UI & Localization & Android Manifest
- `lib/locale/app_strings.dart`: update `tdlib_error_hint` (remove desktop shell command) and add `tdlib_encryption_key_hint`, `tdlib_session_recovered_notice`, `boot_retry`, `boot_reset_session`, `boot_reset_session_retry` in both `vi` and `en`.
- `lib/screens/auth_screen.dart`: optional `noticeText` rendered in a soft-primary info banner when non-null.
- `lib/main.dart`: `BootErrorCardScaffold` with one primary `FilledButton.icon` and one secondary `OutlinedButton.icon` (swapping emphasis based on `isEncryptionKeyError`).
- `android/app/src/main/AndroidManifest.xml`: set `android:allowBackup="false"`.
