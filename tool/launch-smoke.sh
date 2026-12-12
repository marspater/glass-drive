#!/bin/bash
# On-demand launch smoke test: builds the app and runs
# integration_test/launch_smoke_test.dart against a real window.
#
#   tool/launch-smoke.sh
#
# It opens a window, so it is never part of the push gate: ask for a quiet
# moment on the Mac first, and never point it at an installed instance.
set -euo pipefail

cd "$(dirname "$0")/.."

if pgrep -x 'Glass Drive' >/dev/null; then
  echo 'error: Glass Drive is running; quit it before a smoke launch.' >&2
  exit 1
fi

export PATH=/Users/marspater/flutter-3.50.3/bin:$PATH

# The test asserts the derived default frame, so the stored one is set aside
# for the run and put back afterwards, whatever the outcome.
domain=com.marspater.driveGlass
frame_key=GlassDriveWindowFrame
stored_frame=$(defaults read "$domain" "$frame_key" 2>/dev/null || true)
restore_frame() {
  if [ -n "$stored_frame" ]; then
    defaults write "$domain" "$frame_key" -string "$stored_frame"
  else
    defaults delete "$domain" "$frame_key" 2>/dev/null || true
  fi
}
trap restore_frame EXIT
defaults delete "$domain" "$frame_key" 2>/dev/null || true

flutter pub get
flutter test integration_test/launch_smoke_test.dart -d macos "$@"
