# Agent guide

Glass Drive is a personal macOS app in Dart and Flutter. `README.md` has the requirements, layout and project rules; read its "Project rules" before touching file operations, the process lock or rclone configuration.

## Dart and Flutter

- No `dynamic` or untyped maps where a typed model or record fits.
- Never silence a lint with `// ignore:` or `// ignore_for_file:`, and never weaken `analysis_options.yaml`, to make a check pass.
- Never swallow errors with an empty `catch`; log or surface the failure.
- Keep `build()` pure and light: `const` constructors, narrow rebuild scopes.
- No synchronous SQLite, heavy JSON or tree parsing, or blocking disk I/O on the UI isolate.
- Dispose or cancel every `StreamSubscription`, `Timer`, `FocusNode`, `AnimationController` and `ScrollController`. Guard every `BuildContext` use after an `await` with `context.mounted`.
- Gate ambient tickers with `TickerMode` or window activity, so idle CPU stays near 0%.
- No `Opacity` over large static subtrees.
- Atomic file writes flush to disk before renaming over the target.

## Swift (`macos/Runner`)

- `NSWindow`, `NSScreen` and AppKit view updates stay on the main thread.
- `[weak self]` in `NotificationCenter` observers, and remove the observers.
- Clamp restored window frames to the `visibleFrame` of the current `NSScreen.screens`.
- Do not regress the glass and vibrancy views, the transparent full-size titlebar, traffic-light alignment, Dock reopen or `⌘Q` termination.

## Checks

The same gate as `.github/workflows/flutter.yml` and `tool/hooks/pre-push`:

```sh
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze
flutter test test tool/drive_e2e/drive_e2e_test.dart tool/perf/frame_stats_test.dart
```

- UI change: pixel goldens are tag-skipped, so also run `flutter test --run-skipped test/ui/golden` on macOS. Regenerate only on intent, with `--update-goldens`.
- Change under `macos/`: `flutter build macos --debug --config-only`, then `xcodebuild test -workspace macos/Runner.xcworkspace -scheme Runner -destination 'platform=macOS,arch=arm64'`.
- Builds target Apple Silicon (`arm64`) only (`ARCHS = arm64`, `EXCLUDED_ARCHS = x86_64`); universal/`x86_64` builds are out of scope.
- `tool/launch-smoke.sh` launches the real app and refuses to run while Glass Drive is open. Do not quit the user's running app to run it.
- Pre-push: `tool/hooks/pre-push` runs `dart format` and `flutter analyze` on every push; `GLASS_DRIVE_FULL_GATE=1 git push` runs the full suite (plus a release build and arm64 `xcodebuild test` when the push touches `macos/`).

## Dependencies

- `flutter pub get --enforce-lockfile`; commit `pubspec.lock` with any `pubspec.yaml` change.
- No CocoaPods. macOS plugins use Flutter Swift Package Manager.
