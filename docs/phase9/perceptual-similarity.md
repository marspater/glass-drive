# Phase 9 proposal: visually similar files from perceptual hashes

**What it is.** A 64-bit dHash of each cached thumbnail: the thumbnail is shrunk to 9×8 grey pixels, and each bit records whether a pixel is darker than its right neighbour. Hashes that differ in ≤ 6 bits mark near copies (re-exports, resized or recompressed files) that Drive `md5` cannot see.

**How it would work here.**
- Swift: `dhash(path) -> Int64` in `macos/Runner/HostBridgePlugin.swift` (ImageIO and CoreGraphics, the same code as the measurement). No pub package.
- Data: `file_local.phash INTEGER` already exists in `migrations.dart` and is empty in every row, so no migration is needed. A change to `thumb_modified` makes the hash stale.
- Work: hash each thumbnail when it lands, through `ThumbnailRunner.onLanded` in `lib/data/thumbnail_fetcher.dart`. A one-off backfill task in `task_centre.dart` covers the thumbnails already on disk.
- Query: XOR and popcount in Dart over all hashes, with no index. Two filters keep the results usable: drop hashes with fewer than 12 or more than 52 set bits (near-uniform thumbnails), and drop groups of more than 4 files.
- UI: a "Similar" tier inside Antigravity's Phase 7 duplicates view, and an optional "Find Similar" context-menu item.

**Measured cost on this library** (2026-11-27. The scripts `dhash.swift`, `pairs.swift`, `groups.swift`, `small.swift` and `sheet.swift` are in the session scratchpad under `phase9/perceptual-similarity/`. The DB is an immutable copy and the thumbnails were read only.)

| Measure | Result |
|---|---|
| dHash, 500 thumbnails (480 px JPEG), single thread, `swiftc -O` | **0.40 ms/thumbnail** cold (201 ms), 0.22 ms warm. 0 failures |
| dHash, all 3,858 thumbnails on disk | 1.4 s in total. 8 B each (31 KB) |
| All-pairs Hamming, 3,858 hashes | **4 ms** |
| Pairs ≤ 6 bits, 500 thumbnails | 871 raw. **22** after the low-information filter (5 of them have the same `md5`) |
| Pairs ≤ 6 bits, all thumbnails | 55,583 raw: 101 thumbnails hash to 0, which alone gives 9,560 pairs. **1,022** after the filter, across 462 files in 178 groups |
| Where those 1,022 pairs sit | 5 large groups (99 files) hold 820 pairs (80 %). 173 groups of ≤ 4 files (363 files) hold 202 pairs: 69 with the same `md5`, **133 video pairs with different `md5`**, and 0 image pairs |
| Recall on known exact copies | Of 117 byte-identical pairs (same `md5`), 103 are within 6 bits. 14 (12 %) differ by more than 6 bits |
| Spot check, 24 random pairs whose `md5` differs (pair-weighted, so mostly from the large groups) | 3 were the same picture. 19 were different files that share one near-identical thumbnail. 2 were unrelated |
| Coverage | Thumbnails are fetched lazily: 3,626/3,689 videos have one (`ok`). Of the 1,113 images, 1,110 are still `pending` and only 211 have a JPEG on disk. Hashing all images means about 900 more `thumbnailLink` fetches |

**Value for this owner.** The cost is negligible. After both filters the result is a short review list: 133 candidate video near-copy pairs in small groups. Their precision is not measured, because the spot check was weighted toward the large groups. Image results cannot be judged yet, because the hashed images are the 211 that happened to be browsed, and none of them survives the filters. Exact duplicates (123 `md5` groups) remain the bigger cleanup win, and Phase 7 gets those without hashing.

**Overlap.** Antigravity owns duplicates and cleanup (Phases 5–7). This proposal is a near-copy tier inside the Phase 7 view. It shares the `phash` column and the result grid, and the "Find Similar" item belongs in Antigravity's Phase 5 menus. `embeddings.md` came to the same conclusion: dHash beats feature prints for near copies.

**Risks.**
- Large groups are made of files that share one near-identical thumbnail. Without the group-size cap they flood the view. The view must list pairs for review and never auto-select.
- A single thumbnail per video misses near copies whose thumbnails differ: 12 % of exact copies already fall outside 6 bits. Multi-frame video hashing would need range reads through the mount (1.1 TB), which is a separate proposal.
- Cleanup stays trash-only.

**Privacy.** Hashing is fully on the device. Thumbnails come from the same `files.get thumbnailLink` call the app makes when browsing. A backfill of the roughly 900 missing image thumbnails should still sit behind a visible toggle, because the owner would not have triggered those requests by browsing.

**Size estimate.** About 150–200 lines: Swift about 30, hashing on landing and backfill about 50, Dart grouping with both filters about 30, the Phase 7 UI tier about 40, tests about 40. Roughly 1 day once the Phase 7 duplicates view exists.

**Recommendation: build later.** It costs almost nothing (0.4 ms per thumbnail, 4 ms all-pairs) but needs two filters to be usable, and it yields an unverified list of 133 video pairs. Add it as a filtered tier of Antigravity's Phase 7 duplicates view once that view lands.
