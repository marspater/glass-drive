# Forensic Bug Audit Handover (2026-12-15)

Scope: Read-only forensic audit of Glass Drive (`lib/data/`, `lib/ui/state/`, `lib/core/`, `macos/Runner/`, excluding `duplicate_finder.dart`).

## Status Summary

| # | Severity | Area | Status |
|---|----------|------|--------|
| 1 | P0 | `lib/data/file_operations_service.dart` (`_move` / `_replan` / `_commit` / `_unmade`) | **Open** |
| 2 | P1 | `lib/data/drive_library_service_impl.dart` & `lib/data/library_database.dart` (`_ensureDbWorker`) | **Fixed** (`perf-robustness` `52b76fa`) |
| 3 | P1 | `lib/data/task_centre.dart` (`restore` & `_reattach`) | **Open** |
| 4 | P1 | `lib/data/file_operations_service.dart` (`dispose` / `notifyListeners` / `_recover`) | **Open** |
| 5 | P1 | `lib/data/rclone_downloader.dart` & `lib/core/platform/rclone_rc_client.dart` (`utf8.decoder`) | **Open** |
| 6 | P1 | `lib/data/drive_sync_isolate.dart` (`incremental` macOS sidecar rename) | **Open** |
| 7 | P1 | `lib/data/thumbnail_fetcher.dart` (`ThumbnailRunner.run` SQLite retry) | **Open** |
| 8 | P1 | `lib/data/upload_service.dart` & `lib/ui/state/app_state.dart` (stale `replaced` / `replacementTxId` on retry) | **Fixed** (`drag-trash` `8bd7830`) |
| 9 | P1 | `lib/data/storage_analytics.dart` (`SnapshotRunner.run` & `recordDailySnapshot`) | **Open** |
| 10 | P2 | `lib/ui/state/app_state.dart` (`trashItems` scope reset) | **Fixed** (`perf-robustness` `52b76fa`) |
| 11 | P2 | `lib/ui/state/app_state.dart` (`trashEmptyFolders` serial checks) | **Fixed** (`perf-robustness` `52b76fa`) |
| 12 | P2 | `macos/Runner/HostBridgePlugin.swift` (`presentQuickLook` duplicate path selection) | **Fixed** (`macos-27-3` `cbcc0e8`) |

---

## Open Findings

### 1. [P0] Move can target a deleted/trashed `destFolderId` + leftover debug `print` / `// ignore:`
- **Location:** `lib/data/file_operations_service.dart:501,545-575,1453-1463,1767-1778,1879-1884`
- **Root cause:**
  - `_move` calls `_checkFolder(destFolderId)` (`501`) *before* `_naming(...)` (`545`), which can await conflict resolution prompts or blocking ancestor/sibling ops.
  - Inside `_naming`, `_replan` (`1457`) only checks `placed.unmadeIds` (not `destFolderId`), and `_commit` (`1767-1778`) only checks `unmade`, where `_unmade(destFolderId)` (`1879-1884`) requires the creation op to still be in `_latest` and in `queued`/`running` state.
  - Additionally, `_replan` (`1460-1463`) contains a leftover `// ignore: avoid_print` + `print('DBG within=...')`, violating `AGENTS.md`.
- **Reproduction:** Start a move into a newly created (unmade) folder or a folder being trashed concurrently; hold at the conflict prompt while the folder creation reverts or the folder is trashed; confirm the prompt. `Move` commits `addParents: destFolderId` into a dead/trashed folder.
- **Minimal fix:** Re-validate `_checkFolder(destFolderId)` inside `_naming`'s callback right before `_commit` (and verify `destFolderId` exists/untrashed inside `_commit` when held); remove lines `1460-1463`.

### 3. [P1] `TaskCentre.restore()` post-await dispose and concurrent cancel/enqueue race
- **Location:** `lib/data/task_centre.dart:117-138,668-688`
- **Root cause:**
  - `restore()` awaits `_reattach(t)` (`131`) inside its loop without checking `_disposed` afterward, so `dispose()` during `restore()` still lets `_launch`, `_changed()`, and `_pump()` run on a disposed `TaskCentre`.
  - `t` is inserted into `_all` and `_byKey` (`124-126`) *before* `await _reattach(t)`. If `cancel(t.id)` or `enqueue(key: t.key)` mutates `t` while `reattach` is awaiting, `_reattach` (`683`) still calls `_launch(t, runner!)`.
- **Reproduction:** Call `dispose()` or `cancel(t.id)` while `restore()` is awaiting `runner.reattach(t)` for a previously `running` task.
- **Minimal fix:** Return early on `if (_disposed) return;` after `await _reattach(t)` and before `_changed()` / `_pump()`; in `_reattach`, verify `identical(_all[t.id], t)` and `!t.state.isTerminal` before calling `_launch`.

### 4. [P1] `FileOperationsService` unchecked `notifyListeners()` / timer after `dispose()`
- **Location:** `lib/data/file_operations_service.dart:403-408,901,910,917,961,963,1055,1868,1902`
- **Root cause:** `FileOperationsService` extends `ChangeNotifier` and cancels `_recoveryTimer` in `dispose()`, but has no `_disposed` flag. Async continuations after `await _claim(b)`, `b.done.future.then(...)`, and `_recoveryTimer` (`recoverAtLaunch` at `1055`) call `notifyListeners()` or access `_db` after `dispose()`.
- **Reproduction:** Dispose `FileOperationsService` while an operation is awaiting `_claim(b)` or `b.done.future`, or right as `_recoveryTimer` fires.
- **Minimal fix:** Add `var _disposed = false;` set in `dispose()`, gate a `_notify()` helper, and return early in `recoverAtLaunch()` / `_recover()` if `_disposed`.

### 5. [P1] Strict `utf8.decoder` aborts downloads/rc calls on any malformed byte
- **Location:** `lib/data/rclone_downloader.dart:279-294` & `lib/core/platform/rclone_rc_client.dart:172`
- **Root cause:** `RcloneDownloader._runProcess` (`280,284`) and `RcloneRcClient._post` (`172`) transform stdout/stderr/HTTP byte streams with strict `utf8.decoder` (`allowMalformed: false`). A single non-UTF-8 byte in a Drive filename, local path, or rclone log line throws `FormatException` in `pipesDone` (`rclone_downloader.dart:289`) or rc JSON decoding even when the transfer exited 0.
- **Reproduction:** Run `rclone copyto` or an rc call whose output contains a non-UTF-8 byte sequence.
- **Minimal fix:** Replace `utf8.decoder` with `const Utf8Decoder(allowMalformed: true)` in both files.

### 6. [P1] Incremental sync leaks stale `files` row when a tracked file is renamed to a macOS sidecar
- **Location:** `lib/data/drive_sync_isolate.dart:685-692`
- **Root cause:** In `incremental()`, `isTransientArtifact(f)` (`686-689`) adds `removed.add(id)` so renamed-to-temp files leave the library, whereas `else if (!isMacSidecar(f))` (`690`) skips adding to `files` *and* omits `removed.add(id)`.
- **Reproduction:** Rename an already-indexed Drive file to `._foo` or `.DS_Store`; incremental sync leaves the old row in `files` until a full sync.
- **Minimal fix:** Handle `isMacSidecar(f)` explicitly by adding `removed.add(id)`.

### 7. [P1] `ThumbnailRunner.run` unretried `_conn().select` fails task permanently on `SQLITE_BUSY`
- **Location:** `lib/data/thumbnail_fetcher.dart:311-316,353`
- **Root cause:** `_conn().select(...)` (`312`) runs outside `withSqliteBusyRetry` and outside `on TaskError`, so transient SQLite lock contention throws `SqliteException` and becomes a non-retryable task failure in `TaskCentre._drive`.
- **Reproduction:** Run `ThumbnailRunner.run` concurrently with a heavy SQLite write transaction that exceeds `busy_timeout`.
- **Minimal fix:** Wrap the freshness `SELECT` in `withSqliteBusyRetry`.

### 9. [P1] `SnapshotRunner.run` runs full-table SQLite synchronously on UI isolate + non-atomic `recordDailySnapshot`
- **Location:** `lib/data/storage_analytics.dart:392-411,498-510`
- **Root cause:**
  - `SnapshotRunner.run` (`498-510`) opens SQLite (`openLibraryDatabase(dbPath)`) and executes `StorageAnalyticsService(db).recordDailySnapshot()`, which scans all `files` and `folders`, synchronously on the UI isolate (violates `AGENTS.md`).
  - `recordDailySnapshot` (`392-411`) performs `SELECT id FROM snapshots WHERE label = ?` followed by `UPDATE`/`INSERT` inside `withSqliteBusyRetry` without `inImmediateTransaction`.
- **Reproduction:** Trigger a daily storage snapshot on a large library (50k–250k files); the UI isolate stalls for the full aggregation.
- **Minimal fix:** Execute `SnapshotRunner` DB open + `recordDailySnapshot` in a background isolate (`Isolate.run`), and wrap the `SELECT`/`UPDATE`/`INSERT` in `inImmediateTransaction`.

---

## Fixed During This Swarm

- **#2 [P1] `lib/data/drive_library_service_impl.dart` & `lib/data/library_database.dart` (`_ensureDbWorker`):** Exposed `isClosed` on `LibraryDbWorker`, cleared `_dbWorkerFuture` on spawn error, and respawned when closed. Fixed by `@perf-robustness` in commit `52b76fa`.
- **#8 [P1] `lib/data/upload_service.dart:1840-1866` & `lib/ui/state/app_state.dart:3278-3301` (`retryDownload`):** Stripped `replaced` / `replacementTxId` from task args after rollback/completion. Fixed by `@drag-trash` in commit `8bd7830`.
- **#10 [P2] `lib/ui/state/app_state.dart` (`trashItems` scope reset):** Preserved `tab.query.scope` instead of unconditionally resetting to `LibraryScope.myDrive`. Fixed by `@perf-robustness` in commit `52b76fa`.
- **#11 [P2] `lib/ui/state/app_state.dart` (`trashEmptyFolders` serial checks):** Checked folder emptiness with bounded concurrency (`maxConcurrentChecks = 4`). Fixed by `@perf-robustness` in commit `52b76fa`.
- **#12 [P2] `macos/Runner/HostBridgePlugin.swift:1640` (`presentQuickLook`):** Matched selection by `index == initialIndex` instead of `path == targetPath`. Fixed by `@macos-27-3` in commit `cbcc0e8`.
