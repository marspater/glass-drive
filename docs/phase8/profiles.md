# Rclone profiles (Phase 8)

Four presets plus Custom, defined by `RcloneProfile` in
`lib/core/models/drive_models.dart`. Nothing extra is stored: the profile name
is the first preset whose tunable fields match the saved settings, otherwise
Custom. Balanced equals `RcloneBackendSettings.defaults()`.

Evidence tags: **[S]** measured in `docs/phase2/streaming.md`, **[U]**
unmeasured (the benchmark below records it), **[J]** judgement call.

| field | Balanced | Performance | Low resource | Limited bandwidth |
|---|---|---|---|---|
| vfs-read-chunk-size | 128M [S] | 128M [S] | 32M [S] (first byte equal, throughput lower) | 128M [S] |
| vfs-read-chunk-streams | 0 [S] | 0 [S] | 0 | 0 |
| vfs-read-ahead / buffer-size | 16M / 16M [S] | 16M / 16M [S] | 16M / 8M [U] | 16M / 16M [S] |
| vfs-read-chunk-size-limit | 64M [S] | 64M | 64M | 64M |
| dir-cache-time | 24h [J] (poll-interval 1m reports Drive changes) | 24h | 24h | 24h |
| vfs-cache-max-size / max-age | 10G / 24h [S] | 10G / 24h [J] | 2G / 24h [J] | 20G / 72h [J] |
| multi-thread-streams | 8 | 8 [U] | 2 [U] | 4 [U] |
| transfer cap (maxConcurrentDownloads) | 2 | 3 [U] | 1 | 1 |
| thumbSyncConcurrency | 16 | 16 | 4 [J] | 8 [J] |
| drive-chunk-size (upload) | 8M | 32M [U] (memory is chunk x uploads) | 8M | 8M |
| bwlimit | off | off | off | `2M:8M` [S] (8 MB/s covers the library's p99 bitrate of 62 Mbit/s) |

All profiles keep rclone's defaults for tpslimit 0, drive-pacer-min-sleep
100ms, timeout 5m, contimeout 1m, retries 3, low-level-retries 10, HTTP/2 off
and log level NOTICE. `--timeout 60s --contimeout 15s` stays out until a toggle
test shows faster recovery and the stream benchmark shows no regression.

Performance cannot regress streaming: its read-side flags are identical to
Balanced (asserted by a test), so it only changes transfer settings. Limited
bandwidth's bwlimit also slows playback and seeks on the mount.

## Benchmark (owner runs it; idle Mac, VPN on first)

Headless, no window, read-only against the real remote through throwaway
rclone instances. It never touches `~/RcloneDrive`, the LaunchAgent or the live
`rclone.conf`. Uploads are not benchmarked (they write to Drive).

```sh
cd <repo>
mkdir -p ~/bench-scratch                     # outside the repo; holds Drive paths
dart tool/profile_bench/emit_plan.dart > ~/bench-scratch/profiles.plan
# Optional: pin V1 to a known file instead of the automatic pick.
# export BENCH_FILE='relative/path/in/remote.mp4'
export PICKS_FILE=~/bench-scratch/picks.tsv  # written 0600, delete when done
BUDGET_GB=15 tool/stream_bench/run_bench.sh on \
  ~/bench-scratch/profiles.plan ~/bench-scratch/profiles-vpn-on.jsonl
python3 -I tool/stream_bench/summarize.py ~/bench-scratch/profiles-vpn-on.jsonl
rm -f ~/bench-scratch/picks.tsv
```

The plan is: raw V1,V4 x3, seq V4 x3 for 10 s, and `dl` V1 x3 (a read-only
`rclone copyto` using the profile's `--multi-thread-streams`, with
`--multi-thread-cutoff 1M` so a 100-400 MB file really goes multi-stream),
interleaved across reps. VPN-off runs use the same command with label `off`.

Pass gate: Performance's raw and seq numbers stay within session noise of
Balanced. Limited bandwidth is expected to be slower by design (bwlimit).

## Results

Run on 27 Nov 2026, VPN on, idle Mac: raw V1,V4 x3 (n = 6 per profile),
seq V4 x3 for 10 s (n = 3). Times are ms unless stated, p50 over videos x reps.
Drive traffic metered by rclone `core/stats` was 10.4 GB, inside the 15 GB
budget; the safety record passed (budget not aborted, production mount,
LaunchAgent PID, live config mode and default route all unchanged, temp dir
removed).

**dl results are missing.** All twelve `dl` cells failed with `prof: parameter
not set`: in `run_dl`, `local ... all=(${(z)$(profile_flags $prof)})` expanded
`$prof` in the same statement that assigns it, which zsh `set -u` rejects. The
assignment is now a separate statement in `tool/stream_bench/run_bench.sh`
(checked with `zsh -n` and by reading the code path; the benchmark was not
re-run). Transfer-only settings (multi-thread-streams, transfer cap,
drive-chunk-size) are therefore still unmeasured [U]; re-run the `dl` cells to
fill them.

### Raw (mount via NFS)

| profile | 1 MB cold | 8 MB cold | 2 MB seek cold p50 | 2 MB seek cold p90 | 8 MB warm | 2 MB seek warm p50 | Drive MB/cell |
|---|---|---|---|---|---|---|---|
| balanced | 536 | 652 | 652 | 1232 | 34.0 | 9.05 | 103 |
| performance | 542 | 682 | 644 | 974 | 31.7 | 8.25 | 102 |
| low_resource | 520 | 648 | 655 | 839 | 39.2 | 8.50 | 100 |
| limited_bandwidth | 527 | 1066 | 3335 | 4349 | 31.6 | 7.60 | 98 |

### Sequential read (cold, V4, 10 s)

| profile | MB/s cold p50 | MB/s cold min | headroom cold | max gap ms cold | MB/s warm p50 | Drive MB/cell |
|---|---|---|---|---|---|---|
| balanced | 60.7 | 39.2 | 16.0 | 540 | 150 | 570 |
| performance | 65.2 | 63.6 | 17.2 | 536 | 258 | 668 |
| low_resource | 48.7 | 45.8 | 12.8 | 511 | 194 | 501 |
| limited_bandwidth | 8.30 | 8.30 | 2.18 | 510 | 257 | 92 |

### Interpretation

- **Performance vs Balanced.** Raw is within noise: 1 MB cold 542 vs 536, 8 MB
  cold 682 vs 652, 2 MB seek cold p50 644 vs 652, and the cold p90 is lower
  (974 vs 1232). Sequential cold is 65 vs 61 MB/s, with a higher minimum
  (63.6 vs 39.2, so Balanced had one slow rep). With n = 3 the 4 MB/s gap is
  not a real win either way. This is expected: the read-side flags are
  identical, so Performance can only differ on transfers (not measured yet).
- **Low resource.** Raw is unchanged (first byte 520, seek p50 655, p90 839).
  Sequential cold drops to 49 MB/s (about 20% below Balanced) with less
  headroom (12.8 vs 16.0), the cost of the 8M buffer and 2 vs 8 streams. Still
  well above the library's p99 bitrate of 8 MB/s.
- **Limited bandwidth.** Slower by design: 8.3 MB/s sequential, matching the
  `2M:8M` limit, using 92 MB per cell instead of about 570. 1 MB cold is
  unchanged (527) but the 8 MB read takes 1066 ms and a seek takes 3.3 s p50 /
  4.3 s p90, so seeking on the mount is visibly slower. Sequential headroom
  over V4's bitrate (30.4 Mbit/s) is 2.2x versus 16x on Balanced.
- **Pass gate.** Holds: Performance is within session noise of Balanced on raw
  (all cold cells within about 5%, p90 better) and on seq (65 vs 61 MB/s,
  cold min better). Caveat: only V1/V4 raw and V4 seq were run, and `dl` is
  outstanding.
