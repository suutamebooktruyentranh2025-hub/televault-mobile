# TDLib Encryption Key Recovery Implementation Plan

## Spec
- [2026-12-19-tdlib-encryption-key-recovery-design.md](file:///Users/admin/Documents/Projects/televault-mobile/docs/superpowers/specs/2026-12-19-tdlib-encryption-key-recovery-design.md)

## Tasks

- [x] **Step 1**: Write spec and TDD implementation plan.
- [x] **Step 2.1**: Implement `TdDbKeyStore` with strict TDD (`test/td_db_key_store_test.dart` -> `lib/services/telegram/td_db_key_store.dart`).
- [x] **Step 2.2**: Add `TdWrongEncryptionKeyException` and cancellable `_AuthStateWaiter` to `AuthService` with strict TDD (`test/auth_service_test.dart` -> `lib/services/telegram/auth_service.dart`).
- [x] **Step 2.3**: Implement `openTdSessionWithRecovery`, `resetAccountTdDirectory`, `resetActiveTdSession`, and clean TDLib shutdown in `lib/app_bootstrap.dart` with strict TDD (`test/app_bootstrap_recovery_test.dart`).
- [x] **Step 2.4**: Add boot error classification, `retryStart()`, `resetLocalTdSessionAndRetry()`, `authNoticeKey`, and error guards in `lib/providers/session_provider.dart` with strict TDD (`test/session_provider_test.dart`).
- [x] **Step 2.5**: Update localization (`lib/locale/app_strings.dart`, `test/app_strings_test.dart`), `AuthScreen` notice banner (`lib/screens/auth_screen.dart`), `BootErrorCardScaffold` (`lib/main.dart`), `test/auth_screen_test.dart`, and disable Auto Backup in `android/app/src/main/AndroidManifest.xml`.
- [x] **Step 3**: Run structured code review via `research` subagent over all modified/new files.
- [x] **Step 4.1**: Fix Critical & Important review findings (concurrency guards, `_bootGeneration`, `_AuthInitCancelledException`, shared `shutdownTd`, delete-failure guard, `markUnencrypted` leak guard, single continuous update listener, D2D backup rules, narrowed 401 matching, `PlatformException` recovery, top-level `hasExistingTdDb`, duplicate submit guards, `liveRegion` semantics, `SelectableText`) with regression tests.
- [x] **Step 4.2**: Run `flutter analyze && flutter test && git status -sb` and verify live upgrade + restart on `emulator-5554`.
