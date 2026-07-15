# Auto-Update & GitHub Actions CI/CD Design (crawler_mobile Parity)

## Context

TeleVault Mobile currently has no in-app update checker, no release-signing configuration in Gradle, no automated CI verification workflow, and no automated tag-driven GitHub Release pipeline. This design brings full parity with `crawler_mobile`'s GitHub Releases update engine, rich update UI, Android signing setup, release notes extractor, and GitHub Actions workflows — adapted cleanly for TeleVault Mobile's Flutter/TDLib multi-platform architecture.

## Options Evaluated

1. **Minimal link-only button in Settings**: Opens GitHub Releases page manually. Low effort, but lacks version checks, changelog preview, skip/acknowledge state, resume freshness checks, and automated CI/CD. Rejected.
2. **In-app APK downloader + `REQUEST_INSTALL_PACKAGES`**: High Play Protect / permission friction on Android, unsupported on iOS, and adds complex background download/signature verification attack surface. Rejected.
3. **GitHub Releases API + Rich Modal/Banner + Automated Multi-Platform CI/CD (Selected)**:
   - Checks `releases/latest` via HTTPS against a strict GitHub host allowlist with 2 MB payload cap.
   - Resolves platform-specific release binaries (`.apk`, `.ipa`, `.dmg`/`.zip`, `.exe`/`.msix`, `.AppImage`/`.deb`) with release page fallback.
   - Presents a `crawler_mobile`-style rich update modal (`AppUpdateModal`), Soft Primary top banner (`AppUpdateBannerStrip`), and Settings integration (`SettingsScreen`).
   - Persists `auto_check_updates`, `skipped_update_version`, and `acknowledged_update_version` in SQLite `IndexDb` (`kv` table, zero schema bump).
   - Automates CI (`ci.yml`) and tag-driven Draft→Publish GitHub Releases (`build-release.yml`) with optional Android keystore secrets and safe prebuilt TDLib fetching (`up9cloud/android-libtdjson` `v1.8.65`).

## Architecture & Security Boundaries

### Core Engine (`lib/update/`)
- **`github_release_config.dart`**: Defaults `kTeleVaultReleasesRepo` to `suutamebooktruyentranh2025-hub/televault-mobile` (overridable via `--dart-define=TELEVAULT_RELEASES_REPO=owner/repo`). `isTrustedGitHubReleaseUri()` enforces HTTPS, no control chars, no userinfo, no custom port, and host allowlist (`api.github.com`/`github.com` for API, plus GitHub CDN hosts for asset downloads).
- **`app_semver.dart`**: Strips leading `v`/`V` and `+build` metadata before numeric comparison, and properly orders prereleases (`1.0.1` > `1.0.1-beta.2` > `1.0.1-beta.1`).
- **`version_check_result.dart`**: Immutable result model carrying current/remote version, `hasUpdate`, release metadata (`releaseDate`, localized notes fallback), `releaseUrl`, `launchUri`, `assetName`, and `assetSizeBytes`.
- **`app_changelog_parser.dart`**: Parses markdown/bullet/escaped-newline release notes into categorized `ChangelogItem` entries (`newItem`, `fix`, `improve`, `general`) supporting emojis (`✨`, `🐛`, `⚡`) and `[Tag]` prefixes (`[Mới]`, `[New]`, `[Sửa lỗi]`, `[Fix]`, `[Cải tiến]`, `[Improve]`).
- **`app_update_checker.dart`**: Fetches latest release JSON with 15s timeout and 2 MB cap, handles `403`/`429` (`rate_limited`), `404` (`no_releases`), non-200, invalid JSON, and missing `tag_name`, and resolves the best platform asset across Android, iOS, macOS, Windows, and Linux. `isSafeExternalUpdateUri()` validates launch targets before calling `url_launcher`.

### Persistence & State (`lib/services/index_db.dart`, `lib/providers/app_update_provider.dart`)
- Uses existing `kv` table keys: `auto_check_updates`, `skipped_update_version`, `acknowledged_update_version`.
- `AppUpdateProvider` manages startup silent check (suppressed under `FLUTTER_TEST` by default), throttled foreground resume check (6h window), manual check, skip/acknowledge/dismiss state, and `autoCheckUpdates` toggle.
- `HomeShell` and `SettingsScreen` consume `AppUpdateProvider?` safely so existing widget tests remain 100% compatible.

### UI Hierarchy (`ui-style.md` Compliant)
- **`AppUpdateBannerStrip`**: Tier-2 Soft Primary strip under `DriveTopBar` with dismiss (`✕`) and tap-to-open modal.
- **`AppUpdateModal`**: Constrained to `maxWidth: 480` and `<= 72%` viewport height with scrollable outer container, ghost `✕` close button, version transition pill (`vCurrent → • vRemote`), release date & size chips, categorized changelog badges, two-step inline skip confirmation, single Tier-1 solid `FilledButton.icon` primary CTA (`Cập nhật ngay`), Tier-3 `OutlinedButton` (`Để sau`), and `TextButton.icon` (`Bỏ qua phiên bản này`).
- **`SettingsScreen`**: 4th `AppSurfaceCard` (`Updates & Open Source`) with auto-check switch, check-now row displaying current/available version badge or spinner, and MIT/GitHub Releases link row.

### CI/CD & Release Tooling
- **`android/app/build.gradle.kts`**: Optional `android/key.properties` release signing config with debug fallback when absent.
- **`tool/fetch_tdlib.sh android`**: Safely downloads `up9cloud/android-libtdjson` `v1.8.65` (`jniLibs.tar.gz`, overridable via `TDLIB_ANDROID_ARCHIVE_URL`), validates tar entries against absolute paths and `..` traversal before extracting to staging, copies ABIs into `android/app/src/main/jniLibs/`, and fails loudly if `arm64-v8a/libtdjson.so` is missing.
- **`scripts/extract-release-notes.js`** + **`docs/releases/README.md`**: Extracts release notes from `docs/releases/vX.Y.Z.md`, falling back to `git log` between tags, then a default TeleVault Mobile message.
- **`.github/workflows/ci.yml`**: Runs `flutter analyze`, `flutter test`, and release notes smoke check on `push` (`master`/`main`) and `pull_request`.
- **`.github/workflows/build-release.yml`**: Tag (`v*`) & `workflow_dispatch` pipeline: `prepare-release` (tag/pubspec check + draft release) → parallel `build-android` (TDLib fetch + optional keystore signing + APK) & `build-ios` (unsigned IPA for SideStore) → `publish-release`. All untrusted refs passed via `env:` to prevent shell injection.
