# Thiết kế Nâng cấp Giao diện Đồng nhất TeleVault Mobile với Desktop

**Ngày tạo:** 2026-10-14  
**Trạng thái:** Đã phê duyệt (Approved)  
**Tài liệu tham chiếu:** `televault-desktop` (v0.3.0), Material Design 3

---

## 1. Mục tiêu & Định hướng
Nâng cấp toàn diện trải nghiệm giao diện người dùng (UI/UX) của `televault-mobile` để đạt được sự đồng nhất cao cấp với `televault-desktop`, đồng thời tối ưu hóa công thái học cảm ứng cho màn hình thiết bị di động.

---

## 2. Hệ Thống Màu & Token Giao Diện (Design System & Tokens)

Thay thế hoàn toàn bảng màu tím cũ (`0xFF5A3799`) bằng bảng màu chuẩn Google Drive / TeleVault Desktop:

### 2.1. Light Mode
* **Brand Primary:** `#1A73E8` (Google Drive Blue)
* **Primary Container:** `#D3E3FD` (Huy hiệu & Selection background)
* **Background:** `#F8F9FA`
* **Surface (App Bar, Dialogs):** `#FFFFFF`
* **Container / Card (Grid Items):** `#F0F4F9`
* **Container Hover / Active:** `#E9EEF6`
* **Text Primary:** `#202124`
* **Text Secondary:** `#5F6368`
* **Outline / Divider:** `#DADCE0`
* **Danger:** `#D93025`

### 2.2. Dark Mode
* **Brand Primary:** `#8AB4F8` (Soft Accent Blue)
* **Primary Container:** `#394457` (Huy hiệu & Selection background)
* **Background:** `#131313` (Sâu, tiết kiệm pin OLED)
* **Surface:** `#1E1F20`
* **Container / Card:** `#2D2E30`
* **Container Hover / Active:** `#35363A`
* **Text Primary:** `#E3E3E3`
* **Text Secondary:** `#9AA0A6`
* **Outline / Divider:** `#3C4043`
* **Danger:** `#F28B82`

---

## 3. Kiến Trúc Điều Hướng & Bố Cục Thích Ứng (Adaptive Layout)

### 3.1. Compact Form Factor (`width < 600dp` - Điện thoại)
* **Bottom Navigation Bar (5 tabs):**
  1. `Kho của tôi` (`nav_vault`) — Icon `folder_outlined` / `folder`
  2. `Chia sẻ với tôi` (`nav_shared_vaults`) — Icon `people_outline` / `people`
  3. `Thẻ` (`nav_tags`) — Icon `label_outline` / `label`
  4. `Thùng Rác` (`nav_trash`) — Icon `delete_outline` / `delete`
  5. `Cài đặt` (`nav_settings`) — Icon `settings_outlined` / `settings`
* **Top Search Header:**
  * Thanh tìm kiếm pill bo tròn mềm mại, tự động hiển thị nút xóa text khi đang tìm kiếm.
  * Nút mở Trạng thái truyền tải (Transfer Indicator Ring) và Profile avatar.

### 3.2. Expanded Form Factor (`width >= 600dp` - Tablet & Desktop runner)
* Tự động chuyển Bottom Navigation Bar thành **Persistent Sidebar** hoặc **Navigation Rail** bên trái tương tự bản Desktop.

---

## 4. Hệ Thống Duyệt Nâng Cao (BrowseScope Parity)

Bổ sung thanh chuyển đổi phạm vi duyệt linh hoạt (`BrowseScope`):
1. **Theo Thư mục (By Folder):** Duyệt theo cây phân cấp thư mục chuẩn kèm Breadcrumb tương tác (click nhảy cấp).
2. **Theo Bộ truyện (By Story/Series):** Tự động phát hiện và gom nhóm các thư mục chứa tệp truyện tranh, hiển thị tổng dung lượng và số tập.
3. **Tệp lẻ (Flat Files):** Danh sách phẳng toàn bộ file để sắp xếp nhanh theo dung lượng lớn nhất hoặc ngày mới nhất.

---

## 5. Hệ Thống Icon Nhận Diện Tệp Tin (File Type Visual Badges)

Đồng bộ với `DriveIcons.jsx` của Desktop:
* **Thư mục:** Folder icon xanh Google Drive `#1A73E8` / `#8AB4F8` (hoặc màu thẻ tùy chỉnh nếu gắn nhãn).
* **PDF / Sách:** Biểu tượng tài liệu nền đỏ `#EA4335`.
* **Hình ảnh (JPG, PNG, GIF, WEBP):** Biểu tượng ảnh nền cam/san hô `#FA7B17`.
* **Video (MP4, MKV, MOV, AVI):** Biểu tượng cuộn phim nền tím `#A142F4`.
* **Âm thanh (MP3, WAV, FLAC, M4A):** Biểu tượng nốt nhạc nền vàng `#FBBC04`.
* **Nén (ZIP, RAR, 7Z, TAR, GZ):** Biểu tượng hộp lưu trữ nền hổ phách `#F29900`.
* **Văn bản / Mã nguồn (TXT, MD, JSON, JS, DART):** Biểu tượng code/doc nền xanh ngọc `#24C1E0`.

---

## 6. Thanh Tác Vụ Chọn Nhiều (Multi-Selection Floating Pill)

Khi người dùng nhấn giữ để chọn một hoặc nhiều mục:
* Thanh công cụ dạng viên thuốc nổi (`Floating Action Bar`) xuất hiện ở đáy:
  * Đếm số lượng tệp đã chọn.
  * Các nút thao tác: Tải về, Gán nhãn thẻ, Di chuyển, Xóa/Bỏ vào thùng rác, Bỏ chọn tất cả.
