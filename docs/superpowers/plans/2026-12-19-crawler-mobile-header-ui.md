# Crawler Mobile 2-Tier Borderless Header & Scoped Search — Implementation Plan

## Spec
- [2026-12-19-crawler-mobile-header-ui-design.md](file:///Users/admin/Documents/Projects/televault-mobile/docs/superpowers/specs/2026-12-19-crawler-mobile-header-ui-design.md)

## Tasks
- [x] **Step 1 (RED)**: Add unit & widget tests for `IndexDb.search` scoped filtering (`folderPrefix`, `directChildrenOnly`, `includeTrash`), `DriveUiProvider.searchScope` toggling, and Crawler Mobile 2-tier `DriveTopBar` layout (Row-1 pill selector + utility actions with Transfers badge + Row-2 search capsule with inline `vault_search_scope_pill`, hidden search bar on Settings/Transfers, breadcrumb visibility only in subfolders/Trash, zero overflow at `320x640` with `1.2x` text scale). Confirm RED.
- [x] **Step 2 (GREEN — State & Search Engine)**: Add `VaultSearchScope` to `lib/providers/drive_ui_provider.dart`, scoped search options to `IndexDb.search` in `lib/services/index_db.dart`, and VI/EN keys to `lib/locale/app_strings.dart`.
- [x] **Step 3 (GREEN — Crawler Mobile 2-Tier Header & Screens)**:
  - Restyle `AppSearchCapsule` in `lib/widgets/app_ui_components.dart` (borderless 24px pill unfocused, 1.5px primary border focused, snug trailing pill padding).
  - Restyle `BrowseScopeDropdown` in `lib/widgets/browse_scope_dropdown.dart` to match Crawler Mobile's `HomeSourceChipButton` 20px pill silhouette.
  - Extract shared `showVaultRescanDialog` helper and upgrade `DriveTopBar` (`lib/widgets/drive_top_bar.dart`) into the unified 2-tier borderless header (Row 1: Menu + Contextual Pill + Utility Actions; Row 2: Search Capsule + inline `vault_search_scope_pill`).
  - Update `SearchResultsBody` (`lib/widgets/search_results_body.dart`) for scoped search + List/Grid view support.
  - Simplify `BrowserScreen`, `SharedVaultScreen`, `TagsScreen`, `TransfersScreen`, `SettingsScreen`, and `HomeShell` to eliminate redundant sub-headers and dividers while keeping standalone mode intact.
- [x] **Step 4**: Update impacted existing widget tests (`test/ui/tab_ui_consistency_test.dart`, `test/ui_improvements_test.dart`) and run baseline `flutter analyze && flutter test`.
- [x] **Step 5**: Dispatch `research` subagent (`Senior Flutter UI Reviewer`) for structured code review of the full diff against spec, `ui-style.md`, and mobile/desktop edge cases.
- [x] **Step 6**: Fix all Critical (C1–C2), Important (I1–I5), and Minor (M1–M6) review findings, add all 9 regression test cases, mark plan tasks `[x]`, and run final chained verification (`flutter analyze && flutter test && flutter build apk --debug && flutter build macos --debug && git status -sb`).
