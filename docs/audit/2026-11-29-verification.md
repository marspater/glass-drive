# Rendering and backend safety verification

This change fixes source-level issues identified in the 2026-11-29 audit.
The native ownership gate deliberately disables side-by-side production/dev
runs until the task journal, recovery state and backend have real isolation.
It does not protect against arbitrary external rclone commands or an older
build started *after* a newer one. Upgrade both builds before testing.

## Required local checks before merging

- `flutter analyze`
- `flutter test` (including spring motion and app-state audit tests)
- `flutter build macos`
- Launch production, then dev; dev must refuse before initializing Flutter.
  Reverse the order, then quit the owner and verify the other can launch.
  Repeat with queued tasks against a disposable test remote, never live files.
- Attempt to change the remote and config path with file services attached;
  verify that no remount occurs and the original settings are retained.
- Verify ordinary non-identity settings still apply.
- Enable Reduce Motion during an active hover/press/scale animation.

## Native optical acceptance (not covered by paint-shader tests)

Use the actual macOS app with a striped, high-contrast backdrop. Capture
24/32/48/80/200 logical-pixel surfaces, with and without the native sidebar,
at 1x and 2x DPR where available. Check both appearances, translucent window
regions, overlapping HUD/sheets/toolbars, resized windows and animation
frames. Assert interior contrast suppression, known refraction displacement
and shadow continuity. Compare plain frost, production and RT variants
using the existing perf harness after removing native view interference.
Record P50/P95/P99 UI and raster frame times, dropped frames, hardware and
refresh rate. The default 6px pre-blur stays unchanged.

## Deferred

This is not a full account-switch implementation, nor a complete native
render acceptance harness. Physical internal reflection, full color-space
management, offscreen animation shadow continuity, synchronous database
contention and normalized replacement metadata still need targeted work
and runtime verification. No new performance numbers are claimed.
