# Auto-Update & GitHub Actions Implementation Plan

## Spec
- [2026-12-19-auto-update-and-ci-design.md](file:///Users/admin/Documents/Projects/televault-mobile/docs/superpowers/specs/2026-12-19-auto-update-and-ci-design.md)

## Tasks

- [x] **Step 1**: Write spec and TDD implementation plan.
- [x] **Step 2.1**: Add `package_info_plus: ^9.0.1` to `pubspec.yaml`, update `.gitignore`, and run `flutter pub get`.
- [x] **Step 2.2**: Implement `lib/update/` (`github_release_config.dart`, `app_semver.dart`, `version_check_result.dart`, `app_changelog_parser.dart`, `app_update_checker.dart`) with TDD (`test/update/`).
- [x] **Step 2.3**: Add update `kv` persistence methods to `lib/services/index_db.dart` (with tests in `test/index_db_test.dart`) and implement `lib/providers/app_update_provider.dart` with TDD (`test/update/app_update_provider_test.dart`).
- [x] **Step 3.1**: Add symmetric `vi`/`en` update strings to `lib/locale/app_strings.dart` and `test/app_strings_test.dart`.
- [x] **Step 3.2**: Implement `lib/widgets/app_update_modal.dart` and `lib/widgets/app_update_banner.dart`.
- [x] **Step 3.3**: Wire `AppUpdateProvider` into `lib/main.dart`, `lib/screens/home_shell.dart`, and `lib/screens/settings_screen.dart`.
- [x] **Step 3.4**: Write widget tests in `test/ui/app_update_modal_test.dart` covering modal, banner, and SettingsScreen integration.
- [x] **Step 4**: Configure Android release signing in `android/app/build.gradle.kts`, upgrade `tool/fetch_tdlib.sh android`, add `scripts/extract-release-notes.js`, `docs/releases/README.md`, `.github/workflows/ci.yml`, and `.github/workflows/build-release.yml`.
- [x] **Step 5**: Run structured code review via `research` subagent, fix all Critical & Important findings with regression tests, and run final chained verification (`flutter analyze && flutter test && bash -n tool/fetch_tdlib.sh && node scripts/extract-release-notes.js ... && flutter build apk --debug && git status -sb`).
