# Mobile UI Uniformity Implementation Plan

> **For Antigravity:** REQUIRED WORKFLOW: Use `.agent/workflows/execute-plan.md` to execute this plan in single-flow mode.

**Goal:** Transform `televault-mobile` UI to achieve visual and functional uniformity with `televault-desktop` (Google Drive theme palette, rich color-coded file icons, adaptive bottom navigation bar on mobile, BrowseScope mode selector, and floating multi-selection bar).

**Architecture:** 
Update Flutter Material 3 theme tokens to match desktop Google Drive blue and OLED dark palette. Build an adaptive navigation shell that switches between `BottomNavigationBar` (mobile) and `Sidebar` (tablet/desktop). Introduce a modular `DriveFileIcon` widget matching desktop mime-type colors, and implement `BrowseScope` filtering in UI providers.

**Tech Stack:** Flutter 3, Material 3, Provider, Google Fonts (Inter).

---

### Task 1: Google Drive Theme & Palette Overhaul
**Files:**
- Modify: `lib/theme/crawler_theme.dart`
- Modify: `lib/main.dart`
- Test: `test/theme_test.dart`

**Step 1: Write test for theme color scheme**
Verify that `CrawlerTheme.light()` uses `0xFF1A73E8` as primary and `CrawlerTheme.dark()` uses `0xFF8AB4F8` as primary, matching desktop tokens.

**Step 2: Update `crawler_theme.dart`**
Replace purple `0xFF5A3799` with Google Blue `0xFF1A73E8` (Light) and `0xFF8AB4F8` (Dark), container `#F0F4F9` / `#2D2E30`, and background `#F8F9FA` / `#131313`.

**Step 3: Run test**
Run: `flutter test test/theme_test.dart`
Expected: PASS.

---

### Task 2: Rich Color-Coded File & Folder Icons Component
**Files:**
- Create: `lib/widgets/drive_file_icon.dart`
- Modify: `lib/widgets/entry_tile.dart`
- Modify: `lib/widgets/vault_browser_views.dart`
- Test: `test/drive_file_icon_test.dart`

**Step 1: Write tests for file extension to color & icon mapping**
PDF -> Red document, Images -> Orange image, Videos -> Purple film, Audios -> Amber music, Zip/Archive -> Yellow box, Folder -> Drive blue or tag color.

**Step 2: Implement `DriveFileIcon`**
Create clean widget with background container and crisp icon matching desktop `DriveIcons.jsx`.

**Step 3: Run test**
Run: `flutter test test/drive_file_icon_test.dart`
Expected: PASS.

---

### Task 3: Adaptive Navigation Shell (Bottom Navigation Bar & Responsive Shell)
**Files:**
- Modify: `lib/screens/home_shell.dart`
- Modify: `lib/widgets/drive_sidebar.dart`
- Test: `test/home_shell_test.dart`

**Step 1: Implement responsive check in `home_shell.dart`**
When `MediaQuery.sizeOf(context).width < 600`, display Material 3 `NavigationBar` at bottom with 5 tabs (Vault, Shared, Tags, Trash, Settings). When `>= 600`, show permanent left Sidebar.

**Step 2: Verify tab switching between sections**
Test navigation triggers section changes in `DriveUiProvider`.

---

### Task 4: BrowseScope Parity (Folders, Stories, Flat Files)
**Files:**
- Create: `lib/widgets/browse_scope_bar.dart`
- Modify: `lib/providers/drive_ui_provider.dart`
- Modify: `lib/screens/browser_screen.dart`
- Test: `test/browse_scope_test.dart`

**Step 1: Add `BrowseScope` enum and state in `DriveUiProvider`**
`enum BrowseScope { folders, stories, files }` with toggle methods.

**Step 2: Implement `BrowseScopeBar` widget**
Segmented chips / filter pills allowing instant toggle between folder tree, comic/story collections, and single files.

**Step 3: Run test**
Run: `flutter test test/browse_scope_test.dart`
Expected: PASS.

---

### Task 5: Floating Multi-Selection Action Bar
**Files:**
- Modify: `lib/screens/browser_screen.dart`
- Modify: `lib/widgets/vault_browser_views.dart`

**Step 1: Replace inline selection bar with Floating Pill**
Render floating dark pill bar at bottom when `selectedMessageIds.isNotEmpty` displaying count and action buttons (Download, Tags, Move, Trash/Delete, Deselect).

---

### Task 6: Full Verification & Integration Test
**Step 1: Run `flutter analyze`**
Ensure 0 errors, 0 warnings.

**Step 2: Run `flutter test`**
Ensure all unit and widget tests pass.
