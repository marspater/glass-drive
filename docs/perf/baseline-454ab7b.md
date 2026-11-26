# Perf baseline: 454ab7b (design-system merge)

Status: **partial**. The synthetic benchmark rests on 3 runs and misses its own stability gate. The real-app baseline was **not measured**: the run was stopped before any real-library launch because the benchmark windows kept opening over the owner's work.

## Setup

| | |
|---|---|
| Machine | MacBook Air M5, macOS 27.2.1, built-in display 60 Hz, on AC power, Low Power Mode off |
| Toolchain | Flutter 3.50.1 (stable, ae9b586f34) |
| Revision | `454ab7b` exported with `git archive` into a scratch dir. Only the harness was overlaid: `integration_test/`, `test_driver/`, `tool/perf/`, the dev dependencies, `perf_marks.dart` and its 3 calls (applied as a patch). |
| Mode | `flutter drive --profile -d macos`. `flutter test` has no `--profile` flag on 3.50.1, so it cannot run this benchmark. |
| Window | 1320 x 840 logical, DPR 2.0, 60 Hz (recorded in each JSON) |
| Background load | Load average about 4–5. IINA was playing video (about 44% CPU), and other agents were working in the repo. |

## Method (synthetic benchmark)

`integration_test/scroll_benchmark_test.dart` boots the real `DriveGlassApp` tree with:

- `FakeDriveLibraryService` and `FakeMountController` from `test/ui/fakes.dart`.
- The real `MacosHostBridge`.
- A deterministic library: 3 root videos and 7 root folders. One folder holds 2,074 videos (the size of the real largest folder) and the other six hold 40 each, for 2,317 videos in total.
- Local 480x360 JPEG thumbnails (24 distinct images made with `sips`, about the size of the real thumbnails), stored in `$TMPDIR`. No network, Drive or DB is used.

Frames come from the engine's vsync (`benchmarkLive` frame policy). Timings come from `SchedulerBinding.addTimingsCallback` and are drained after each scenario.

The script runs these scenarios in order:

1. **boot:** `pumpWidget` until the first root grid has painted.
2. **folder_open:** tap the 2,074-item folder card.
3. One untimed warm-up cycle.
4. **scroll:** 5 timed cycles of 3 flings down and 3 flings up. Each fling covers 900 px at 3000 px/s with synthetic pointer timestamps, so the distance is the same every run.
5. **back:** tap the "My Drive" breadcrumb.
6. **search:** type `sunset` through the debounced path (465 hits).
7. **slider:** drag the thumbnail-size slider from min to max and back, 1.5 s each way.

How the numbers are defined:

- `frame` = max(build, raster) for each frame.
- `>16.7 ms` = frames where build or raster went over budget.
- Percentiles use nearest rank.
- Spread = (max − min) / median across runs.
- The gate metric is `scroll.frame.p90`.

## Results: synthetic, median of 3 runs (spread)

Times are in ms.

| Scenario | Frames | Build p50 / p90 / p99 / max | Raster p50 / p90 / p99 / max | Frame p90 (spread) | >16.7 ms |
|---|---|---|---|---|---|
| boot | 15 | 3.05 / 7.20 / 16.20 / 16.20 | 0.91 / 7.04 / 10.92 / 10.92 | 7.84 (44%) | 0% |
| folder_open | 15 | 0.71 / 1.74 / 20.82 / 20.82 | 1.46 / 4.96 / 7.74 / 7.74 | 7.74 (173%) | 6.7% |
| scroll | 1863 | 0.56 / 1.89 / 3.61 / 6.03 | 1.19 / 1.66 / 2.59 / 5.07 | **2.21 (25.3%)** | 0% |
| back | 14 | 0.60 / 1.55 / 8.85 / 8.85 | 1.58 / 4.07 / 7.60 / 7.60 | 7.60 (68%) | 0% |
| search | 27 | 0.71 / 1.60 / 16.98 / 16.98 | 1.24 / 2.35 / 6.83 / 6.83 | 5.18 (56%) | 3.6% |
| slider | 214 | 1.92 / 3.23 / 6.43 / 17.83 | 0.92 / 2.21 / 3.26 / 3.62 | 3.53 (9.9%) | 0.5% |

| Latency / memory | Median | Min–max | Spread |
|---|---|---|---|
| First grid (pumpWidget to painted root grid; in-process, not a process cold start) | 55.1 ms | 44.8–56.3 | 21% |
| Open 2,074-item folder (tap to painted grid) | 27.6 ms | 18.2–28.2 | 36% |
| Back to root (tap to painted grid) | 22.0 ms | 8.6–23.8 | 69% |
| Search (text entered to painted results; includes the 160 ms debounce) | 196.6 ms | 190.4–212.6 | 11% |
| RSS at end / max RSS | 200 / 245 MB | 197–203 / 227–255 | 3% / 11% |

**Gate: FAIL.** The per-run `scroll.frame.p90` values were 2.58, 2.21 and 2.02 ms, a 25.3% spread against the 10% limit.

Earlier tuning rounds, with their JSONs not kept:

- 3 timed cycles with a 1-fling warm-up: 17.8% spread.
- 5 cycles with a full warm-up cycle: 45.1% spread. In one of those runs, flutter drive logged "Failed to foreground app".

Shift between runs is larger than the within-run noise. Per-cycle p90s are stored in each JSON under `scroll_cycle_frame_p90`. The whole distribution moves between runs (p50 ranges 1.09–1.26 ms), which points to system state rather than the app:

- whether the window was frontmost or occluded,
- CPU clock state,
- background load.

At about 2 ms per frame, a 0.3 ms shift is already more than 10%.

Raw data is in `docs/perf/raw/synthetic-454ab7b-*.json`. These three runs used forced self-activation, which is now opt-in as `ACTIVATE=1`.

## Real-app baseline: not measured

None of these were captured:

- cold start to first grid
- root folder load
- largest-folder (2,074 items) load
- search latency
- memory steady/peak
- idle CPU

The harness for them exists but **has never been run**:

- `integration_test/real_library_benchmark_test.dart` runs the same script against a temp copy of `library.db` and reads thumbnails in place. It refuses to start if `autoSyncOnLaunch` is on. It never submits a search, so it does not write search history.
- The `GD_PERF=1` perf marks (`main`, `first_grid`, `query ms=… n=…` in `~/Library/Logs/glass-drive.log`) are in place. They were never collected.
- No cold-start or idle-CPU launcher script was written.

The real library was touched only read-only: a `sqlite3 -readonly` count query and a size check on the thumbnails, used to shape the synthetic data. That check found:

- 3,694 videos
- 11 root folders
- largest folder: 2,074 videos
- thumbnails: 480x360 JPEG, about 23 KB each

## Observations (synthetic, 454ab7b)

1. **Swapping in new results costs one long UI-thread frame.**
   - Opening the folder hit a max build of 11–22 ms, and search hit 17–32 ms. That is the single frame that rebuilds the grid after a query returns.
   - These are the only scenarios that go over budget besides the slider.
   - The bottleneck is build, not raster.
2. **Slider drags are build-bound.**
   - Build p50 is 1.9 ms against 0.9 ms for raster, and the build max is 11–26 ms, from relayout on every drag tick.
   - This was the most stable scenario (9.9% spread on frame p90).
3. **Boot raster.**
   - The first frames show raster p90 around 7 ms and a raster max near 11 ms, about 10x steady-state scroll raster. This is likely first-use work on the blur and glass layers plus first image uploads.
   - Steady fling scrolling over 2,074 items is cheap on this machine: raster p50 1.2 ms, nothing over budget.

## Limitations

- **Native glass is off under any test binding.** `MacosHostBridge` disables its `AppKitView` glass when the binding's type name contains "Test", and renders the `BackdropFilter` fallback instead. Raster numbers therefore exclude NSGlassEffectView. They still include the Impeller blur that the real in-window chrome also uses.
- **The library is in memory.** The fake reports a fixed 4 ms query time, so the folder-open and search latencies leave out SQLite cost.
- **Fixed conditions.** Theme is forced to dark. The window is whatever size the Runner opens at, which is recorded in the JSON.
- **The window opens on screen.** flutter drive cannot run the app hidden, so the benchmark should only run on an idle Mac, with the window unoccluded.

## Reproduce

```sh
tool/perf/run_benchmark.sh            # one pass -> build/perf/<timestamp>.json + summary
tool/perf/run_benchmark.sh 3          # three passes + spread gate (idle Mac only)
dart run tool/perf/spread.dart docs/perf/raw/*.json
```

## Gate decision (orchestrator)

Scroll p90 sits near 2 ms, about 12% of the 16.7 ms budget, so a 0.3 ms machine-level shift already breaks a 10% relative gate. Later phases compare against this baseline on budget-relative metrics: share of frames over 16.7 ms (0% in every run), build and raster p99, and slider frame p90 (9.9% spread). The 3-pass scroll gate and the real-app baseline are re-run when the Mac has been idle for 5 minutes; `run_benchmark.sh` now refuses to launch otherwise (`FORCE=1` overrides).
