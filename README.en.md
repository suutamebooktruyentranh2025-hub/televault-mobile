<p align="center">
  <img src="assets/icon/icon.png" alt="TeleVault Logo" width="100" height="100" style="border-radius: 20px;" />
</p>

<h1 align="center">TeleVault Mobile</h1>

<p align="center">
  <b>Transform your Telegram account into an unlimited cloud storage drive — manage files, preview media, share seamlessly, and run multi-threaded transfers on mobile &amp; desktop.</b>
</p>

<p align="center">
  <a href="README.md"><b>Tiếng Việt</b></a> • <a href="README.en.md"><b>English</b></a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/version-1.0.0-blue.svg" alt="Version 1.0.0" />
  <img src="https://img.shields.io/badge/Flutter-3.x-02569B?logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Dart-3.11+-0175C2?logo=dart&logoColor=white" alt="Dart 3.11+" />
  <img src="https://img.shields.io/badge/TDLib-FFI-26A5E4?logo=telegram&logoColor=white" alt="TDLib FFI" />
  <img src="https://img.shields.io/badge/platform-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Windows%20%7C%20Linux-lightgrey.svg" alt="Platform" />
  <img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT License" />
</p>

---

## 📖 Overview

**TeleVault Mobile** is a cross-platform application built with Flutter, Dart, and Telegram TDLib (via `dart:ffi`). It turns your personal or shared Telegram channels into a Google Drive-inspired cloud file manager — supporting automatic splitting for files larger than 2 GB, fast local SQLite indexing, built-in image/video/PDF/text previews, persistent transfer queues, and an adaptive layout for phones, tablets, and desktops.

---

## ✨ Key Features

### 1. ☁️ Unlimited Storage Vaults (Personal & Shared)
* **Private & Shared Vaults**: Upload, organize folders, and download files across your personal Telegram Vault channel or shared channels you have access to.
* **Automatic >2 GB File Splitting**: Automatically splits files exceeding Telegram's limit into SHA-256 verified parts and reassembles them transparently on download.
* **3 Browse Scopes & Smart Breadcrumb**: Switch effortlessly between `Folders`, `Stories`, and `Flat Files`; includes color-coded folder Tags, instant search, Trash (restore / permanent delete), and a responsive breadcrumb bar that collapses neatly on compact screens.
* **Fast Local Indexing**: Metadata and folder trees are indexed locally in SQLite (`sqflite` / `sqflite_common_ffi`) for near-instant browsing across tens of thousands of files.

### 2. 📱 Built-in Media Preview & Quick Sharing
* **In-App Preview**: Open images, videos (`media_kit`), PDF documents (`pdfx`), and text files directly inside the app.
* **Seamless Intake & Export**: Supports incoming shares on mobile (`receive_sharing_intent`), drag-and-drop on desktop (`desktop_drop`), native sharing (`share_plus`), and opening in external apps (`open_filex`).

### 3. ⚡ Multi-Threaded Transfers & Auto-Recovery
* **Unified Transfer Queue**: Configurable concurrency, real-time upload/download progress with speed and ETA, status filters (`All · Active · Failed · Done`), and pause/resume controls.
* **Persistent Transfer Journal & Wakelock**: Queued transfers are persisted in SQLite to resume across restarts, with `wakelock_plus` keeping transfers alive on mobile devices.

### 4. 🔐 Local Security & Encryption Key Recovery
* **Per-User API Credentials**: Users provide their own `api_id` / `api_hash` stored securely via `EncryptedSharedPreferences` on Android, Keychain on iOS, and a dedicated app-support store on macOS — no secrets baked into builds.
* **Per-Account TDLib Keys & Safe Recovery**: `TdDbKeyStore` isolates encryption keys per account, attempts a non-destructive empty-key fallback first, and refreshes only the unreadable `td/` folder when needed while keeping `index.db` and API credentials intact.
* **Backup & Transfer Protection**: Configures `android:allowBackup="false"`, `backup_rules.xml`, and `data_extraction_rules.xml` to prevent Android Auto Backup or D2D transfers from restoring TDLib files without matching Keystore keys.

### 5. 🎨 Multi-Account, Adaptive UI & 13 Color Themes
* **Multi-Account Telegram**: Sign in and switch smoothly between multiple Telegram accounts on the same device.
* **Adaptive Layout**: Bottom `NavigationBar` + bottom-sheet actions on compact phones; full `DriveSidebar` workspace on tablets and desktops.
* **13 Curated Themes & Bilingual UI**: Supports Light / Dark / System modes, 13 preset palettes (including OLED Dark), and symmetric Vietnamese/English localization.

---

## 📱 System Requirements

| Platform | Architecture | Minimum OS Version |
|---|---|---|
| **Android** | `arm64-v8a`, `armeabi-v7a`, `x86_64` | Android 7.0 (API 24) or later |
| **iOS** | `arm64` | iOS 13.0 or later |
| **macOS** | Apple Silicon (`arm64`) / Intel (`x64`) | macOS 12 Monterey or later |
| **Windows** | `x64` | Windows 10 (1809 or later) or Windows 11 |
| **Linux** | `x64` | Ubuntu 20.04+ or equivalent distribution |

---

## 🛠️ Tech Stack

* **Framework**: [Flutter](https://flutter.dev/) (3.x) & [Dart](https://dart.dev/) (3.11+)
* **State Management**: [provider](https://pub.dev/packages/provider)
* **Local Database**: [sqflite](https://pub.dev/packages/sqflite) & [sqflite_common_ffi](https://pub.dev/packages/sqflite_common_ffi)
* **Telegram Client**: Native TDLib via `dart:ffi` (`libtdjson`)
* **Media & Preview**: [media_kit](https://pub.dev/packages/media_kit), [pdfx](https://pub.dev/packages/pdfx)
* **Security & Key Storage**: [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage)
* **Platform Utilities**: [file_picker](https://pub.dev/packages/file_picker), [desktop_drop](https://pub.dev/packages/desktop_drop), [receive_sharing_intent](https://pub.dev/packages/receive_sharing_intent), [share_plus](https://pub.dev/packages/share_plus), [open_filex](https://pub.dev/packages/open_filex), [wakelock_plus](https://pub.dev/packages/wakelock_plus)

---

## 🚀 Developer Guide

### Prerequisites
* [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart `>= 3.11.5`)
* [Git](https://git-scm.com/)
* Android Studio / Android SDK (for Android) or Xcode (for iOS / macOS)

### Environment Setup

1. **Clone the repository**:
   ```bash
   git clone <repository-url>
   cd televault-mobile
   ```

2. **Install dependencies**:
   ```bash
   flutter pub get
   ```

3. **Prepare TDLib**:
   * macOS dev (recommended recent build to avoid `406 UPDATE_APP_TO_LOGIN`):
     ```bash
     ./tool/build_tdlib_macos.sh
     ```
   * Other platforms:
     ```bash
     ./tool/fetch_tdlib.sh <macos|ios|android|windows|linux>
     ```

### Sign-in Flow & Optional Dev Shortcut

1. Enter your own `api_id` + `api_hash` from [my.telegram.org/apps](https://my.telegram.org/apps) (stored locally on the device; no credentials need to be embedded in the build).
2. Enter your Telegram phone number → OTP code → 2FA password (if enabled).

For local development, you can optionally create a gitignored `dart_defines.json`:

```json
{
  "TG_API_ID": "your_api_id",
  "TG_API_HASH": "your_api_hash"
}
```

### Running in Development Mode

```bash
# Run on a connected device or emulator
flutter run

# macOS dev helper
./tool/run_dev.sh

# Or pass dart_defines.json
flutter run -d macos --dart-define-from-file=dart_defines.json

# Manually clear local TDLib & index data if needed
./tool/reset_td_data.sh
```

### Running Tests & Verification

```bash
# Static analysis & lints
flutter analyze

# Full unit & widget test suite
flutter test

# TDLib smoke test (requires dart_defines.json or --dart-define=TG_API_ID=...)
dart run tool/macos_smoke.dart --dart-define-from-file=dart_defines.json
```

### Building for Release

```bash
# Android
flutter build apk --release        # or: flutter build appbundle --release

# iOS
flutter build ios --release        # or: flutter build ipa --release

# macOS (TDLib + entitlements are applied automatically via Xcode build phase)
flutter build macos --release

# Manual macOS bundling & signing if needed:
./tool/bundle_tdlib.sh build/macos/Build/Products/Release/televault.app/Contents/Frameworks
codesign --force --deep -s - \
  --entitlements macos/Runner/Release.entitlements \
  build/macos/Build/Products/Release/televault.app

# Windows / Linux
flutter build windows --release
flutter build linux --release
```

#### Android Release Signing (Required for In-Place Updates)

Android only allows **in-place updates** when the new APK is signed with the **same signing certificate (keystore)** as the installed app. If CI builds fall back to an ephemeral debug keystore, users hit `INSTALL_FAILED_UPDATE_INCOMPATIBLE` and are forced to uninstall and reinstall.

Accordingly, `.github/workflows/build-release.yml` **requires release signing secrets for all `v*` tag builds** and validates the decoded keystore with `keytool -list` before Gradle runs (non-tag manual `workflow_dispatch` runs still allow debug signing fallback for testing).

1. **Generate a persistent keystore** (keep the `.jks` file backed up safely and **never** commit it):

```bash
keytool -genkey -v -keystore ~/televault-release.jks \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -alias televault
```

2. **Encode it as base64** for GitHub Actions:

```bash
# macOS
base64 -i ~/televault-release.jks | pbcopy

# Linux
base64 -w 0 ~/televault-release.jks
```

3. **Add GitHub Secrets** under `Settings → Secrets and variables → Actions`:

| Secret | Value |
| :--- | :--- |
| `ANDROID_KEYSTORE_BASE64` | Base64-encoded contents of the `.jks` file |
| `ANDROID_KEYSTORE_PASSWORD` | Keystore password |
| `ANDROID_KEY_ALIAS` | Key alias (e.g. `televault`) |
| `ANDROID_KEY_PASSWORD` | Key password *(optional; defaults to `ANDROID_KEYSTORE_PASSWORD`)* |

4. **Local release signing** (optional): create `android/key.properties` (already listed in `.gitignore`):

```properties
storeFile=/path/to/televault-release.jks
storePassword=YOUR_STORE_PASSWORD
keyAlias=televault
keyPassword=YOUR_KEY_PASSWORD
```

> **Note:** Migrating once from an older debug-signed APK to the first release-signed APK requires a single uninstall and reinstall. Every subsequent release updates in-place without losing app data.

### Regenerating App Icons

```bash
python3 tool/generate_icons.py
```

---

## 📂 Project Structure

```text
├── android/                # Android config, Adaptive Icon & backup/D2D exclusion rules
├── assets/
│   └── icon/               # Master icons synced from TeleVault Desktop (icon.png, icon.svg)
├── docs/                   # Design specs and implementation plans
├── ios/                    # iOS config & opaque RGB AppIcon set (no alpha)
├── lib/
│   ├── locale/             # Symmetric Vietnamese & English dictionaries
│   ├── models/             # Data models (vaultEntry, vaultTree, captionCodec...)
│   ├── providers/          # State management (Session, Vault, SharedVault, DriveUi, Settings)
│   ├── screens/            # Main screens (Home, Browser, SharedVault, Transfers, Preview, Settings...)
│   ├── services/           # IndexDB, VaultService, TransferService, AccountManager, AppSecureStorage...
│   │   └── telegram/       # TDLib FFI client, AuthService, ChannelService, TdDbKeyStore
│   ├── settings/           # App preferences & settings models
│   ├── theme/              # 13-preset Light/Dark/OLED theme system
│   ├── utils/              # Pure helpers (entryName, folderTags, searchText, trash...)
│   ├── widgets/            # Shared UI widgets (DriveBreadcrumb, VaultBreadcrumbBar, VaultMenuSheet...)
│   ├── app_bootstrap.dart  # TDLib/SQLite bootstrap & encryption key recovery
│   └── main.dart           # Flutter entry point
├── macos/                  # macOS config, entitlements & RGBA AppIcon set
├── test/                   # Unit & widget test suite
├── tool/                   # TDLib build/fetch scripts, generate_icons.py, run_dev, reset_td_data & smoke tests
└── windows/                # Windows config & app_icon.ico
```

---

## 🤝 Contributing

Contributions, bug reports, and pull requests are warmly welcomed!
1. Fork the repository.
2. Create a feature branch (`git checkout -b feature/AmazingFeature`).
3. Commit your changes (`git commit -m 'feat: add AmazingFeature'`).
4. Push to your branch (`git push origin feature/AmazingFeature`).
5. Open a Pull Request on GitHub.

---

## 💬 Support & Contact

TeleVault Mobile is maintained by the admin of **Sưu tầm Ebook truyện tranh**.
* **Email**: suutamebooktruyentranh@gmail.com
* **Telegram (Admin)**: [@alexdandan](https://t.me/alexdandan)
* **Telegram Channel**: [Sưu tầm Ebook truyện tranh](https://t.me/suutamebooktruyentranh)

---

## 📜 License & Disclaimer

* Distributed under the open-source **[MIT License](LICENSE)**.
* **Disclaimer**: This software is intended for personal storage and legitimate data backup. Please comply with Telegram's terms of service and respect digital content copyrights.
