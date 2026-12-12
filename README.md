# Glass Drive

A personal macOS app, written in Dart and Flutter: a visual browser, streamer and fast downloader for a Google Drive mounted through rclone.

Google Drive's power, macOS Liquid Glass craft.

## Requirements

- macOS 27
- Xcode 27
- Flutter 3.50.3, Dart 3.14
- rclone at `/opt/homebrew/bin/rclone`, with the Drive remote configured in `~/.config/rclone/rclone.conf`
- IINA (optional, for playback)

## Build and run

`pubspec.yaml` requires Flutter 3.50.3 or newer, and the SDK on `PATH` may be older. The pinned SDK lives at `~/flutter-3.50.3`; put it first for every command in this repo:

```sh
export PATH="$HOME/flutter-3.50.3/bin:$PATH"   # or prefix each command below

flutter pub get
flutter run -d macos        # debug run
flutter build macos         # release build
```

Without it, `pub get`, `flutter analyze` and the pre-push gate fail version solving rather than running.

## Tests

```sh
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze
flutter test
```

A local pre-push gate lives in `tool/hooks/pre-push` and picks up the pinned SDK itself when the `flutter` on `PATH` is older than `pubspec.yaml` requires. Every push runs `dart format` and `flutter analyze`; the full suite, plus a release build and arm64 `xcodebuild test` when the push touches `macos/`, runs on the one push before a PR is called ready:

```sh
GLASS_DRIVE_FULL_GATE=1 git push
```

The gate prints how long it took, so a slow one shows up rather than being guessed at. Enable it once per clone (a symlink, so a global `core.hooksPath` that chains to `.git/hooks` keeps working):

```sh
ln -sf ../../tool/hooks/pre-push .git/hooks/pre-push
```

To skip it for a single push, use git's own bypass: `git push --no-verify`.

## Project rules

- No CocoaPods. macOS plugins use Flutter Swift Package Manager.
- App Sandbox is disabled. This is a personal app and it needs `rclone.conf`, `~/RcloneDrive` and `~/Library/Application Support/DriveGallery/`.
- Checks run locally in the pre-push hook and on GitHub Actions (`.github/workflows`), which runs the same format, analyze and test gate.
- File operations go to the Trash only. Nothing is permanently deleted.
- Production and `.dev` builds share the library, journal and rclone backend. Only one may run at a time; the process lock is a safety gate, not separate dev state. Quit production before starting the dev build. Update both installed builds before relying on the gate.
- Live changes of Drive remote or rclone configuration path are rejected once file services are attached. A different account requires an isolated library, task journal and mount configuration; editing the active rclone configuration outside the app is not a supported account-switch procedure. Reset to defaults keeps the current remote and configuration path.

## Layout

- `lib/core`: logging, models, platform bridges (macOS mount and host), services
- `lib/data`: library database, Drive sync, rclone config and downloader
- `lib/ui`: app shell, state, theme, widgets and utils
- `lib/main.dart`: app entry point
- `macos/Runner`: macOS host app, entitlements and Swift plugin glue
- `tool/hooks`: local git hooks
