#!/bin/sh
# Render or verify Glass Drive's golden matrix (see test/goldens/golden_matrix.dart).
#
#   tool/goldens/goldens.sh                 verify every baseline
#   tool/goldens/goldens.sh --update        rewrite the baselines after an intended change
#   tool/goldens/goldens.sh surfaces_test   verify one file
#
# Baselines are macOS renders: the app targets macOS, and a Linux runner
# composites them differently, so this refuses to produce a second truth there.
set -e
cd "$(git rev-parse --show-toplevel)"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "goldens: baselines are macOS renders; run this on a Mac." >&2
  exit 1
fi

if [ "$1" = "--update" ]; then
  shift
  set -- --update-goldens "$@"
fi

exec flutter test "$@" test/goldens
