<p align="center">
  <img src="assets/icon/icon.png" alt="TeleVault Logo" width="100" height="100" style="border-radius: 20px;" />
</p>

<h1 align="center">TeleVault Mobile</h1>

<p align="center">
  <b>Biến tài khoản Telegram thành ổ đĩa lưu trữ đám mây không giới hạn — quản lý file, xem trước đa phương tiện, chia sẻ nhanh và truyền tải đa luồng ngay trên di động &amp; máy tính.</b>
</p>

<p align="center">
  <a href="README.md"><b>Tiếng Việt</b></a> • <a href="README.en.md"><b>English</b></a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/phiên%20bản-1.0.0-blue.svg" alt="Phiên bản 1.0.0" />
  <img src="https://img.shields.io/badge/Flutter-3.x-02569B?logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Dart-3.11+-0175C2?logo=dart&logoColor=white" alt="Dart 3.11+" />
  <img src="https://img.shields.io/badge/TDLib-FFI-26A5E4?logo=telegram&logoColor=white" alt="TDLib FFI" />
  <img src="https://img.shields.io/badge/nền%20tảng-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Windows%20%7C%20Linux-lightgrey.svg" alt="Nền tảng" />
  <img src="https://img.shields.io/badge/giấy%20phép-MIT-green.svg" alt="Giấy phép MIT" />
</p>

---

## 📖 Giới Thiệu Tổng Quan

**TeleVault Mobile** là ứng dụng đa nền tảng được xây dựng bằng Flutter, Dart và TDLib của Telegram (qua `dart:ffi`). Ứng dụng biến kênh Telegram cá nhân hoặc kênh chia sẻ thành một kho lưu trữ tệp tin trực quan lấy cảm hứng từ Google Drive — hỗ trợ chia nhỏ tệp lớn hơn 2 GB, đánh chỉ mục siêu tốc bằng SQLite, xem trước trực tiếp ảnh/video/PDF/text, hàng đợi truyền tải bền vững và giao diện thích ứng mượt mà trên cả điện thoại, máy tính bảng lẫn desktop.

---

## ✨ Các Tính Năng Nổi Bật

### 1. ☁️ Kho Lưu Trữ Không Giới Hạn (Vault & Shared Vaults)
* **Private Vault & Shared Vaults**: Upload, tổ chức thư mục và tải xuống trực tiếp trên kênh Telegram Vault cá nhân hoặc các kênh chia sẻ được cấp quyền.
* **Tự Động Chia Nhỏ File Lớn (> 2 GB)**: Tự động tách tệp vượt ngưỡng Telegram thành các phần có mã kiểm tra SHA-256 và ghép lại nguyên vẹn khi tải về.
* **3 Chế Độ Duyệt & Breadcrumb Thông Minh**: Chuyển đổi linh hoạt giữa `Thư mục`, `Bộ truyện` và `Tất cả file`; hỗ trợ gắn thẻ (Tags), tìm kiếm tức thì, Thùng rác (khôi phục / xóa vĩnh viễn) và thanh breadcrumb tự động thu gọn thông minh trên màn hình nhỏ.
* **Chỉ Mục Cục Bộ Siêu Nhanh**: Siêu dữ liệu và cây thư mục được lưu cục bộ bằng SQLite (`sqflite` / `sqflite_common_ffi`) giúp duyệt kho hàng chục nghìn tệp gần như tức thì.

### 2. 📱 Xem Trước Đa Phương Tiện & Chia Sẻ Nhanh
* **Xem Trước Trực Tiếp Trong App**: Hỗ trợ mở nhanh hình ảnh, video (`media_kit`), tài liệu PDF (`pdfx`) và tệp văn bản mà không cần thoát ứng dụng.
* **Nhận & Gửi File Mượt Mà**: Hỗ trợ nhận tệp chia sẻ từ ứng dụng khác trên mobile (`receive_sharing_intent`), kéo-thả trên desktop (`desktop_drop`), chia sẻ nhanh (`share_plus`) và mở bằng ứng dụng ngoài (`open_filex`).

### 3. ⚡ Truyền Tải Đa Luồng & Tự Phục Hồi
* **Hàng Đợi Truyền Tải Hợp Nhất**: Cấu hình số luồng đồng thời, theo dõi tiến độ upload/download thời gian thực kèm tốc độ, thời gian ước tính (`ETA`), bộ lọc trạng thái (`Tất cả · Đang chạy · Lỗi · Hoàn tất`) và tạm dừng/tiếp tục.
* **Lưu Nhật Ký Bền Vững & Giữ Sáng Màn Hình**: Hàng đợi truyền tải được lưu trong SQLite để tự động khôi phục khi mở lại app; tích hợp `wakelock_plus` tránh gián đoạn khi truyền tải tệp lớn trên di động.

### 4. 🔐 Bảo Mật Cục Bộ & Khôi Phục Khóa Mã Hóa
* **Lưu Trữ Thông Tin Đăng Nhập An Toàn**: Mỗi người dùng nhập cặp `api_id` / `api_hash` riêng (lưu qua `EncryptedSharedPreferences` trên Android, Keychain trên iOS và kho tệp cục bộ riêng trên macOS), không cần nhúng khóa bí mật vào bản build.
* **Cô Lập Khóa TDLib Theo Tài Khoản & Tự Khôi Phục**: `TdDbKeyStore` quản lý khóa mã hóa cơ sở dữ liệu theo từng tài khoản, tự động thử fallback an toàn và làm mới riêng thư mục `td/` nếu gặp lệch khóa mã hóa (giữ nguyên `index.db` và API credentials).
* **Chống Rò Rỉ Khi Sao Lưu Thiết Bị**: Cấu hình `android:allowBackup="false"`, `backup_rules.xml` và `data_extraction_rules.xml` để tránh Android Auto Backup / D2D khôi phục dữ liệu TDLib lệch khóa Keystore.

### 5. 🎨 Đa Tài Khoản, Giao Diện Thích Ứng & 13 Chủ Đề Màu
* **Đa Tài Khoản Telegram**: Đăng nhập và chuyển đổi mượt mà giữa nhiều tài khoản Telegram trên cùng một thiết bị.
* **Bố Cục Responsive**: Thanh điều hướng dưới (`NavigationBar`) + Bottom Sheet gọn gàng trên điện thoại; thanh bên (`DriveSidebar`) đầy đủ trên tablet và desktop.
* **13 Chủ Đề Màu & Song Ngữ Vi/En**: Hỗ trợ Light / Dark / System, 13 bảng màu thiết kế sẵn (bao gồm OLED Dark) và từ điển tiếng Việt / tiếng Anh đối xứng.

---

## 📱 Yêu Cầu Hệ Thống

| Nền tảng | Kiến trúc chip | Phiên bản hệ điều hành tối thiểu |
|---|---|---|
| **Android** | `arm64-v8a`, `armeabi-v7a`, `x86_64` | Android 7.0 (API 24) trở lên |
| **iOS** | `arm64` | iOS 13.0 trở lên |
| **macOS** | Apple Silicon (`arm64`) / Intel (`x64`) | macOS 12 Monterey trở lên |
| **Windows** | `x64` | Windows 10 (bản 1809 trở lên) hoặc Windows 11 |
| **Linux** | `x64` | Ubuntu 20.04+ hoặc bản phân phối tương đương |

---

## 🛠️ Công Nghệ Nền Tảng

* **Framework**: [Flutter](https://flutter.dev/) (3.x) & [Dart](https://dart.dev/) (3.11+)
* **Quản Lý Trạng Thái**: [provider](https://pub.dev/packages/provider)
* **Cơ Sở Dữ Liệu Cục Bộ**: [sqflite](https://pub.dev/packages/sqflite) & [sqflite_common_ffi](https://pub.dev/packages/sqflite_common_ffi)
* **Giao Tiếp Telegram**: TDLib native qua `dart:ffi` (`libtdjson`)
* **Đa Phương Tiện & Xem Trước**: [media_kit](https://pub.dev/packages/media_kit), [pdfx](https://pub.dev/packages/pdfx)
* **Bảo Mật & Lưu Trữ Khóa**: [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage)
* **Tiện Ích Nền Tảng**: [file_picker](https://pub.dev/packages/file_picker), [desktop_drop](https://pub.dev/packages/desktop_drop), [receive_sharing_intent](https://pub.dev/packages/receive_sharing_intent), [share_plus](https://pub.dev/packages/share_plus), [open_filex](https://pub.dev/packages/open_filex), [wakelock_plus](https://pub.dev/packages/wakelock_plus)

---

## 🚀 Hướng Dẫn Dành Cho Lập Trình Viên

### Yêu Cầu Cài Đặt
* [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart `>= 3.11.5`)
* [Git](https://git-scm.com/)
* Android Studio / Android SDK (cho Android) hoặc Xcode (cho iOS / macOS)

### Cài Đặt Môi Trường

1. **Clone repository về máy**:
   ```bash
   git clone <repository-url>
   cd televault-mobile
   ```

2. **Cài đặt các gói phụ thuộc**:
   ```bash
   flutter pub get
   ```

3. **Chuẩn bị thư viện TDLib**:
   * macOS dev (khuyến nghị build bản mới để tránh lỗi `406 UPDATE_APP_TO_LOGIN`):
     ```bash
     ./tool/build_tdlib_macos.sh
     ```
   * Các nền tảng khác:
     ```bash
     ./tool/fetch_tdlib.sh <macos|ios|android|windows|linux>
     ```

### Luồng Đăng Nhập & Dev Shortcut (Tùy Chọn)

1. Nhập `api_id` + `api_hash` lấy từ [my.telegram.org/apps](https://my.telegram.org/apps) (ứng dụng lưu cục bộ trên thiết bị, **không** cần nhúng vào bản build).
2. Nhập số điện thoại Telegram → mã OTP → mật khẩu 2FA (nếu có).

Khi dev cục bộ, có thể tạo `dart_defines.json` (đã gitignore) để truyền sẵn API credentials:

```json
{
  "TG_API_ID": "your_api_id",
  "TG_API_HASH": "your_api_hash"
}
```

### Chạy Môi Trường Phát Triển (Dev Mode)

```bash
# Chạy trên thiết bị / emulator đang kết nối
flutter run

# macOS dev helper
./tool/run_dev.sh

# Hoặc truyền dart_defines.json
flutter run -d macos --dart-define-from-file=dart_defines.json

# Xóa dữ liệu TDLib & index cục bộ khi cần reset thủ công
./tool/reset_td_data.sh
```

### Chạy Kiểm Thử & Phân Tích Tĩnh

```bash
# Kiểm tra lint & static analysis
flutter analyze

# Chạy toàn bộ unit & widget test
flutter test

# Smoke test TDLib (cần dart_defines.json hoặc --dart-define=TG_API_ID=...)
dart run tool/macos_smoke.dart --dart-define-from-file=dart_defines.json
```

### Đóng Gói Ứng Dụng (Build & Release)

```bash
# Android
flutter build apk --release        # hoặc: flutter build appbundle --release

# iOS
flutter build ios --release        # hoặc: flutter build ipa --release

# macOS (TDLib + entitlements được áp tự động qua Xcode build phase)
flutter build macos --release

# Nếu cần bundle & ký tay sau khi build macOS:
./tool/bundle_tdlib.sh build/macos/Build/Products/Release/televault.app/Contents/Frameworks
codesign --force --deep -s - \
  --entitlements macos/Runner/Release.entitlements \
  build/macos/Build/Products/Release/televault.app

# Windows / Linux
flutter build windows --release
flutter build linux --release
```

#### Ký Bản Phát Hành Android (Bắt buộc để cập nhật đè không mất dữ liệu)

Android chỉ cho phép **cập nhật đè (in-place update)** khi APK mới được ký bằng **cùng một chứng chỉ (keystore)** với bản đang cài trên máy. Nếu dùng `debug keystore` ngẫu nhiên trên CI, người dùng sẽ gặp lỗi `INSTALL_FAILED_UPDATE_INCOMPATIBLE` và buộc phải gỡ app cài lại.

Vì vậy workflow `.github/workflows/build-release.yml` **bắt buộc phải có release keystore khi build tag `v*`** và sẽ tự kiểm tra tính hợp lệ của keystore bằng `keytool -list` trước khi build (các lần chạy thử thủ công `workflow_dispatch` không gắn tag vẫn cho phép fallback về debug key).

1. **Tạo keystore cố định** (giữ file `.jks` an toàn, **không** commit vào Git):

```bash
keytool -genkey -v -keystore ~/televault-release.jks \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -alias televault
```

2. **Encode base64** để cấu hình GitHub Actions:

```bash
# macOS
base64 -i ~/televault-release.jks | pbcopy

# Linux
base64 -w 0 ~/televault-release.jks
```

3. **Thêm GitHub Secrets** tại `Settings → Secrets and variables → Actions`:

| Secret | Giá trị |
| :--- | :--- |
| `ANDROID_KEYSTORE_BASE64` | Chuỗi base64 của file `.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | Mật khẩu keystore |
| `ANDROID_KEY_ALIAS` | Alias của key (ví dụ: `televault`) |
| `ANDROID_KEY_PASSWORD` | Mật khẩu key *(tùy chọn; mặc định dùng giống `ANDROID_KEYSTORE_PASSWORD`)* |

4. **Ký release khi build local** (tùy chọn): tạo file `android/key.properties` (đã có trong `.gitignore`):

```properties
storeFile=/duong/dan/den/televault-release.jks
storePassword=YOUR_STORE_PASSWORD
keyAlias=televault
keyPassword=YOUR_KEY_PASSWORD
```

> **Lưu ý:** Khi chuyển lần đầu từ bản cũ ký bằng debug key sang bản ký bằng release keystore cố định, bạn cần gỡ app cũ và cài lại **một lần duy nhất**. Từ các bản phát hành tiếp theo trở đi, Android sẽ cập nhật đè trực tiếp mà không mất dữ liệu.

### Tạo Lại Icon Đa Nền Tảng

```bash
python3 tool/generate_icons.py
```

---

## 📂 Cấu Trúc Thư Mục Dự Án

```text
├── android/                # Cấu hình Android, Adaptive Icon & quy tắc backup/D2D
├── assets/
│   └── icon/               # Biểu tượng gốc đồng bộ với TeleVault Desktop (icon.png, icon.svg)
├── docs/                   # Tài liệu thiết kế và kế hoạch triển khai (specs & plans)
├── ios/                    # Cấu hình iOS & bộ AppIcon RGB (không alpha)
├── lib/
│   ├── locale/             # Từ điển đa ngôn ngữ đối xứng (vi / en)
│   ├── models/             # Mô hình dữ liệu (vaultEntry, vaultTree, captionCodec...)
│   ├── providers/          # State management (Session, Vault, SharedVault, DriveUi, Settings)
│   ├── screens/            # Các màn hình chính (Home, Browser, SharedVault, Transfers, Preview, Settings...)
│   ├── services/           # IndexDB, VaultService, TransferService, AccountManager, AppSecureStorage...
│   │   └── telegram/       # TDLib FFI client, AuthService, ChannelService, TdDbKeyStore
│   ├── settings/           # Cấu hình & tuỳ chọn ứng dụng
│   ├── theme/              # Hệ thống 13 bảng màu Light/Dark/OLED
│   ├── utils/              # Các helper thuần (entryName, folderTags, searchText, trash...)
│   ├── widgets/            # Component dùng chung (DriveBreadcrumb, VaultBreadcrumbBar, VaultMenuSheet...)
│   ├── app_bootstrap.dart  # Khởi tạo TDLib, SQLite & cơ chế tự khôi phục khóa mã hóa
│   └── main.dart           # Điểm khởi động chính của ứng dụng Flutter
├── macos/                  # Cấu hình macOS, entitlements & AppIcon RGBA
├── test/                   # Unit test & widget test toàn dự án
├── tool/                   # Script build/fetch TDLib, generate_icons.py, run_dev, reset_td_data & smoke test
└── windows/                # Cấu hình Windows & app_icon.ico
```

---

## 🤝 Đóng Góp Phát Triển

Mọi đóng góp, báo cáo lỗi (issue) và pull request đều được hoan nghênh!
1. Fork dự án về tài khoản của bạn.
2. Tạo nhánh tính năng mới (`git checkout -b feature/TinhNangMoi`).
3. Commit thay đổi (`git commit -m 'feat: them TinhNangMoi'`).
4. Đẩy lên nhánh của bạn (`git push origin feature/TinhNangMoi`).
5. Tạo Pull Request trên GitHub.

---

## 💬 Hỗ Trợ & Liên Hệ

TeleVault Mobile được phát triển và bảo trì bởi admin của **Sưu tầm Ebook truyện tranh**.
* **Email**: suutamebooktruyentranh@gmail.com
* **Telegram (Admin)**: [@alexdandan](https://t.me/alexdandan)
* **Telegram Channel**: [Sưu tầm Ebook truyện tranh](https://t.me/suutamebooktruyentranh)

---

## 📜 Giấy Phép & Tuyên Bố Miễn Trừ Trách Nhiệm

* Dự án được phát hành dưới giấy phép nguồn mở **[MIT License](LICENSE)**.
* **Tuyên bố**: Phần mềm được xây dựng phục vụ mục đích lưu trữ cá nhân và sao lưu dữ liệu hợp pháp. Vui lòng tuân thủ điều khoản dịch vụ của Telegram và tôn trọng bản quyền nội dung số.
