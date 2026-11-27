# Phase 4 end-to-end test against the real Drive

**Result: the Drive operations pass, but the "visible on the mount within 5 s" requirement fails as shipped.** Two fixes are needed in files this test does not own, plus one smaller recovery gap.

- **How it ran:** `tool/drive_e2e/run_e2e.sh` with `tool/drive_e2e/drive_e2e_test.dart`, rclone v1.76.0, 2026-11-27.
- **Drive operations:** every step passes in every full run. That covers rename, move, copy, star, trash and restore, undo and redo of each, new folder, uploads, replace, crash recovery, folder download, and sharing reads.
- **Mount as shipped (run 10):** 10 of 28 mount checks were within 5 s, and 8 never showed within 30 s. The cause is a bug in `lib/data`: `vfs/refresh` is always refused (finding 1).
- **Mount with workarounds (run 11):** the run fixed the refresh bug in its rc wrapper and added `actimeo=1,nonegnamecache` to the mount. 27 of 28 checks were within 5 s (max 731 ms). The one miss is a recovery gap (finding 3).
- **Exit code:** the test fails when a step fails or a mount check misses, so both runs exit 1. It should exit 0 once findings 1–3 are fixed.

## Isolation and safety

- **Throwaway setup:** a temp dir (0700) holding a 0600 copy of `rclone.conf`, its own cache dir, a fresh library DB (`openLibraryDatabase` + migrations), and `rclone serve nfs` with rc on a socket in that dir (no `--read-only`). The NFS mount at `$T/mnt` is `rdonly` at the OS level, so all writes went through rc or the Drive API.
- **Guard:** every Drive write and every rc copy passed through it.
  - It allowed only items this run created: the scratch folder, plus ids it pre-generated or adopted as children of an owned folder.
  - It allowed exactly one create in My Drive root, the `GlassDrive-e2e-<ts>` folder.
  - It refuses every DELETE and every permission POST.
  - For rc copies, one side must be `gdrive,root_folder_id=<owned id>:` and the other a path under the temp dir.
  - An offline self-check runs it against 17 forbidden request shapes and a second root create, at the start of every run and whenever the file is run without `GLASS_DRIVE_E2E=1`. A mutation check confirmed that removing one rule makes it fail.
- **Cleanup:** the run moves the scratch folder to Trash and checks `trashed=true`. Nothing is ever deleted. If the run dies, the script's trap trashes it instead, using the id saved before the create.
  - Run 9 tested the trap on purpose with `E2E_SKIP_TRASH=1`: the trap trashed the folder (`by: cleanup`).
- **Temp dir:** the script removes it only after the mountpoint is an empty dir again.

| Run | What | Scratch in Trash | My Drive root untrashed (before → after, same ids) | Guard violations | Safety snapshot* |
|---|---|---|---|---|---|
| 0, 3–6 | create only, plus mount diagnostics | yes (by the run) | 142 → 142, yes | 0 | pass |
| 1, 2, 7, 8 | full runs while developing the harness | yes (by the run) | 142 → 142, yes | 0 | pass |
| 9 | create only, cleanup left to the trap | yes (**by the trap**) | 142 → 142, yes | 0 | pass |
| 10 | full, **as shipped** (production NFS options, services' refresh unchanged) | yes (by the run) | 142 → 142, yes | 0 | pass |
| 11 | full, refresh workaround + `actimeo=1,nonegnamecache` | yes (by the run) | 142 → 142, yes | 0 | pass |

\* The production mount line, LaunchAgent pid, live conf mode and default route interface were all unchanged, and the temp dir was removed.

**Per full run (10 and 11):**
- 41 Drive writes, all to the 16 owned items.
- rclone logged 0 delete lines and 9 "Copied" lines.
- In run 10, all 29 rclone ERROR lines are the refused `vfs/refresh` calls ("value must be string"). Run 11 logged 0.

**Effect on Drive:** nothing outside the scratch folders was written. Twelve `GlassDrive-e2e-*` folders (one per run, holding only generated test files of a few KB) now sit in Drive's Trash.

## Spikes

| Question | Answer |
|---|---|
| `files.create` accepts a pre-generated `id` | **Yes.** HTTP 200 with the same id. |
| Identical create repeated, as a replay sends it | **HTTP 409 `fileIdInUse`.** Nothing new is created. |
| Same id, different name and parent | HTTP 400 `badRequest`. Nothing is created. |
| `files.copy` accepts a pre-generated `id` | **Yes.** HTTP 200 with the same id. An identical repeat gives 409 `fileIdInUse`, and there is still exactly one copy. |
| Replaying a landed op through `DriveApiClient.execute` | Copy and createFolder each get 409, which the client turns into done after a probe, with no duplicate. |
| `gdrive,root_folder_id=<id>:` as an rc copy destination | **Yes.** `operations/copyfile` landed in that folder, `operations/stat` found it, and the md5 matched. |
| `operations/copyfile` with `_config {IgnoreExisting: true}` over an existing file | **The remote file is left unchanged.** The second source had different content and size, and the remote md5, size and modifiedTime were all unchanged. There is still one file of that name. |

## Steps (run 11; run 10 gave the same Drive results)

All steps go through the real `DriveApiClient`, `OperationJournal`, `FileOperationsService`, `TaskCentre`, `UploadService` and `TransferRunner`.

| Step | Pass | ms | Checked on Drive |
|---|---|---|---|
| New folder, replay, undo, redo | yes | 4972 | created with the pre-generated id; the replay answered 409 and made no duplicate; undo trashes it, redo restores it |
| Upload a file (4 KB) | yes | 4293 | md5 matches |
| Upload a folder (2 files, a nested dir, an empty dir) | yes | 8680 | md5s match; the empty dir is created |
| Rename a file, undo, redo | yes | 3931 | name on Drive after each |
| Rename a folder, undo, redo | yes | 5355 | name on Drive after each |
| Move a file, undo, redo | yes | 7731 | parent on Drive after each |
| Copy, replay, undo, redo | yes | 6941 | the replay answered 409 (1 copy); undo trashes the copy, redo restores it |
| Star, undo, redo, unstar | yes | 3584 | `starred` on Drive after each |
| Trash and restore, with undo and redo of each | yes | 9452 | `trashed` on Drive after each |
| Crash before the Drive call (write held, DB closed), relaunch, `recoverAtLaunch` | yes | 1782 | the relaunch blocks the id; recovery replays the op; Drive has it; the op is `done` |
| Crash after the Drive call (copy landed, no answer, DB closed), relaunch, recover | yes | 34904 | recovery completes it by probe with no new write; exactly one copy; a replay answers 409. Most of the time is the 30 s mount wait (finding 3). |
| Replace on a move conflict | yes | 9333 | the existing item probes as `trashed=true` (not 404); the incoming item moved in; one item of that name |
| Replace on an upload conflict | yes | 5357 | the existing item is trashed; one item of that name, with the new md5 |
| Folder download into a temp dir | yes | 1551 | md5s match; the empty dir is present |
| Permissions and webViewLink (read only) | yes | 510 | 1 permission, the owner; no anyone-with-link; the link host is drive.google.com |

Adding and removing people is not tested live: it stays on the fake Drive only, per the plan.

## Mount visibility (after the operation's `vfs/refresh`, limit 5 s)

**How a check works:**
- Before each operation, undo, redo or upload, the test lists the watched folders on the mount, so the NFS client and the VFS hold the old state.
- After the op's task ends, which is after the service's own refresh call, it polls `ls` on the folder for up to 30 s.

| Run | Refresh | NFS options | Within 5 s | Never seen in 30 s | Max seen |
|---|---|---|---|---|---|
| 10 | as shipped (refused) | production (`tcp,port,mountport`) | 10 of 28 | 8 | 29160 ms |
| 7 (no priming) | workaround | production | 20 of 28 | 0 | 14989 ms |
| 11 | workaround | `actimeo=1,nonegnamecache` | 27 of 28 | 1 (recovered copy) | 731 ms |

- **Run 10:** the checks that showed late are consistent with rclone's 1-minute change polling catching up, not with any refresh.
- **Run 7:** times grew across the trash/restore series, from 3.5 s to 15 s, which fits the macOS NFS client caching directory attributes for longer each time.
- **Not measured:** the two NFS options were only tried together, on an `rdonly` mount. Their cost to browsing speed (`actimeo=1` revalidates attributes every second) is unknown.

## Findings (for the owners of these files)

1. **Bug in `lib/data`: `vfs/refresh` is always refused.**
   - **What happens:** rclone 1.76 answers HTTP 500 with "value must be string \"recursive\"=false" when `recursive` is a JSON bool.
   - **Where:** `FileOperationsService._finish` (`lib/data/file_operations_service.dart`) and `UploadService._refresh` (`lib/data/upload_service.dart`) both send `'recursive': false`, and both ignore the error.
   - **Effect:** the mount is never refreshed after an operation or upload.
   - **Repro:** POST `vfs/refresh` with `{"recursive": false}` on any rc socket (500). With `{"recursive": "false"}` it answers 200 `{"result":{"":"OK"}}`.
   - **Fix:** send the string `'false'`, and have both tests assert a string. `E2E_FIX_REFRESH=1` makes this test's rc wrapper apply that rewrite (29 rewrites per run); it is off by default.
2. **Production mount options (plan risk 1 confirmed).** With the mount script's options, the NFS client lagged up to 15 s even after a successful refresh. Adding `actimeo=1,nonegnamecache` to `mount_nfs -o` in `macos_mount_controller.dart` brought every refreshed change under 0.8 s.
3. **Recovery gap in `FileOperationsService._recover`.**
   - **What happens:** an op that recovery completes by probe (Drive already had it) is settled with `_settle(b, …)`, not `_finish`. No `vfs/refresh` runs, so a warm mount keeps the old listing until rclone's next poll.
   - **Repro:** the "crash after the Drive call" step: the recovered copy was not seen within 30 s.
   - Replayed ops go through `_finish` and are refreshed.
4. **400 vs 409 for a duplicate id.** A duplicate pre-generated id gives 409 only when the request is identical; the same id with a different name or parent gives 400. The client already copes, because it probes on any non-retryable 4xx.
5. **A folder created in My Drive root did not appear on the mount** until the root itself was refreshed (`vfs/refresh` with no `dir`). The services refresh only the parent folder they change. The test refreshes the root once after creating the scratch folder, as if the user had browsed a folder that already existed. Whether the VFS dir cache or the NFS negative-name cache was holding it was not isolated.

## Not covered

- The services' sync kick: `kickSync` is a no-op in the test, and the test plays the sync itself by indexing the scratch tree from Drive listings.
- Shared drives and folders outside My Drive.
- The production `serve nfs` process itself: the test uses a throwaway one with the same VFS flags and a 1G cache.

## Final run after fixes (27 Nov 2026)

After the three fixes (string `recursive` on `vfs/refresh`, mount refresh for batches completed by recovery, `actimeo=1,nonegnamecache` on the NFS mount), a run with no knobs passed: 20 of 20 steps, 28 of 28 mount checks within 5 s (max 707 ms), 0 rclone error lines, 0 delete lines, scratch folder trashed, My Drive root unchanged, production mount and LaunchAgent unchanged. Exit code 0 in 89 s.
