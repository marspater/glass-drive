# Streaming playback over the rclone mount

Goal: make IINA playback from the Glass Drive mount start and seek as fast as
possible. Drive for desktop has to download the whole file before playback
starts. All numbers were measured on 2026-11-27 with the VPN on, on this Mac,
against the real Drive remote.

## Result in one paragraph

The only rclone change worth making is `--vfs-read-chunk-size 128M`, up from
today's `1M`. That is rclone's own default, and the app currently overrides it.
With 1 MiB first chunks, every new read position pays several Drive round trips
while the chunk size doubles up. With 128 MiB, one request streams everything
the player needs.

- First 8 MB: 2.1 s → 0.7 s.
- Byte-level seek: p50 1.25 s → 0.75 s, p90 1.6 s → 0.8 s.
- Sequential throughput: 32 → 51 MB/s.

Those three were measured in the same session. In IINA's player core (libmpv):

- Cold TTFF for files that start with their index (faststart MP4, MKV) drops
  from 1.8–2.8 s to about 1.0–1.1 s.
- Seek p50 1.7 s → 1.0 s, p90 3.3 s → 1.25 s.
- MP4s with the index (`moov`) at the end stay at about 1.9–2.1 s. They need a
  second Drive round trip to the end of the file, and no rclone flag removes it.

Nothing else measured (read-ahead, buffer size, chunk-size limit, parallel chunk
streams, `rclone serve http`, mpv cache options) beat that one change. Keep the
mount, and keep IINA's defaults.

## Setup

- rclone v1.76.0, `serve nfs` on 127.0.0.1 plus `mount_nfs` read-only. This is
  the same transport as production, without `actimeo=1,nonegnamecache`, which
  only affects attribute caching. Each cell starts a fresh rclone with its own
  empty cache dir.
- Player: IINA's bundled `libmpv.2.dylib`, driven headless (`vo=null`,
  `ao=null`) by `tool/stream_bench/mpvprobe.c`. This is the decoder and demuxer
  IINA uses, but with plain libmpv defaults, not the extra options IINA sets
  from its own settings. A cross-check with AVFoundation uses
  `probe.swift av`.
- Byte-level probes (`probe.swift raw|seq`) separate rclone behaviour from the
  player.
- Never writes to Drive. Never touches the production mount, its LaunchAgent,
  the live `rclone.conf` (a 0600 copy is used) or routing. Every run ends with a
  safety record, and all 4 runs passed: production mount unchanged, agent PID
  unchanged, conf mode unchanged, default route unchanged, temp dir removed.
- VPN on for every number below.

### Test videos

Picked by size, codec and box layout from the app's library index. Real names
stay out of the repo.

| V | container | codec | resolution | size | bitrate | index first |
|---|---|---|---|---|---|---|
| V1 | MP4 | H.264 | 1920×1080 | 201 MB | 2.7 Mbit/s | yes |
| V2 | MP4 | H.264 | 1920×1080 | 3.0 GB | 5.1 Mbit/s | yes |
| V3 | MP4 | H.264 | 2940×1912 | 521 MB | 60.7 Mbit/s | no |
| V4 | MP4 | H.264 | 3840×2160 | 1.7 GB | 30.4 Mbit/s | no |
| V5 | MKV | AV1 | – | 2.1 GB | 7.2 Mbit/s | no (cues at end) |
| V6 | MP4 | HEVC | 1920×1080 | 617 MB | 13.9 Mbit/s | no |

Library context (3,692 videos):

- Size: median 58 MB, p90 787 MB, p99 3.9 GB, largest 11.2 GB.
- Bitrate: median 1.9, p90 6.9, p99 62 Mbit/s.

## Method

- **TTFF cold**: mpv `loadfile` until the first frame (`playback-restart`), with
  a fresh rclone and an empty cache. The folder listing is warmed first and
  timed separately as `listMs`, so TTFF is the cost of the file alone.
- **TTFF warm**: same rclone and VFS cache, kernel NFS cache dropped by a
  remount. This is a re-watch from the rclone cache.
- **Seek**: keyframe seeks to 90 %, 50 %, 25 % and one random point, in
  descending order so no target sits in already-read data. Reported as p50/p90
  over videos × reps.
- **Raw**: first 1 MB and first 8 MB of the file, then 2 MB at each seek
  fraction. This proxies TTFF and seek without decoder noise, and was used for
  the one-variable sweep.
- **Throughput**: 10 s (and 60 s) of sequential 1 MiB reads from 10 % into V4.
  Headroom = MB/s × 8 ÷ bitrate. Over http, curl does the same read.
- Each plan runs interleaved: rep 1 of every line, then rep 2, then rep 3. That
  spreads link drift over all configs.
- The link varied a lot between sessions: the same baseline gave 1.8 s to first
  MB in session S1 and 1.0 s in S3. Compare rows within one session.
  - S1 = one-variable sweep (`plans/sweep.plan`)
  - S2 = player validation (`plans/validate.plan`)
  - S3 = chunk-streams combinations and http throughput (`plans/combo.plan`),
    with a baseline row re-measured in the same session
- Drive traffic metered by rclone's `core/stats`: S1+S2 34.5 GB, S3 10.2 GB.

## Baseline vs each variable vs the recommended line

Baseline = today's production flags (`macos_mount_controller.dart` defaults).
Each other row changes one flag. TTFF in this table is the raw "first 8 MB"
proxy. Player TTFF is in the next table.

All times in ms, VPN on. "Seek p50" and "Seek p90" are the raw 2 MB seek. The
"VPN off" cell holds two numbers (8 MB / MB/s) for the owner to fill.

| session | profile | flag change | 1st MB cold | 8 MB cold | 8 MB warm | Seek p50 | Seek p90 | MB/s (10 s) | headroom V4 / p99 | Drive MB / cell | VPN off |
|---|---|---|---|---|---|---|---|---|---|---|---|
| S1 | baseline | – | 1793 | 3926 | 33 | 2047 | 2531 | 12.6 | 3.3× / 1.6× | 91 | |
| S1 | c8M | chunk 8M | 1079 | 2323 | 36 | 1270 | 1636 | 19.0 | 5.0× / 2.5× | 85 | |
| S1 | c32M | chunk 32M | 1012 | 1187 | 34 | 1167 | 1304 | – | – | 92 | |
| S1 | c64M | chunk 64M | 969 | 1194 | 34 | 1120 | 1304 | – | – | 97 | |
| S1 | **c128M** | **chunk 128M** | 986 | 1154 | 36 | 1116 | 1217 | **29.1** | **7.7× / 3.8×** | 100 | |
| S1 | lim_off / 512M / 2G | chunk limit | – | – | – | – | – | 12.7 / 12.6 / 13.1 | ≈ baseline | 128–139 | |
| S1 | s4c8M | 4 streams × 8M | 1101 | 1428 | 35 | 1464 | 1888 | 15.9 | 4.2× | 107 | |
| S1 | s8c8M | 8 streams × 8M | 1480 | 2601 | 33 | 1839 | 2530 | 26.8 | 7.1× | 108 | |
| S1 | s16c4M | 16 streams × 4M | 1644 | 2272 | 60 | 2260 | 2879 | 27.6 | 7.3× | 136 | |
| S1 | ra0 | read-ahead 0 | 1760 | 3664 | 48 | 1977 | 2197 | – | – | 55 | |
| S1 | ra128M / 512M / 1G | read-ahead | ≈1770 | ≈3700 | ≈33 | ≈1990 | 2223–2778 | – | – | 174–212 | |
| S1 | buf64M | buffer 64M | 1846 | 3751 | 46 | 1976 | 2790 | 13.3 | 3.5× | 140 | |
| S1 | buf256M | buffer 256M | 1777 | 3728 | 32 | 2089 | 6419 | – | – | 180 | |
| S1 | writes | cache mode `writes` | timed out (120 s, ~4 MB read) | | | | | | | | |
| S3 | baseline | – | 1009 | 2112 | 31 | 1254 | 1611 | 31.9 | 8.4× / 4.1× | 89 / 315 (seq) | |
| S3 | c64M | chunk 64M | – | – | – | – | – | 42.1 | 11.1× | 407 (seq) | |
| S3 | s4c32M | 4 streams × 32M | 826 | 1657 | 32 | 1168 | 3046 | 48.3 | 12.7× | 101 / 468 | |
| S3 | s2c64M | 2 streams × 64M | 682 | 964 | 31 | 878 | 2907 | 46.8 | 12.3× | 97 / 458 | |
| S3 | **recommended** (c128M) | **chunk 128M** | **551** | **707** | 31 | **748** | **816** | **51.2** | **13.5× / 6.6×** | 101 / 484 | |
| S3 | recommended via `serve http` | – | – | – | – | – | – | 44.9 | 11.8× | 446 (seq) | |

The 60 s sequential read on V4 (S2) gave baseline 22.5 MB/s (p50, n=3) against
c128M 40.1 MB/s (n=2), with the largest gap between reads 1.8 s against 0.84 s.

### In the player (IINA's libmpv, S2, n = 3 reps per video)

All times in ms.

| profile | via | TTFF cold p50 | TTFF cold p90 | TTFF warm p50 | seek cold p50 | seek cold p90 | seek warm p50 | Drive MB / cell | VPN off: TTFF p50 / seek p50 |
|---|---|---|---|---|---|---|---|---|---|
| baseline | mount | 1929 | 2818 | 69 | 1732 | 3313 | 51 | 105 | |
| recommended (c128M) | mount | **1266** | **2174** | 144* | **1041** | **1251** | 53 | 119 | |
| recommended | serve http (V1, V4, V5, V6 only) | 1165 | 1899 | 31 | 1043 | 1241 | 54 | 164 | |

Cold TTFF p50 per video:

| profile | V1 | V2 | V3 | V4 | V5 | V6 |
|---|---|---|---|---|---|---|
| baseline, mount | 1803 | 2830 | 1887 | 2091 | 2802 | 1996 |
| c128M, mount | 994 | 1054 | 1931 | 2218 | 1144 | 1914 |
| c128M, http | 908 | – | – | 1823 | 1037 | 1902 |

- **Files with the index first (V1, V2, V5)** gain 0.8–1.8 s. They now open
  in about one Drive round trip.
- **MP4s with `moov` at the end (V3, V4, V6)** stay at about 2 s. The demuxer
  reads the header, jumps to the end for the index, and comes back: two round
  trips whatever the chunk size. AVFoundation shows the same thing (V1 1963 →
  1085 ms, V4 and V6 about 1.9–2.0 s in both).
- **Warm TTFF (\*)** is bimodal under both profiles. Most re-watches start in
  35–75 ms, but 11 of 36 mount runs took 0.66–1.3 s. All of them were on files
  whose index or cues sit at the end (V3–V6), under both profiles: about 30 % of
  those re-opens. Over http the same files were always 18–75 ms. The cause is
  not determined. Bytes fetched again during the warm pass do not explain it:
  fast http re-watches also fetched 22–88 MB. Because it shows up under both
  profiles, the 144 ms p50 against 69 ms is not a regression from the flag
  change.

## Mount vs `rclone serve http`

| | mount (NFS path) | serve http (URL to IINA) |
|---|---|---|
| TTFF cold p50, same 4 videos | 994 / 2218 / 1144 / 1914 | 908 / 1823 / 1037 / 1902 |
| Seek p50 / p90 | 1041 / 1251 | 1043 / 1241 |
| Throughput (10 s, S3) | 51.2 MB/s | 44.9 MB/s |
| Warm re-watch | from rclone cache | from rclone cache, a bit faster (no NFS layer) |

Over http, TTFF is 1–18 % faster per video. Seeks are the same and throughput
is a little lower.

To use http, the app would have to run and supervise a second rclone process
and hand IINA URLs instead of paths. IINA would then treat every file as remote,
and handles network URLs differently from local files. For example, its
thumbnail preview is configured separately for remote files. That difference
was not tested here.

The gain is not worth that. **Stay on the mount.**

## Recommended rclone flags

| flag | today | recommended | evidence |
|---|---|---|---|
| `--vfs-read-chunk-size` | 1M | **128M** | First 8 MB 2.1 → 0.7 s. Seek p50/p90 1.25/1.6 → 0.75/0.8 s. Throughput 32 → 51 MB/s (S3). Player TTFF on index-first files about −0.8 to −1.8 s. 32M and 64M reach similar first-byte times but lower throughput (64M: 42 MB/s). |
| `--vfs-read-chunk-size-limit` | 64M | keep 64M (any value ≤ 128M) | rclone ignores a limit that is not above the chunk size, so 128M chunks stay fixed. That is what was measured. Raising the limit did not help in S1 (12.6–13.1 MB/s, the same as baseline). |
| `--vfs-read-chunk-streams` | unset (0) | **leave unset** | 2×64M and 4×32M lost on first byte, 8 MB and seek p90 (2.9–3.0 s against 0.8 s), and did not beat 128M on throughput. S1 stream profiles were slower still. |
| `--vfs-read-ahead` | 16M | keep 16M | No effect on first byte or seek, from 0 up to 1G. Larger values only cost traffic (174–212 MB/cell against 91). `0` halves traffic but has not been tried under real playback, so it is not recommended. |
| `--buffer-size` | 16M | keep 16M | 64M and 256M: no gain, and seek p90 worse (2.8 s and 6.4 s). |
| `--vfs-cache-mode` | full | keep full | `writes` never finished a probe (two cells timed out at 120 s). Full mode is also what makes re-watch and warm seeks local (8 MB in about 31 ms, seeks about 7 ms). |
| `--vfs-cache-max-size` | 4G | **10G** (judgement, owner's call) | See the cache section below. |

Everything else (`--vfs-cache-min-free-space 10G`, `--vfs-cache-max-age 24h`,
`--vfs-cache-poll-interval 1m`, `--poll-interval 1m`, `--vfs-fast-fingerprint`)
stays as it is.

### Cache disk cost and eviction

What one viewing leaves in the VPN-on runs:

| activity | cache on disk |
|---|---|
| Open and four seeks | 90–210 MB |
| 10 s of 4K playback (V4) | 340–380 MB (550–590 MB with a 400 MiB mpv cache) |
| Reading 60 s straight | about 1.5 GB |

128M chunks add only about 10 % on open and seek (raw cells: 89 → 101 MB per
cell). During playback the cache holds roughly what was watched plus the
rclone read-ahead.

Eviction check, with a 200 MB cap and 400 MB read from V2:

- 391 MB was on disk right after the read, and 0 MB after the next cache poll.
  When over the cap, rclone evicts whole closed files, not just their oldest
  parts.
- Re-opening the start then fetched 9.5 MB from Drive again (first 8 MB in
  1.2 s instead of about 31 ms).

So re-watch from cache only works while recently played files fit under
`--vfs-cache-max-size`. Today's 4G holds about one p99 file (3.9 GB).

This Mac has about 45 GiB free. `10G` holds the p99 file twice or a dozen p90
files, and `--vfs-cache-min-free-space 10G` still protects the disk. Go higher
only if the owner has the space. This is a judgement from the measured eviction
behaviour and the library's size distribution, not a timed benchmark.

### Folder listing (first play from a folder; not a measured recommendation)

The harness timed the first `stat` of each file on a fresh rclone separately
from TTFF: p50 2.5 s, p90 6.0 s. Treat this as an upper bound for a cold
directory cache, because it also includes the new rclone's first Drive
connection.

In production a cold listing happens once per folder every `--dir-cache-time`
(15 min today). A longer value such as `24h` might remove some of that wait.
Two things would keep it correct:

- The app already calls `vfs/refresh` after its own operations.
- `--poll-interval 1m` picks up remote changes.

Neither the saving nor the staleness risk was measured, so this is only a
suggestion for later.

## mpv / IINA launch options

**Recommendation: none. Launch IINA with the mount path, as the app does now.**

- `sub-auto=no audio-file-auto=no cover-art-auto=no`: TTFF 1866 against
  1854 ms (V1, n=1). Once the folder is listed, the external-file scan costs
  nothing.
- `cache=yes demuxer-max-bytes=400MiB demuxer-readahead-secs=300` (V4, 10 s
  playback, n=3) against the default:
  - TTFF p50 2066 against 1993 ms (30–200 ms worse in every rep).
  - 1.6× the Drive traffic in the first 10 s (592 against 371 MB).
  - Zero stalls under both.
  - mpv's default already buffers about 42 s ahead on V4 (its 150 MiB demuxer
    cap), and rclone feeds at 7–13× V4's bitrate. A bigger demuxer cache only
    helps through outages longer than about 40 s.
- Not measured, because it needs IINA's GUI: IINA's seek-bar thumbnail
  previews. A mount path looks like a local file, so IINA builds thumbnails by
  decoding frames across the whole file, which means many Drive range reads
  that compete with playback. If seeking right after opening a large file feels
  slow, try turning off IINA's "Enable thumbnail preview" setting (in the
  settings pane that holds "Thumbnail Preview"). It is a preference, not a
  launch flag.

## What limits TTFF now

Each new read position costs one Drive round trip: about 0.5–1 s over this VPN,
measured as the first MB in 551–986 ms. With 128M chunks, an index-first file
needs one round trip and an index-at-end MP4 needs two. No rclone flag removes
the second.

The remaining lever is in the app, and was not measured: when an index-at-end
MP4 is selected, read its last few MB through the mount in the background, so
the index is already in the VFS cache when IINA opens the file.

## Open issue: one hang

One 60 s sequential read under c128M (S2) read 39 MB and then got no more data
until the 120 s probe timeout. That is 1 of 9 sequential runs with 128M chunks,
against 0 of 9 at baseline. It did not happen again in S3's 3 runs, and no log
was kept. The cause is unexplained. 128M is rclone's stock default, and 12
more cold cells on 128M in S3 ran without a failure, so this does not block the
change. It is still a named risk: watch for playback that freezes for minutes.

The harness now keeps the rclone log of any failed probe when `KEEP_LOGS=<dir>`
is set. Use a directory outside the repo, because the log contains file names.

## VPN off (owner to fill)

The VPN-off cells above are empty on purpose. The bench never changes routing,
so the owner has to turn the VPN off by hand. Then, from the repo root:

```sh
mkdir -p "$HOME/.cache"
BUDGET_GB=10 PICKS_FILE=$HOME/.cache/stream_bench_picks.tsv \
  tool/stream_bench/run_bench.sh off tool/stream_bench/plans/vpnoff.plan /tmp/sb-off.jsonl
python3 -I tool/stream_bench/summarize.py /tmp/sb-off.jsonl
```

- `vpnoff.plan` covers baseline against recommended in the raw, player and
  10 s sequential tables, plus http TTFF. It uses about 6 GB of Drive traffic
  with the VPN on, and probably more without it, because reads run faster.
- `plans/combo.plan` and `plans/validate.plan` reproduce the full S3 and S2
  tables. They cost about 10 GB and 18 GB.
- `PICKS_FILE` holds Drive paths. It is written 0600; keep it outside the repo.
  - On the first run the harness picks V1–V6 again from the library index,
    using the same deterministic query, so they match the VPN-on set as long
    as the library has not changed. That costs a few hundred MB of header
    reads.
  - Later runs reuse the picks file.
- A run resumes when re-run with the same out file. It stops when the out
  file's metered Drive bytes pass `BUDGET_GB`.
- Its last line is a safety record that must say `"pass":true`.
- Before trusting the column, check that summarize's "Test videos" table
  matches the one above.

## Harness

`tool/stream_bench/`:

- `run_bench.sh`: throwaway read-only rclone, plan runner, budget, safety check.
- `probe.swift`: raw, seq, AVFoundation and box-layout probes.
- `mpvprobe.c`: headless libmpv from IINA.
- `summarize.py`: tables, grouped by profile, transport, VPN and probe args.
- `plans/*.plan`: the plans above.

The JSONL output only labels videos V1–V6.
