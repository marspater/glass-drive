# Audit remediation: verification record (2026-11-29)

Branch `codebase_audit_and_remediation`, based on `856a08d`. It finishes the 2026-11-29 audit remediation and ports pull request #26 (optical edge fixes, backend ownership lock, live account-change rejection).

## Run locally on this branch

| Check | Result |
|---|---|
| `flutter analyze --no-pub` | no issues |
| `dart format --set-exit-if-changed lib test integration_test` | clean |
| `flutter test --no-pub` | 759 passed, 1 skipped (`GD_REAL_DB` not set), 0 failed |
| `flutter build macos --debug` | builds; not launched |
| Swift | type-checked with and without `DEBUG`; compiled by the debug build |

## Not verified

These need the app on screen and were not done:

- Glass appearance in the running app. The single-material glass was judged on headless renders only (popover and toolbar over a striped and a file-grid backdrop). Drop shadow, pointer highlight, the native sidebar glass and Display P3 are not in those renders.
- Frame pacing. One blur pass was removed from the glass, and list rows and grid cards gained per-item animation (see Known gaps); no on-screen frame timing was measured for either.
- VoiceOver. Every labelled control is now its own semantics node; this is covered by widget tests, not by VoiceOver on a Mac.
- The backend ownership lock with two installed builds, the three thumbnail queues under a stalled mount, and the 3 s drag-start timeout: compiled, not exercised.
- `macos/RunnerTests`: not run under Xcode.

## Known gaps

Open findings from the final review, not yet fixed:

- Tab onto a folder card, or onto a card that is already selected, does not move the selection focus, so Return can open a different item than the one with keyboard focus.
- Tab strip: Left/Right selects the next tab but keyboard focus stays on the old pill.
- List rows use `AnimatedContainer` and grid cards hold a spring controller at rest; frame cost on the scroll path is unmeasured.
- "Apply to all" (conflict dialog) and "Notify people" (share sheet) do not report their checked state to VoiceOver.
- Restart/Remount stays enabled during Apply & Remount.
- The content-hash worker isolate has no error or exit handling.
- The thumbnail candidate loop keeps extracting frames after the sheet closes.

Other gaps:

- No accessibility guideline test file (dropped by decision).
- Skeleton-to-content fade and the grid/list swap animation are not implemented; they need frame measurement first.
- The shader shape is a rounded rectangle, not the app's superellipse.
- The sidebar folder list is shorter than one row at 480x360 with 2.0x text.
- `pickFilesForUpload` remains in the platform bridge with no callers.
