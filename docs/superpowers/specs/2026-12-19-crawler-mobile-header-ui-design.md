# Crawler Mobile 2-Tier Borderless Header & Scoped Search — Design Spec

## Problem Statement
TeleVault Mobile currently stacks a single-row `DriveTopBar` (`[≡] [Search] [Transfers]` + divider) above a second tab sub-header (`BrowserScreen` breadcrumb + scope dropdown + sync + view toggle, or `AppSectionHeader` + divider), followed by a sort bar + divider. This creates 3 stacked bars with repeated dividers and visual clutter compared to Crawler Mobile's clean 2-tier borderless header (`[≡] [Pill Selector ⌄] [Utility Actions]` on Row 1, full-width rounded search capsule with inline trailing scope pill on Row 2).

## Approaches Considered
1. **Option 1 — Unified 2-Tier Borderless `DriveTopBar` (Selected)**
   - **Row 1 (52px borderless AppBar)**: Menu button (`≡`) + Rounded Pill (`BrowseScopeDropdown` on My Vault when not in Trash and not actively searching; contextual section pill on Trash / Shared with me / Tags / Transfers / Settings / active search) + Utility Actions (Sync/Rescan via `showVaultRescanDialog`, Transfers button with circular badge, Grid/List view toggle, and contextual actions such as Shared Vault scan or Clear finished transfers).
   - **Row 2 (Borderless Search Capsule)**: Full-width rounded pill (`borderRadius: 24`, `surfaceContainerLow`, borderless unfocused / `1.5px` primary focused) with inline trailing **Search Scope Pill** (`[⌖ Thư mục này]` ↔ `[🌐 Toàn kho]`, or `[⌖ Thùng rác]` when inside Trash). Shown on browsing tabs (`vault`, `sharedVaults`, `tags`, or while searching) and hidden on utility tabs (`transfers`, `settings`). Inline scope pill is shown only when on `DriveSection.vault` in `BrowseScope.folders`.
   - **Subfolder Breadcrumb**: Shown in `BrowserScreen` only when `vp.scope == BrowseScope.folders && vp.currentFolder != '/'` (subfolders & Trash), eliminating duplicate headers at root `/` and in flat views (`stories`/`files`). `PopScope` back handling mirrors this guard.
   - **Embedded tabs**: `TagsScreen`, `SharedVaultScreen`, `TransfersScreen`, `SettingsScreen` accept `showHeader: false` when hosted inside `HomeShell` (default `true` for standalone usage/tests) so section titles are never duplicated.
2. **Option 2 — Move Vault/Account Switcher to Row 1 and BrowseScope inside Search Bar**
   - Rejected: mixes navigation with search filtering and forces users to open the search bar area to switch between Folders/Stories/Files views.
3. **Option 3 — Keep `DriveTopBar` Search-Only and Redesign Only `BrowserScreen`**
   - Rejected: leaves the search bar above the scope selector and keeps the duplicated 3-bar header stack.

## Key Design Decisions & Invariants
- **Visual Parity with Crawler Mobile**:
  - `BrowseScopeDropdown` adopts the `HomeSourceChipButton` pill silhouette (`BorderRadius.circular(20)` including `PopupMenuButton.borderRadius`, `surfaceContainerLow` default / Soft Primary tint when non-default scope active, 16px leading icon, `13.5px w700` label, `17px` primary down chevron, responsive narrow padding safe at 320px with `1.2x` text scale).
  - `DriveTopBar` Transfers icon uses Crawler Mobile's `HomeHeaderUtilityActions` pattern: always accessible when `onTransfersPressed != null`, with a crisp circular badge (`border: Border.all(color: cs.surface, width: 1.5)`, `TextScaler.noScaling`, `ExcludeSemantics`) showing active count in `cs.primary` or failed-only count in `cs.error`, capped at `99+`, and surfaced in button tooltip/semantics.
  - `AppSearchCapsule` uses `BorderRadius.circular(24)`, borderless when unfocused, `1.5px` primary border when focused, and renders the inline trailing `vault_search_scope_pill` (`BorderRadius.circular(18)`, `minHeight: 36`, Soft Primary tint when scoped to `currentFolder`, `surfaceContainerHighest` when `allVault`, clean single-announcement semantics).
- **Scoped Search Engine (`IndexDb.search` + `DriveUiProvider` + `SearchResultsBody`)**:
  - `enum VaultSearchScope { allVault, currentFolder }` in `DriveUiProvider` (default `allVault`; resets to `allVault` automatically when switching away from `DriveSection.vault`).
  - `IndexDb.normalizeFolderPrefix` normalizes whitespace, duplicate slashes, and leading/trailing `'/'`. `IndexDb.search` early-returns `[]` when query and tags are empty, and supports `folderPrefix`, `directChildrenOnly`, and `includeTrash`:
    - `allVault`: searches all non-trash files in the vault.
    - `currentFolder` at root `'/'`: searches direct root files (`entry.parent == '/'`, excluding trash).
    - `currentFolder` inside a subfolder `/A/B/`: searches recursively under `/A/B/` (never colliding with `/A/B2/`).
    - `currentFolder` inside Trash `kTrashFolder`: searches files inside Trash (`includeTrash: true`).
  - `SearchResultsBody` reacts to `query`, `searchScope`, `currentFolder`, and `viewMode`, using text-scaled `SliverGridDelegateWithMaxCrossAxisExtent` (`mainAxisExtent`) in Grid mode to match `BrowserScreen` and prevent overflow at elevated text scales.
- **Race-Free Rescan Dialog & Standalone Safety**:
  - `showVaultRescanDialog` tracks `closeRequested`/`popped` so microtask completion or immediate error before the first dialog frame never strands an undismissible `AlertDialog`.
  - `DriveTopBar` reads `VaultProvider?`, `SharedVaultProvider?`, and `SessionProvider?` defensively and seeds/unfocuses its search controller safely.
- **i18n**: Synchronized `vi` and `en` keys (`search_scope_all`, `search_scope_all_tooltip`, `search_scope_folder`, `search_scope_folder_tooltip`, `search_scope_trash`, `search_scope_trash_tooltip`) in `lib/locale/app_strings.dart`.
