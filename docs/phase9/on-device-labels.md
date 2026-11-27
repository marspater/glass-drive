# Phase 9 proposal: on-device image labels and text recognition

**What it is.** Apple Vision labels (`VNClassifyImageRequest`) and text (`VNRecognizeTextRequest`) from cached thumbnails, searchable. Nothing leaves the Mac.

**Reproduce.** `sh docs/phase9/on-device-labels/run.sh [workdir]` builds `vision_probe.swift`; it reads an immutable library copy. Raw counts and timings: `on-device-labels/results.txt`, sets A–D. Apple M5, 10 cores, 24 GB, macOS 27.2.1.

**Measured on this library (2026-11-27)**
- **Planning figure:** 4 clean warm full passes over 3,858 thumbs took **84–92 s** (21.8–23.8 ms per thumb), at load average 3–7. CPU was 11–12 ms per thumb; the rest is probably Neural Engine/GPU time, which is not billed as process CPU (not proven). The earlier 264 s pass (68 ms per thumb, busy Mac, load not recorded) is an outlier.
- **Cold start:** each new executable name compiles the models once into `~/Library/Caches/<exe>/com.apple.e5rt.e5bundlecache`. That took **36–106 s** in 5 fresh launches. Relaunching the same name was warm (28–141 ms), even after a rebuild. In the app: once per install; OS updates untested; not checked in the app itself (no app launches allowed). A batch that hits it looks hung.
- **Hang:** 2 of 13 launches today blocked indefinitely in the text detector (0% CPU, waiting on a semaphore, for over 5 and 18 min), one at load 2.8. A `cancel()` scheduled at 120 s did not end the run; only killing the process did. Cause unknown.
- **Memory:** peak RSS 156–167 MB with a per-image `autoreleasepool`. Without it, RSS reached 1.6 GB and the run crashed with an e5rt error.
- **Network:** a cold launch with all network denied (`sandbox-exec`) finished 50 thumbs with 0 failures. A model download by an OS daemon is not ruled out.
- **Text-heavy cost:** median text ms 12–13 with no lines, 21 with 1–3, 28–32 with 4+ (p95 60–72).
- **Yield by kind** (labels identical across passes, text within one line):

| Thumbs | Count | Labelled (conf ≥ 0.5) | With text | Characters |
|---|---|---|---|---|
| Video frames, 480 px | 3,626 | 1,881 (52%) | 1,017 (28%) | 20,954 |
| Images, 480 px | 211 | 157 (74%) | 10 (5%) | 143 |

- **Coverage:** 211 of 1,113 images (19%) have a thumb. The fetcher asks Drive for the 480 px variant (`thumbnail_fetcher.dart:42`), and at that size screenshot text is mostly lost. Untested options: a larger thumbnail variant (cheaper) or the original file (a download per image).
- **Quality, as counts only:** 137 distinct labels; the top 5 take 66% of all hits, and 80 labels hit fewer than 5 files. Recognised text shares a name token for 56 of 1,017 video thumbs and 0 of 10 images: about 95% of recognised text is new search material or noise, unmeasured which. **Precision and real owner queries were not measured.** That needs eyes on private content, so it is an owner build gate (below).

**Design changes forced by the measurements**
- **Helper process, not in-process:** Vision runs in a small helper started from `HostBridgePlugin.swift`. The app kills and restarts it after 60 s without progress (150 s for the first call, above the 106 s cold start, shown as "Preparing on-device models, about 1–2 min"). HostBridge cases run on the main thread, so an in-process call would freeze the UI in a hang; the bridge waits on a background queue and replies on main.
- **Separate `vision.db`, ATTACHed:** it holds `file_vision(file_id, labels, text, thumb_modified, vision_rev)` and `vision_fts`, with rowid set to `files.rid`. A cross-database fts5 join was checked in sqlite3. Then `library.db` needs no `_v4` migration, OCR text stays out of the `.bak-vN` copies that `_backupBeforeMigrating` writes, and "Clear labels" deletes the file with its `-wal` and `-shm`, leaving no fts5 shadow rows or freelist pages (a row delete without VACUUM would). The file is excluded from Time Machine.
- **Task:** `const visionKind = 'vision'` and a `TaskRunner` in the `runners` list, like `thumbnailKind`. No idle class exists: it uses `TaskClass.maintenance` (cap 2, 0 while scrolling, 1 on battery); the runner serialises helper calls.
- **Search:** `label:` and `text:` in `smart_search_parser.dart`. Queries that use them are not written to `meta.recent_searches`.
- **Privacy:** an off-by-default toggle, "Label photos and read text on this Mac", and "Clear labels". No encryption without a new package: relies on FileVault. Logs carry counts only, enforced by a test asserting a fake result's strings never reach the log. The probe prints none either.

**Effort.** Sized against `thumbnail_fetcher.dart` (353 lines, comparable runner logic): helper and bridge about 200 lines of Swift, `vision.db` and runner about 200 of Dart, parser and search 60, toggle and clear 40, tests 200: about 700 lines. At roughly 200 tested lines a day, plus a day for the helper's kill-and-retry, that is **4–5 days**.
- **Prerequisite, outside the estimate:** fetching the 902 missing image thumbnails. Existing fetcher; costs Drive quota and time.
- **Not included:** reading full-size images for text.

**Value.** Scene search for about 2,040 thumbs today, from one frame per video; image text is nearly empty at 480 px.

**Overlap.** Antigravity's Phases 5–7 could use labels in analytics, cleanup and a "Search by label" menu. Duplicates keep `file_local.phash` (untouched); `vision.db` changes no shared table. Baseline `bc5193c` plus the `phase-8` tree, whose `task_models.dart` change only adds `TaskError.network` and `isNetworkError`: no conflict.

**Recommendation: build later.** Flip to build-next when all three hold:
1. At least 80% of images have a thumbnail.
2. The owner hand-checks 50 label/file pairs and 5 of their own queries in a debug build, with at least 80% correct.
3. A helper-process prototype survives 10 cold launches with kill-and-retry and no UI stall.
