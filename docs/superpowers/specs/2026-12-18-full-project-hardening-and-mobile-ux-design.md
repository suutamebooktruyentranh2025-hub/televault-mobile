# TeleVault Mobile — Full-Stack Core Reliability, Shared Vault & Multi-Part Support, Lifecycle Hardening, and Mobile UX Completeness

**Date:** 2026-12-18  
**Status:** Approved (Autonomous Auto-Dev Pipeline)

---

## 1. Context & Problem Statement

A full-codebase audit of `televault-mobile` (189 passing tests, 13 analyzer issues) surfaced critical data-integrity, multi-part download, shared-vault isolation, lifecycle/resource leak, and mobile UX gaps:

1. **Data Integrity & Storage Defects**
   - `IndexDb.upsert` replaces the `files` row on `scanHistory`, `renameFile`, `renameFolder`, and `updateMessageContent`, wiping `local_path`, `last_used`, and `td_file_id` whenever `e.localPath == null`.
   - `IndexDb._parentFolder` has an off-by-one bug during v1→v2 migration (`filePath.lastIndexOf('/')` before slicing).
   - `IndexDb.renameFolderTagsPath` uses SQL `LIKE '$from%'`, where `_` and `%` behave as SQL wildcards rather than literal characters.
   - `uniqueVaultPath` appends ` (1)` *after* trailing `/` for folders (`/Rác/docs/` → `/Rác/docs/ (1)`) and ignores implicit folder collisions from nested files.
   - Missing entry-name validation on rename/create-folder and missing relative-path traversal sanitization on Save-As exports.

2. **Caption v2 Multi-Part & Transfer Queue Isolation**
   - `VaultService._runDownload` only downloads `entry.messageId` and does not fetch/reassemble `entry.parts` for Caption v2 multi-part files; `deleteFolderPermanently` does not collect shard `parts` message IDs.
   - `VaultService` overwrites `queue.onStatusChange`, causing shared-vault `VaultService` instances and the user's own vault to clobber each other when sharing `TransferQueue`.
   - Rapid uploads/multi-vault downloads can collide on timestamp-only task IDs, and staged upload temp files in `upload_staging` are never cleaned up on completion.
   - `maxConcurrent` transfers setting is not persisted across restarts.

3. **Shared Vault & BrowseScope Parity**
   - `SharedVaultScreen` calls own-vault `onDownload`/`onPreview` without the shared `chatId`, causing downloads to query `ownChatId` instead of the shared vault channel.
   - `SharedVaultProvider` triggers a re-entrant `scanVault` loop inside `_changesSub` and passes zeroed `mtime`/`size` for folders.
   - `listStories` keys by `story.name` instead of `story.path` (colliding same-named stories in different directories) and `BrowserScreen` opens `/$name/` instead of `story.path`.

4. **Lifecycle, TDLib Worker & Mobile UX Completeness**
   - `TdClient.start()` opens `TdFfi.open()` twice and lacks `close()` isolate shutdown.
   - `SessionProvider` leaks `_authSub`, lacks `_bootInitialized` guard, and uses fire-and-forget teardown on account switch/sign-out.
   - `HomeShell` lacks the Material 3 `NavigationBar` for compact screens (`< 600dp`), lacks mobile FAB for Upload/New Folder, traps users on pushed `SettingsScreen` without an `AppBar`, and leaks stream subscriptions / `WakelockPlus` / dialog `TextEditingController`s.
   - `app_strings.dart` has hardcoded English/Vietnamese strings scattered in widgets (`DriveBreadcrumb`, `AccountFooter`, `DropUploadOverlay`, `PreviewScreen`, `DriveSidebar`, `SharedVaultScreen`).

---

## 2. Evaluated Approaches

| Approach | Summary | Trade-offs | Decision |
|---|---|---|---|
| **1. Surface Lint & Cosmetic Cleanup** | Fix the 13 analyzer warnings/infos and minor UI tweaks only. | Fast, zero risk, but leaves broken Shared Vault preview/download, multi-part download failure, cache metadata wipes, folder trash/move bugs, and missing mobile navigation/FAB unresolved. | Rejected |
| **2. Full-Stack Core Reliability + Mobile UX Completeness Pass** | Fix all data-integrity, multi-part, shared-vault, lifecycle, and adaptive mobile UX defects in-place within the existing Provider + SQLite + TDLib FFI architecture, strictly preserving existing contracts and test compatibility. | Highest user impact and architectural cleanliness without dependency churn or rewrite risk. Requires disciplined TDD across core, services, providers, and widgets. | **Selected** |
| **3. Full Architecture Rewrite (Riverpod + GoRouter)** | Replace Provider/ChangeNotifier and imperative Navigator with Riverpod/GoRouter. | High churn, breaks existing widget/provider tests, adds unnecessary dependencies for no functional gain. | Rejected |

---

## 3. Architecture & Invariants

### 3.1 Storage & Path Invariants
- `IndexDb.upsert` always preserves existing `local_path` (when `e.localPath == null`), `last_used`, and `td_file_id` inside the transaction.
- `renameFolderTagsPath` filters exact prefix matches in Dart inside a transaction so SQL `LIKE` wildcards (`_`, `%`) never corrupt sibling folders.
- `uniqueVaultPath` handles trailing-slash folders cleanly (`'/Rác/docs/'` → `'/Rác/docs (1)/'`) and checks both explicit markers and descendant file prefixes.
- `validateVaultEntryName` rejects empty, `.`, `..`, `/`, `\`, and ASCII control chars; `sanitizeRelativeExportPath` blocks `..` traversal segments during Save-As export.
- `max_concurrent_transfers` persists in `kv` (`1..5`, default `2`).

### 3.2 Multi-Part Download Reassembly & Transfer Isolation
- `TransferTask` owns per-task `onStatusChange`, `onRetry`, and `onResume` callbacks and a `dispose()` method for its stream controllers; `TransferQueue` adds `hasActiveTasks` and clean cancellation/disposal.
- `VaultService` binds callbacks per task (never clobbering `queue.onStatusChange`), uses sequence-suffixed unique task IDs (`_taskSeq`), serializes `resolveConflictsNow()`, deletes shard `parts` in `deleteFolderPermanently`, cleans up completed upload staging files, and reassembles Caption v2 multi-part files via streaming `IOSink` followed by SHA-256 verification (deleting corrupt assembled output on mismatch).

### 3.3 Shared Vault Isolation
- `SharedVaultManager` lazily provisions per-vault `VaultService` (`vaultServiceFor`) and `IndexDb` (`dbFor`) instances using the shared `TransferQueue`.
- `SharedVaultProvider` separates network-backed `_loadListing` from DB-only `_refreshListingFromDb`, tracks `_loadGeneration` to drop stale switches, computes real `FolderStats`, and captures `_error` cleanly.
- `SharedVaultScreen` exposes read-only file menus (Preview & Download only) routed with `(chatId, entry)` to `HomeShell`.

### 3.4 Lifecycle & Adaptive Mobile/Desktop UX
- `TdClient.close()` gracefully terminates the worker isolate and completes pending requests; `SessionProvider._teardownSession()` cleanly awaits auth/channel/TD/DB teardown without `LateInitializationError`.
- `HomeShell` uses responsive breakpoints (`< 600dp` compact `NavigationBar` + mobile FAB + `TransfersScreen` route; `600–839dp` drawer + FAB + collapsible `UploadActivityPanel`; `>= 840dp` persistent `DriveSidebar` with `+ New` CTA + collapsible `UploadActivityPanel`), cancels all stream subscriptions, and manages `WakelockPlus` reactively via `queue.hasActiveTasks`.
- `SettingsScreen` provides a pushed `AppBar` when `showAppBar == true` (default) and inline layout when embedded (`showAppBar: false`), exposes `System` / `Light` / `Dark` theme choices, persists transfer concurrency, and adds Save-As Clear.
- All user-facing strings use `AppStrings` with 100% `vi` / `en` key parity enforced by `test/app_strings_test.dart`.
