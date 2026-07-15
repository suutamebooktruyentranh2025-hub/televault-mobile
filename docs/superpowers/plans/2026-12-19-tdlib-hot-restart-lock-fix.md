# TDLib `td.binlog` Lock Fix on Hot Restart — Implementation Plan

## Spec
- [2026-12-19-tdlib-hot-restart-lock-fix-design.md](file:///Users/admin/Documents/Projects/televault-mobile/docs/superpowers/specs/2026-12-19-tdlib-hot-restart-lock-fix-design.md)

## Tasks
- [x] **Step 1 (RED)**: Write `test/td_active_client_store_test.dart` covering `TdActiveClientStore` (missing/corrupt file, PID mismatch, multi-client dedup, remove/delete, atomic write without `.tmp` leftovers) and `closeOrphanedTdClients` (happy close, error response immediate close, silent `idleGrace`, acknowledged `maxWait` retention, unrelated client IDs & malformed JSON). Run test and confirm RED.
- [x] **Step 2 (GREEN)**: Implement `lib/services/telegram/td_active_client_store.dart` (`TdActiveClientStore` + `closeOrphanedTdClients`). Run test and confirm GREEN.
- [x] **Step 3**: Wire `TdActiveClientStore` and `closeOrphanedTdClients` into `_tdWorkerMain` / `TdClient.start({String? activeClientsFilePath})` in `lib/services/telegram/td_client.dart` (no new public instance members) and pass `<supportDir>/.td_active_clients.json` from `bootstrap()` in `lib/app_bootstrap.dart`. Run `flutter analyze && flutter test`.
- [x] **Step 4**: Run structured code review via `research` subagent (`Senior TDLib Lifecycle Reviewer`), fix all Critical, Important, and Minor findings with full regression tests (9 test gaps), update spec, mark plan tasks `[x]`, and run final verification (`flutter analyze && flutter test && flutter build apk --debug && git status -sb`).
