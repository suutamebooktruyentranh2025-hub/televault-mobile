# TeleVault Mobile — Full-Stack Hardening & Mobile UX Completeness Plan

**Design Spec:** [2026-12-18-full-project-hardening-and-mobile-ux-design.md](../specs/2026-12-18-full-project-hardening-and-mobile-ux-design.md)  
**Date:** 2026-12-18

---

## Ordered TDD Tasks

- [x] **Task 1: Core Utilities & Path Safety**
  - RED/GREEN `uniqueVaultPath` folder collision fixes in `lib/utils/trash.dart` (`test/trash_test.dart`)
  - RED/GREEN `validateVaultEntryName` and `sanitizeRelativeExportPath` in `lib/utils/entry_name.dart` (`test/entry_name_test.dart`)
  - Hoist `RegExp` in `lib/utils/search_text.dart`

- [x] **Task 2: Vault Tree, Stories & Provider**
  - RED/GREEN `computeSubfolderStats` parity, `O(N + F log F)` `sortFolderListing`, `listStoryFolders` keyed by path, `sortStoryFolders` in `lib/models/vault_tree.dart` (`test/vault_tree_test.dart`)
  - Remove unused `epoch0` warning
  - Update `VaultProvider` (`sortedStories`, `openFolder` story lookup) (`test/browse_scope_test.dart`)

- [x] **Task 3: IndexDb Integrity & Settings Persistence**
  - RED/GREEN `upsert` cache-metadata preservation (`local_path`, `last_used`, `td_file_id`) in `lib/services/index_db.dart` (`test/index_db_test.dart`)
  - Fix `_parentFolder` off-by-one and `renameFolderTagsPath` LIKE-wildcard bug
  - Add `getMaxConcurrentTransfers` / `setMaxConcurrentTransfers`

- [x] **Task 4: TransferQueue, VaultService Multi-Part & File Export/Intake**
  - RED/GREEN per-task callbacks (`onStatusChange`, `onRetry`, `onResume`), `hasActiveTasks`, clean `removeTask`/`clearFinished`/`dispose` in `lib/services/transfer_service.dart` (`test/transfer_service_test.dart`)
  - RED/GREEN Caption v2 multi-part streaming download & SHA-256 verification, `deleteFolderPermanently` shard deletion, serialized `resolveConflictsNow`, staged file cleanup, unique task IDs in `lib/services/vault_service.dart` & `lib/services/file_intake.dart` (`test/vault_service_test.dart`)
  - RED/GREEN path traversal rejection in `lib/services/file_export.dart` (`test/file_export_test.dart`)

- [x] **Task 5: SharedVault Isolation & Provider Hardening**
  - RED/GREEN `vaultServiceFor` / `dbFor` on `lib/services/shared_vault_manager.dart` (`test/shared_vault_manager_test.dart`)
  - RED/GREEN re-entrancy fix, `_loadGeneration`, real `folderStats`, and `_error` state on `lib/providers/shared_vault_provider.dart` (`test/shared_vault_provider_test.dart`)

- [x] **Task 6: TDLib Client & Session Lifecycle Hardening**
  - Single `TdFfi.open()` in worker isolate + `TdClient.close()` in `lib/services/telegram/td_client.dart`
  - `_bootInitialized`, `_authSub`, `_teardownSession`, `signOutTelegram`, `signOutAll`, `dispose`, concurrency persistence load in `lib/providers/session_provider.dart`

- [x] **Task 7: Localization Parity (`app_strings.dart`)**
  - Add all new `vi`/`en` keys in `lib/locale/app_strings.dart`
  - Add `test/app_strings_test.dart` enforcing exact key set parity and non-empty values

- [x] **Task 8: Adaptive Mobile & Desktop UI Completeness**
  - `DriveSection.settings` in `lib/providers/drive_ui_provider.dart`
  - `SettingsScreen` (`showAppBar`, System theme, persisted transfer concurrency, Save-As Clear, `signOutTelegram`)
  - Safe stateful prompt dialogs (`tag_name_dialog.dart`, `browser_screen.dart`, `home_shell.dart`, `search_results_body.dart`), `AuthScreen.dispose`
  - Localization & enhancements in `DriveBreadcrumb`, `AccountFooter`, `DropUploadOverlay`, `PreviewScreen`, `VaultBrowserViews`, `TransferTaskTile`, `DriveTopBar`, `UploadActivityPanel`, `DriveSidebar`
  - Adaptive `HomeShell` (`NavigationBar` `< 600dp`, FAB, `TransfersScreen` route, `UploadActivityPanel` on `>= 600dp`, Shared Vault routing, subscription/wakelock cleanup)
  - `BrowserScreen` Stories fix (`sortedStories`), lazy `ListView.builder`, touch `onLongPress` multi-select, cancellable rescan dialog, name validation & error handling
  - `SharedVaultScreen` read-only menus, `(chatId, entry)` callbacks, real `folderStats`, error/retry banner
  - `TagsScreen` & `SearchResultsBody` error handling, lazy list, name validation
  - Widget tests for adaptive `HomeShell`, `SettingsScreen`, `BrowserScreen` stories, and `SharedVaultScreen` read-only behavior

- [x] **Task 9: Static Analysis Zero-Issues Cleanup, Structured Code Review & Final Verification**
  - Replace `print` with `stdout.writeln` in `tool/macos_smoke.dart`, `tool/td_smoke.dart`, `tool/tdlib_debug.dart`
  - Run `requesting-code-review` across full `git diff`, classify Critical/Important/Minor, fix all Critical/Important issues with regression tests
  - Run `flutter analyze && flutter test && git status -sb` and verify zero issues & 100% test pass
