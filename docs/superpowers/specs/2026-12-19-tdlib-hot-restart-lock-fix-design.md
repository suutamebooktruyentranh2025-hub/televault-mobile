# TDLib `td.binlog` Lock Fix on Flutter Hot Restart — Design Spec

## Problem Statement
During debug runs, pressing **Hot Restart** fails with:
```
TdException(400, Can't lock file ".../accounts/default/td/td.binlog", because it is already in use by current program)
```
`libtdjson.so` / `libtdjson.dylib` remains loaded in the native OS process across Hot Restarts, while Flutter terminates the old Dart VM and `_tdWorkerMain` isolate without sending `{"@type": "close"}` to the previous `clientId`. When the restarted Dart VM calls `ffi.createClientId()` and opens the same `td/` directory, TDLib rejects the second client because the orphaned client in the same OS process still holds the lock on `td.binlog`.

## Options Considered
1. **Option A — Native platform MethodChannel static holder (Android/macOS/Windows/Linux/iOS)**
   - Stores active client ID in native static memory per platform.
   - Rejected: duplicates lifecycle code across 5 platforms, requires native rebuilds/bindings for every target, and complicates unit testing.
2. **Option B — Reuse the orphaned `clientId` directly**
   - Avoids closing and reopening `td.binlog`.
   - Rejected: old `clientId` may be in an arbitrary auth/request/update state with pending responses belonging to the destroyed Dart isolate, risking subtle state corruption and mismatched responses.
3. **Option C — Pure-Dart process-scoped `TdActiveClientStore` + `closeOrphanedTdClients` in `_tdWorkerMain` (Selected)**
   - Works identically across Android, iOS, macOS, Windows, and Linux with zero native platform code.
   - Pure Dart functions with injectable `send`/`receive`/`now` allow deterministic unit testing in milliseconds.
   - Single-writer ownership inside `_tdWorkerMain` eliminates cross-isolate file races.

## Design & Invariants
1. **File location & PID scoping**
   - Store active TDLib client IDs at `<supportDir>/.td_active_clients.json` (outside `accounts/<activeId>/td/` so `resetActiveTdSession` never wipes it).
   - Payload schema: `{"pid": <int>, "clientIds": [<int>, ...]}`.
   - On cold launch in a new OS process, saved `pid != currentPid`: `readStaleClientIdsForCurrentProcess()` returns `[]` with zero delay, and `recordActiveClient` overwrites the file with the new PID.
2. **Atomic persistence & fault tolerance**
   - Ensure parent directory exists before writing.
   - Write to `<path>.tmp.<pid>_<micros>_<seq>` (monotonic sequence counter) and `renameSync` into place; clean up temp file in `finally` if rename fails.
   - Swallow `FileSystemException` safely so transient storage glitches never crash TDLib startup.
   - Corrupt JSON, non-int entries, and IDs `<= 0` are ignored safely; `removeActiveClient` is a no-op if ID is absent, and file is deleted once the last active ID is removed.
3. **Orphan close & bounded drain (`closeOrphanedTdClients`)**
   - Before calling `ffi.createClientId()` (or during lock-recovery probing, right after allocating `clientId` so bounded prior IDs `[max(1, clientId - 16) .. clientId - 1]` can be probed alongside stored stale IDs), `_tdWorkerMain` reads `staleIds = store.readStaleClientIdsForCurrentProcess()`.
   - Sends `{"@type":"close","@extra":"__televault_orphan_close_<id>"}` to each target ID. If `send` throws for an ID, that ID is removed from `pending` without being added to `confirmedDone` (so it neither stalls the drain loop nor gets falsely evicted from storage).
   - State machine (default `maxWait = 5s`, `idleGrace = 400ms`, injectable `now` clock):
     - `seenAlive`: received any JSON payload tagged with `@client_id == id` (proving the client is still alive in C++).
     - `acknowledgedClosing`: received `ok` for `__televault_orphan_close_<id>`, `updateAuthorizationState(authorizationStateClosing | authorizationStateLoggingOut)`, or a non-terminal error on the close request.
     - `confirmedDone`: received `updateAuthorizationState(authorizationStateClosed)`, OR an explicit already-closed / invalid-client `error` reply for `__televault_orphan_close_<id>` when the client was **not** already in `acknowledgedClosing` (messages like `"Client is closing"` or `"Request aborted"` keep the client pending), OR an ID in neither `acknowledgedClosing` nor `seenAlive` stayed completely silent for `idleGrace` of genuine `td_receive` idleness (`raw == null` for `>= idleGrace` since `lastEventAt`).
     - IDs proven alive (`seenAlive`) or closing (`acknowledgedClosing`) are **NOT** added to `confirmedDone` if `maxWait` expires before `authorizationStateClosed` arrives, so they remain persisted for retry on the next restart.
   - Type-safe JSON field decoding (`is String` checks, never unchecked casts) ignores malformed JSON, unexpected field types, and unrelated `@client_id`s.
   - Periodically yields the event loop (`raw == null || ++iterations % 64 == 0`) so heavy native receive backlogs do not starve isolate control messages.
   - Persists remaining unclosed IDs via a single atomic `store.replaceActiveClients(remaining)` call.
4. **Immediate recording, late-orphan cleanup & isolate exit synchronization**
   - Immediately after `ffi.createClientId()`, `_tdWorkerMain` calls `store.recordActiveClient(clientId)` **before** sending `'ready'`.
   - Inside `_tdWorkerMain`'s receive loop, `closedClientIdFromTdUpdate(raw)` cleans up both `clientId` and any late-closing retained orphan IDs in `TdActiveClientStore`.
   - `TdClient.start()` attaches an `onExit` `ReceivePort` to the worker isolate; `TdClient.close()` awaits worker isolate exit (500ms graceful timeout, escalating to `Isolate.immediate` + 500ms) so sequential starts within the same process never run overlapping workers sharing global `td_receive` or `.td_active_clients.json`.
   - Zero new public instance members on `TdClient` so all existing test fakes (`class _FakeTdClient extends ScriptedTd implements TdClient`) remain source-compatible.
5. **Non-destructive in-process lock recovery & prompt `shutdownTd`**
   - `openTdSessionWithRecovery` detects `isTdBinlogInProcessLockError(e)` (`TdException(400)` with `"can't lock file"` and `"already in use by current program"`), shuts down the failed client without wiping `tdDir`, and performs one non-destructive retry via `startClientAfterLockRecovery` (`TdClient.start(..., probePriorClientIds: true)`).
   - `shutdownTd` races `td.send({'@type': 'close'})` against `authorizationStateClosed` via `Future.any` so an already-closed TDLib instance (e.g. post-`logOut`) does not stall for 2 seconds before closing the isolate.
