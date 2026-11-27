# Phase 9 proposal: similar-video fingerprints from multiple frames

**Recommendation: build later, and only after a 30-video pilot passes.**
Measured with no network reads, the payoff is at most about 34 GB (3 % of the
library). Every Drive cost below is modelled, not measured, and so is the
pre-filter's recall on re-encodes. The pilot measures both and can stop the work.

## What it is

Eight 64-bit dHashes per video, taken at fixed fractions of the duration.
This finds **re-encodes and resizes only**. A trim moves every fraction, so
trims, crops and retimed edits are out of scope. Matching them would need
dense absolute-time sampling, which is not costed here. Exact copies need no
fingerprints: `md5` already finds 82 groups (22.0 GB redundant).

The work has four parts:

- An `AVAssetImageGenerator` method in `HostBridgePlugin.swift` (keyframe tolerance, 320 px).
- A `fingerprint` task kind in `task_centre.dart`.
- A `video_fp(file_id, head_revision_id, frames)` migration, 240 KB in all.
- A pair query.

The UI and the trash-only action belong to **Antigravity's duplicates view
(Phases 5–7)**. This work adds no delete path of any kind.

## Measured on this library (no network)

The figures come from a `VACUUM INTO` copy and the cached thumbnails (read
only). Scripts, `run.sh` and the full output are in
`docs/phase9/video-fingerprints/` (`results.txt`).

- **Value.** 126 pairs pass three tests: duration within max(1 s, 0.5 %),
  the same aspect ratio, and thumbnail dHash distance ≤ 8. They cover 212
  videos. The smaller copy in each pair adds up to **34.3 GB**, an upper bound
  (109 files). About 16 of the 126 pairs would match by chance. This is a
  proxy. No pair has been confirmed.
- **The thumbnail filter is weak.** Byte-identical files land within distance 0
  in only 43 of 84 pairs (77 within distance 8). Drive's thumbnails are
  therefore not deterministic. Of the 7,607 thumbnail pairs within distance 8,
  only 130 also match on duration (1.7 % precision proxy). 101 thumbnails hash
  to 0, because dark or uniform frames defeat the hash. Recall on re-encodes is
  **unknown**: 4,917 of the 5,017 pairs whose durations agree within 200 ms
  fail the thumbnail test, and some of them may be real copies.
- **CPU.** Decoding plus hashing a 480 px JPEG takes 0.3 + 0.17 ms (p50). A
  synthetic local frame takes 6–8 ms at 1080p and 26 ms at 4K. Matching all
  6.57 M pairs takes 10–33 ms aligned and 0.16–0.37 s any-frame (8 × 8).

## Modelled Drive cost (not measured)

The model assumes 22 MB per read position, 10 positions per video, 1.27 s to
open and 1.04 s per seek. These numbers come from the player at 128M chunks in
`docs/phase2/streaming.md`, not from AVFoundation. MP4s with the index at the
end, or extra probe reads by the generator, would raise them.

| path | videos | modelled GB | hours (seek-bound) |
|---|---|---|---|
| verify the 126-pair set | 212 | 24.6 | 0.6 |
| thumbnail filter + uniform + no-thumb | 886 | 104 | 2.6 |
| every video | 3,689 | 333–356 | 10.9 |

All three paths are seek-bound, needing only 9–11 MB/s against 40–51 MB/s
measured sequential throughput. Those throughput runs lasted 10–60 s, so
multi-hour sustained rate is unmeasured. The pace is set by a **daily cap of
20 GB**: about 2 days for the set, 6 for the filter path and 18 for every video.

Google publishes no per-user download limit for one's own files that I could
verify. The task stops for the day on any rclone 403 rate or quota error.

## Pilot gate (needs the owner's go-ahead, ≤ 6.6 GB modelled)

The pilot is one script that reads 30 videos through the mount:

- 10 pairs from the 126-pair set.
- 5 pairs whose durations agree within 200 ms but fail the thumbnail test.
- One MKV, WebM or WMV file, from the 11 in the library.

It measures bytes per video (rc `core/stats`) and time per video, with a 60 s
timeout.

**Kill** if any of these holds:

- Median bytes are more than 2× the model.
- More than 2 of the 30 videos hang or will not open.
- Fewer than 6 of the 10 set pairs are confirmed, which means the yield is too low.

**Re-plan** if 2 or more of the 5 thumbnail-failing pairs are real copies.
That would mean the filter drops real targets, and the 356 GB path is not
approved by default.

## Behaviour, privacy, size

- **Silent.** Pausing on battery, cap, quota or timeout shows only as state in
  the task row. There are no dialogs, notifications or sounds.
- **Idle-only and cancellable.** This matters because fingerprint reads compete
  with playback and evict the 10 GB VFS cache.
- **Stale rows.** Pairs join live files only (`trashed = 0`, matching
  `head_revision_id`). Each run purges rows for files that were trashed, have
  gone, or were revised. Without a foreign key, rows would otherwise outlive
  the file.
- **Privacy.** Everything runs on this Mac and no external service is used.
  Only ordinary mount reads reach Google, so no new toggle is needed.
- **Size** (an estimate, not measured):
  - Pilot script: 1 day.
  - Sampler, task, migration and tests: 3–4 days, only if the pilot passes.
  - The pair query can ship before Antigravity's view exists. Only the UI waits on it.
