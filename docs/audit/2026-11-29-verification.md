# Audit remediation: verification record (2026-11-29)

Branch `codebase_audit_and_remediation` incorporates both SonarQube commits through `main` at `8c45b05`. It also ports pull request #26 (optical edge fixes, backend ownership lock, live account-change rejection).

## Run locally on this branch

| Check | Result |
|---|---|
| `flutter analyze --no-pub` | no issues |
| `dart format --set-exit-if-changed lib test integration_test` | clean |
| `flutter test --no-pub` | 771 passed, 1 skipped (`GD_REAL_DB` not set), 0 failed |
| `flutter build macos --debug --no-pub` | debug app built successfully |
| Swift | type-checked with and without `DEBUG`; compiled by the debug build |

## Not verified

These need the app on screen and were not done:

- Glass appearance in the running app. The single-material glass was judged on headless renders only (popover and toolbar over a striped and a file-grid backdrop). Drop shadow, pointer highlight, the native sidebar glass and Display P3 are not in those renders.
- On-screen frame pacing. Widget tests cover static list rows and the favorite pop's animation lifecycle.
- Live VoiceOver. Widget tests verify checked state and labels on the actionable nodes for “Apply to all” and “Notify people”.
- The backend ownership lock with two installed builds, the three thumbnail queues under a stalled mount, and the 3 s drag-start timeout: compiled, not exercised.
- `macos/RunnerTests`: not run under Xcode.

## Final-review fixes

- Keyboard focus updates the browser's selection focus in folder cards, grid cards and list rows. Tabbing within an existing selection keeps its members selected.
- Arrow keys, Home and End move keyboard focus with the active browser tab.
- List rows use static hover and selection styling. The grid favorite pop creates its spring controller when triggered and disposes it after the animation or cancellation.
- “Apply to all” and “Notify people” expose checked state on their existing actionable semantics nodes.
- Settings disables Restart / Remount during mount and settings operations. An overlapping restart request is ignored before it can enter the mount queue.
- A hash worker that crashes or exits unexpectedly makes the verification task retryable. Tests also cover successful digest calculation.
- Dismissing the thumbnail sheet cancels candidate sampling immediately. Any native frame request already in flight can finish, and its unused result is discarded.

## Other known gaps

- No accessibility guideline test file (dropped by decision).
- Skeleton-to-content fade and the grid/list swap animation are not implemented; they need frame measurement first.
- The shader shape is a rounded rectangle, not the app's superellipse.
- The sidebar folder list is shorter than one row at 480x360 with 2.0x text.
- `pickFilesForUpload` remains in the platform bridge with no callers.
