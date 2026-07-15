# Design Spec: Crawler Mobile–Inspired UI Overhaul (`televault-mobile`)

**Date:** 2026-12-18  
**Reference Codebase:** `/Users/admin/Documents/Projects/crawler_mobile`  
**Target Codebase:** `/Users/admin/Documents/Projects/televault-mobile`

---

## 1. Goal & Motivation

Elevate `televault-mobile` from a basic desktop-transplanted Material wireframe into a cohesive, mobile-ergonomic, adaptive Flutter Material 3 application inspired directly by `crawler_mobile`, while adhering strictly to 3-tier Primary visual hierarchy (`ui-style.md`) and preserving 100% backward compatibility with the existing 228 automated tests.

## 2. Approaches Evaluated

1. **Approach 1 — Theme-only Reskin:** Swap colors, radii, and segmented buttons while keeping existing layouts intact.  
   *Trade-off:* Leaves mobile row crowding, overflowing selection bars in search, bare lists, and missing menu/palette/filter ergonomics unresolved.
2. **Approach 2 — Full Crawler-Mobile Design System & Adaptive Mobile-First UI Overhaul (Selected):** Extract and adapt `crawler_mobile`'s token system, 12 curated color presets (plus Google Drive Blue `'drive'` default), shared UI primitives, frosted compact navigation chrome, slide-in Quick Settings & Navigation sheet, adaptive `< 600dp` vs `>= 600dp` list/sort ergonomics, unified Settings cards, Transfers filtering, Search `FloatingSelectionBar`, and polished Auth/Setup/Boot cards without rewriting state providers.  
   *Trade-off:* High visual & ergonomic fidelity on phone, tablet, and desktop with clean component reuse and zero unnecessary provider churn.
3. **Approach 3 — Full `LazyIndexedStack` + Multi-Header Controller Rewrite:** Mirror `crawler_mobile`'s 5 shell header controllers.  
   *Trade-off:* Unnecessary structural churn that breaks existing `HomeShell` / `DriveTopBar` / `BrowserScreen` widget compositions and test contracts without user-facing gain.

## 3. Architecture & UI Contract

### 3.1 Multi-Preset Material 3 Expressive Theme (`lib/theme/theme_preset_ids.dart`, `lib/theme/crawler_theme.dart`)
- Preserve exact static `CrawlerTheme.lightColorScheme` and `CrawlerTheme.darkColorScheme` constants for `'drive'` (default preset).
- Add all 12 curated `crawler_mobile` 2026–2027 palettes (`violet`, `matcha`, `terracotta`, `bioluminescent`, `amber`, `rosewood`, `sepia`, `nord`, `emerald`, `sunset`, `cyberpunk`, `oled`) with light & dark `ColorScheme` tokens and 3-swatch previews.
- Persist selected preset ID in `IndexDb` (`kv` key `'theme_preset'`) and `AppSettingsProvider.themePreset`, wired to `MaterialApp.theme` and `MaterialApp.darkTheme` in `lib/main.dart`.
- Safe font helper `_buildTextTheme` skipping Google Fonts network requests inside `flutter_test` environments.

### 3.2 Shared `crawler_mobile`-Inspired Component Library (`lib/widgets/`)
- `app_breakpoints.dart`: `AppWindowClass` (`compact < 600`, `medium < 840`, `expanded >= 840`), responsive `pagePadding`, and `contentMaxWidth`.
- `app_ui_components.dart`: `AppUiTokens`, `AppIconBadge` (implemented with `DecoratedBox` + `SizedBox` so inner `Container` queries remain clean), `AppSurfaceCard`, `AppEmptyState`, `AppStatusBadge`, `AppCapsulePill`, `AppSearchCapsule` (`18px` rounded borderless search capsule with focus border), and `showAppOptionsSheet` (capped at `2/3` viewport height, `maxWidth: 640`, drag handle, unfocuses keyboard before opening).
- `app_skeleton.dart`: `AppSkeletonPulse`, `AppSkeletonBox`, `AppListSkeleton` (mounted only during active loading).
- `theme_card_picker.dart`: Responsive 2-column (`< 600dp`) / 3-column (`>= 600dp`) preset card grid showing 3 live swatches anchored to each preset's surface tone, active checkmark badge, localized title, and description.
- `vault_menu_sheet.dart`: `crawler_mobile`-style slide-from-left modal panel for compact screens with brand header, Quick Settings card (Language + Light/Dark toggle), 3-column navigation grid with active Soft Primary highlight & live transfer badge, and `AccountFooter`.

### 3.3 Screen & Adaptive Layout Upgrades
- **`HomeShell` & Chrome:** Frosted translucent `BackdropFilter` compact `NavigationBar`, `PopScope` priority unwind (clear selection -> clear search -> step up nested folder/shared vault), `AppSearchCapsule` + compact menu button (`Icons.menu_rounded`) in `DriveTopBar` (preserving `Icons.menu` on medium width), Tier-2 Soft Primary pills in `DriveSidebar`, and `showAppOptionsSheet` for `+ New` and `AccountFooter` switcher.
- **`VaultBrowserViews` & `BrowserScreen`:** Adaptive rows (`< 600dp` 2-line mobile rows with leading `38×38` `DecoratedBox` badge & concise metadata line; `>= 600dp` multi-column table preserving outer bottom-border `Container` & 2-line title), `VaultCompactSortBar` (`< 600dp`) opening `showAppOptionsSheet`, `16px` hairline-bordered grid cards, `AppEmptyState`, and `88px` bottom scroll clearance for FAB/SelectionBar.
- **`SettingsScreen`:** 3 grouped `AppSurfaceCard` sections (Appearance with segmented Language/Theme & expandable inline `ThemeCardPicker` collapsed by default so Storage controls stay visible on initial open; Storage & Transfers with `showAppOptionsSheet` pickers & Save-As Choose/Clear; Account with active account switcher & confirmation sign-out).
- **`SharedVaultScreen`, `TagsScreen`, `TransfersScreen`, `SearchResultsBody`:** Hairline cards, `AppListSkeleton`, `AppEmptyState`, read-only shared vault menu preservation, `TransfersScreen` filter pills + Clear finished SnackBar feedback, and `SearchResultsBody` upgraded from overflowing horizontal bar to `FloatingSelectionBar` overlay.
- **`AuthScreen`, `TelegramApiSetupScreen`, `main.dart`:** Centered `AppSurfaceCard` auth/setup/boot panels with quick Language/Theme strip and single `TextField` / `FilledButton` parity in `AuthScreen`.

### 3.4 Localization Parity
- All preset names/descriptions and new UI labels added cleanly in both `viStrings()` and `enStrings()` inside `lib/locale/app_strings.dart`, enforced by `test/app_strings_test.dart`.
