# Phase 9 proposal: semantic similarity with on-device embeddings

**What it is.** "Find similar" for a file. Apple Vision `VNGenerateImageFeaturePrintRequest` turns each thumbnail into a 768-float vector (rev 2, unit length). The nearest vectors rank "looks like this". `NLEmbedding` could do the same for names, but this proposal skips that.

**How it would work.** Swift `featurePrint` in `HostBridgePlugin.swift`. A `file_embedding(file_id, model_rev, vec BLOB)` table, invalidated when `thumb_modified` or `model_rev` changes. An `embedding` runner in the task centre, modelled on `ThumbnailRunner`. Brute-force cosine over one `Float32List`. A "Find Similar" menu item that opens a ranked grid. No pub package.

**Measured on this library** (2026-11-27). Reproduce with `docs/phase9/embeddings/run.sh <scratch dir>`, which reads an immutable DB copy and prints counts only. The Mac was busy (load 8–34), so timings are ranges. Thumbnails exist for 3,626 videos and **211 of 1,113 images**. The rest are pending, so the image set is the first 19 % to land, not a random sample.

| Measure | All thumbnails, 94 % video (200 sampled, 1 per md5) | Images only (all 213 md5s) |
|---|---|---|
| Synthetic crop 90 % + resize + JPEG q0.6: nearest hit is the original | print 184, dHash 185 | print 192, **dHash 210** |
| Same, crop 70 % (95 % CI) | print 170 (79–89 %), dHash 36 (13–24 %) | print 141 (60–72 %), dHash 42 (15–26 %) |
| Separation at crop 70 %: own-copy median / max vs other-file min | print 0.50 / 0.88 vs 0.10; dHash 21 / 43 vs 0 | print 0.59 / 0.83 vs 0.44; dHash 21 / 37 vs 12 |
| Real pairs (1 per md5, low-detail filtered): print ≤ 0.3 / dHash ≤ 6 / print only | 260 / 894 / 16, unverified | 3 / 1 / 2 |

Both methods' ranges overlap, so neither can decide "duplicate" alone. Synthetic re-encodes of an indexed file are not real near-duplicates. On images dHash wins light edits, and the print wins only heavy crops.

**Real image pairs, hand spot check** (unlabelled, tiny n). At ≤ 0.3, 3 of 3 pairs are the same picture; dHash ≤ 6 finds 1 of them. At 0.3–0.4, 5 pairs: 1 same picture, 2 same scene, 2 unrelated. Recall is unknown because there is no ground-truth set. Exact duplicates already come free from Drive `md5` (123 groups).

**Cost.**
- Backfill of 3,858 thumbnails (read, decode, print, dHash): 25–78 s wall over 4 runs, about 25 s of CPU (user plus sys; Vision may also use the GPU), p50 5–18 ms per file. The method channel and DB writes are not measured.
- Storage: 3,072 B per file, so 11.9 MB now and about 15 MB once all images have thumbnails.
- Query: top-k over 3,858 real vectors takes 2.2–8.5 ms in Dart AOT. A dHash scan takes 0.1–0.3 ms.
- Name embeddings: 2–15 ms per name, 10–73 s for 4,904 names. Only 50 % of names have a dictionary word, and FTS5 already covers word search.
- Size: Swift 40, schema and `model_rev` invalidation 70, runner 60, search 50, UI 80, progress row in the existing task centre 10, tests 80. That is **about 390 lines, roughly 3 days**, not counting finishing image thumbnails.
- Hybrid, for comparison: dHash costs 8 B in the existing empty `phash` column and under 1 ms per file. Next to md5 plus dHash, the print adds 16 pairs library-wide and 2 on images. As a filter, it rejects 650 of dHash's 894 candidates.
- Maintenance against benefit: a new table, recompute on every `model_rev` change and about 390 lines buy about 2 extra same-picture pairs per 211 images today.

**Privacy.** Vision and NLEmbedding both ran with networking denied (`sandbox-exec`) on this Mac. A fresh macOS install may still fetch OS model assets on first use. That was not verified, so the feature should hide itself when the model is unavailable. The vectors are a derived form of private images, stored in `library.db` and deleted with it. Skipping names keeps names out.

**Rules and overlap.** No external AI, no modal, read-only. Near-duplicates belong to Antigravity's duplicates and cleanup work (Phases 5–7). Any cleanup driven by these scores must stay trash-only, with a human confirming each group. Nothing is auto-grouped or auto-trashed. One frame per video misrepresents long clips.

**Recommendation: build later. It is unproven on images.** The evidence is: overlapping distances, 2 extra real image pairs over dHash, and md5 plus dHash already cheap. That supports a ranking aid or a dHash filter, not a near-duplicate engine. The gate: image thumbnails reach at least 90 %, and `run.sh` plus a labelled set of at least 100 real image pairs shows the print catches same-picture pairs that dHash misses, at ≥ 90 % precision. The trigger is Antigravity's Phase 7 duplicates view landing. Whoever picks up Phase 9 reruns the gate, and the owner approves. Skip name embeddings.
