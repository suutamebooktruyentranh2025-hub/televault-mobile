# Tag-Only GitHub Actions & Linux CI 27-Test Failure Fix — Design Spec

## Problem Statement
1. Pushing regular commits to `master` currently triggers `.github/workflows/ci.yml`; the user wants GitHub Actions to run automatically **only** when a version tag (`v*`) is created and pushed.
2. In `.github/workflows/build-release.yml` on `ubuntu-latest`, `flutter test` failed with **`327 tests passed, 27 failed`** (while all 354 tests pass on macOS).

## Root Cause Analysis
- `lib/services/app_secure_storage.dart` checked `if (Platform.isMacOS)` to decide whether to use the file-backed store (`_supportDirectory`) vs `FlutterSecureStorage`.
- Across 4 test suites (`app_bootstrap_recovery_test.dart` = 9, `td_db_key_store_test.dart` = 4, `telegram_api_credentials_store_test.dart` = 3, `session_provider_test.dart` = 11 -> **exact total = 27 tests**), tests construct `AppSecureStorage(supportDirectory: () async => tempDir)`.
- On macOS, `Platform.isMacOS == true`, so those tests used `tempDir`. On Linux (`ubuntu-latest`), `Platform.isMacOS == false`, so `AppSecureStorage` ignored the injected `supportDirectory` and called the unmocked `FlutterSecureStorage` MethodChannel, failing all 27 tests.

## Approaches Considered
1. **GitHub Actions triggers**:
   - *Option A — Delete `ci.yml`*: removes manual on-demand verify workflow.
   - *Option B — Switch `ci.yml` to manual-only (`workflow_dispatch`) and keep tag-triggered CI + build + release in `build-release.yml` (Selected)*: pushing to `master`/`main` or opening PRs triggers zero automated runs; pushing `v*` tags triggers only `build-release.yml` (no duplicate runs); `ci.yml` remains callable manually via UI. Also upgrade `actions/setup-java@v4` -> `@v5` and run the `fetch_tdlib.sh` bash syntax/trap guard inside `prepare-release`.
2. **`AppSecureStorage` cross-platform file-store selection**:
   - *Option A — Mock `MethodChannel` in every test file*: brittle and duplicates channel stubs across 4+ test files while leaving `supportDirectory` silently ignored on non-macOS hosts.
   - *Option B — Honor injected `supportDirectory` / `secureStorage` / `useFileStore` cleanly in `AppSecureStorage` (Selected)*:
     - `shouldUseFileStore({isMacOS, hasCustomSecureStorage, hasCustomSupportDirectory, useFileStore})`:
       - If `useFileStore != null`, return `useFileStore`.
       - Else if `hasCustomSecureStorage`, return `false`.
       - Else return `isMacOS || hasCustomSupportDirectory`.
     - Production Android/iOS (`AppSecureStorage()`): `false` (uses `FlutterSecureStorage` Keystore/Keychain unchanged).
     - Production macOS (`AppSecureStorage()`): `true` (uses app-support file store unchanged).
     - Tests passing `AppSecureStorage(supportDirectory: () async => tempDir)` on macOS, Linux CI, and Windows: `true` (deterministic temp file store on every OS).
