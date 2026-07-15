# Implementation Plan: Crawler Mobile–Inspired UI Overhaul (`televault-mobile`)

**Spec:** [2026-12-18-crawler-mobile-ui-overhaul-design.md](../specs/2026-12-18-crawler-mobile-ui-overhaul-design.md)

## Tasks

- [x] **Task 1: Multi-Preset Material 3 Expressive Theme System & Persistence (TDD)**
  - Create `lib/theme/theme_preset_ids.dart` (`drive` default + 12 `crawler_mobile` presets, `normalizeThemePresetId`)
  - Upgrade `lib/theme/crawler_theme.dart` preserving `lightColorScheme`/`darkColorScheme` while adding all 13 `ThemePresetDescriptor` entries, test-safe `_buildTextTheme`, and `crawler_mobile`-inspired Material 3 component themes
  - Add `getThemePreset` / `setThemePreset` in `lib/services/index_db.dart` and `themePreset` state in `lib/providers/app_settings_provider.dart`
  - Wire preset selection into `lib/main.dart`
  - Add all new `vi`/`en` keys in `lib/locale/app_strings.dart`
  - Extend `test/theme_test.dart` & `test/index_db_test.dart` and verify with `flutter test`

- [x] **Task 2: Shared `crawler_mobile`-Inspired UI Kit Components**
  - Create `lib/widgets/app_breakpoints.dart`
  - Create `lib/widgets/app_ui_components.dart` (`AppUiTokens`, `AppIconBadge`, `AppSurfaceCard`, `AppEmptyState`, `AppStatusBadge`, `AppCapsulePill`, `AppSearchCapsule`, `showAppOptionsSheet`)
  - Create `lib/widgets/app_skeleton.dart` (`AppSkeletonPulse`, `AppSkeletonBox`, `AppListSkeleton`)
  - Create `lib/widgets/theme_card_picker.dart` (`ThemeCardPicker`)
  - Create `lib/widgets/vault_menu_sheet.dart` (`showVaultMenuSheet`)

- [x] **Task 3: Adaptive HomeShell, Frosted Bottom Bar, Search Capsule & Sidebar**
  - Upgrade `lib/widgets/drive_top_bar.dart` (`AppSearchCapsule`, compact menu trigger, medium `Icons.menu` preservation)
  - Upgrade `lib/widgets/account_footer.dart` (`showAppOptionsSheet` account switcher, card styling)
  - Upgrade `lib/widgets/drive_sidebar.dart` (branded `AppIconBadge`, Tier-2 Soft Primary `_NavTile`)
  - Upgrade `lib/screens/home_shell.dart` (`PopScope` back unwind, frosted `BackdropFilter` `NavigationBar`, `showVaultMenuSheet` hook, `showAppOptionsSheet` for `+ New`)

- [x] **Task 4: Browser, Breadcrumb, Scope Bar, Adaptive Mobile Rows/Cards & Selection Bar**
  - Upgrade `lib/widgets/drive_breadcrumb.dart` & `lib/widgets/browse_scope_bar.dart`
  - Upgrade `lib/widgets/vault_browser_views.dart` (`< 600dp` adaptive 2-line rows, `VaultCompactSortBar`, `16px` grid cards, preserving outer `Container` border & 2-line ellipsis contracts)
  - Upgrade `lib/widgets/floating_selection_bar.dart` (`SingleChildScrollView` horizontal safety, polished styling)
  - Upgrade `lib/screens/browser_screen.dart` (`AppEmptyState`, `VaultCompactSortBar` on `< 600dp`, responsive grid extent, bottom scroll padding)

- [x] **Task 5: Settings Screen Overhaul**
  - Rebuild `lib/screens/settings_screen.dart` with 3 `AppSurfaceCard` sections, Segmented Language & Display Mode controls, collapsible inline `ThemeCardPicker`, `showAppOptionsSheet` pickers for Concurrent Transfers & Cache Limit, clean Save-As Choose/Clear, and Account section

- [x] **Task 6: Shared Vaults, Tags, Transfers, Search & Auth/Setup/Boot Polish**
  - Upgrade `lib/screens/shared_vault_screen.dart`, `lib/screens/tags_screen.dart`, `lib/screens/transfers_screen.dart`, `lib/widgets/transfer_task_tile.dart`, `lib/widgets/upload_activity_panel.dart`, `lib/widgets/search_results_body.dart`, `lib/screens/auth_screen.dart`, `lib/screens/telegram_api_setup_screen.dart`, and `lib/main.dart`

- [x] **Task 7: Widget & Unit Regression Tests**
  - Add `test/crawler_ui_overhaul_test.dart` covering `ThemeCardPicker`, `SettingsScreen` preset/concurrency sheets, `HomeShell` compact menu + `PopScope`, `VaultFolderListRow`/`VaultFileListRow` 360px overflow & test contracts, `TransfersScreen` filter + clear finished, and `SearchResultsBody` 360px selection bar

- [x] **Task 8: Structured Code Review, Auto-Fix & Final Verification**
  - Run `requesting-code-review` via subagent over the full diff
  - Fix all Critical/Important issues + add regression tests
  - Run chained `flutter analyze && flutter test && git status -sb` verification
