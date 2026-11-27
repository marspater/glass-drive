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

Not run yet. Fill in from the idle run: per profile, raw first-byte and seek
p50/p90, seq MB/s, dl MB/s, Drive bytes used, and the safety record line.
