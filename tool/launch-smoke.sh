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

flutter pub get
flutter test integration_test/launch_smoke_test.dart -d macos "$@"
