# TeleVault Mobile Release Notes

Tạo file `docs/releases/vX.Y.Z.md` trước khi gắn tag phát hành để `scripts/extract-release-notes.js` tự động đưa nội dung changelog vào GitHub Release (và `AppChangelogParser` trong ứng dụng hiển thị các badge màu tương ứng).

## Mẫu nội dung (`docs/releases/v1.1.0.md`)

```markdown
## 🚀 Chi Tiết Bản Phát Hành

- [Mới] Mô tả tính năng mới
- [Cải tiến] Mô tả cải tiến hiệu năng / UX
- [Sửa lỗi] Mô tả lỗi đã khắc phục

---

## 📝 Quy Trình Phát Hành

1. Cập nhật `version: X.Y.Z+BUILD` trong `pubspec.yaml`
2. Tạo `docs/releases/vX.Y.Z.md`
3. Chạy `flutter analyze && flutter test`
4. Commit thay đổi và đẩy tag:
   ```bash
   git tag vX.Y.Z
   git push origin master --tags
   ```
```

## GitHub Secrets & Variables (Tùy chọn)

- `RELEASE_REPO` (Repository Variable): ghi đè repo chứa GitHub Releases nếu muốn tách riêng repo phát hành công khai (mặc định dùng chính repo hiện tại).
- `RELEASE_TOKEN` (Repository Secret): PAT có quyền `contents: write` khi phát hành sang repo khác.
- `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` (Secrets): ký bản Android Release APK qua biến môi trường (nếu cung cấp thiếu một phần, workflow sẽ báo lỗi ngay để tránh phát hành nhầm bản debug).
- `TDLIB_ANDROID_ARCHIVE_URL` (Variable): ghi đè URL tải `jniLibs.tar.gz` nếu cần đổi phiên bản TDLib Android.
- `TDLIB_ANDROID_SHA256` (Variable): mã băm SHA-256 tùy chọn để xác thực archive TDLib Android trước khi giải nén.
- `ENABLE_IOS_RELEASE_BUILD` (Variable): mặc định tắt (`false`) cho tới khi TDLib `.xcframework` được liên kết vào `ios/Runner.xcodeproj`; đặt `true` sau khi hoàn tất liên kết TDLib cho iOS để bật build unsigned IPA.
