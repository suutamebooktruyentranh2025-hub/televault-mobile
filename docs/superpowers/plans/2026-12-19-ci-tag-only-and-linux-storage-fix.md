# Tag-Only GitHub Actions & Linux CI 27-Test Failure Fix — Implementation Plan

## Spec
- [2026-12-19-ci-tag-only-and-linux-storage-fix-design.md](file:///Users/admin/Documents/Projects/televault-mobile/docs/superpowers/specs/2026-12-19-ci-tag-only-and-linux-storage-fix-design.md)

## Tasks
- [x] **Step 1 (RED)**: Write `test/app_secure_storage_test.dart` covering `AppSecureStorage.shouldUseFileStore` truth table (Linux CI with `supportDirectory`, Android/iOS prod default, macOS prod default, explicit `secureStorage` mock, explicit `useFileStore` overrides) plus read/write/delete/invalid-key sanitization with `useFileStore: true` and mock `FlutterSecureStorage` delegation with `useFileStore: false`. Confirm RED.
- [x] **Step 2 (GREEN)**: Update `lib/services/app_secure_storage.dart` to resolve `_useFileStore` via `AppSecureStorage.shouldUseFileStore(...)` and route `read`/`write`/`delete` via `_useFileStore`. Confirm GREEN.
- [x] **Step 3**: Update `.github/workflows/ci.yml` to manual-only (`on: workflow_dispatch:`) so pushing to `master`/`main` never triggers Actions; update `.github/workflows/build-release.yml` to upgrade `actions/setup-java@v5` and include the `tool/fetch_tdlib.sh` syntax/trap guard in `prepare-release`.
- [x] **Step 4**: Run structured code review, confirm 0 Critical/Important issues and no other Linux-specific test gaps, mark plan tasks `[x]`, and run final verification (`flutter analyze && flutter test && bash -n tool/fetch_tdlib.sh && node scripts/extract-release-notes.js v1.0.0 ... && flutter build apk --debug && git status -sb`).
