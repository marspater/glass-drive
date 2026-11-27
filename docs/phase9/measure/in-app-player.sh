#!/bin/sh
# Phase 9 in-app player measurements. Reads a VACUUM INTO copy of library.db; prints counts only.
# Usage: sh docs/phase9/measure/in-app-player.sh [scratch dir, default $TMPDIR]
set -e
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-${TMPDIR:-/tmp}}
db="$out/in-app-player-lib.db"
rm -f "$db"
sqlite3 "file:$HOME/Library/Application Support/DriveGallery/library.db?immutable=1" "VACUUM INTO '$db'"
sqlite3 "$db" < "$here/in-app-player.sql"
# Player binary cost: IINA's bundled libmpv stack against the Release app.
du -ch /Applications/IINA.app/Contents/Frameworks/libmpv* /Applications/IINA.app/Contents/Frameworks/libav* \
  /Applications/IINA.app/Contents/Frameworks/libsw* 2>/dev/null | tail -1
du -sh "$here/../../../build/macos/Build/Products/Release/Glass Drive.app" 2>/dev/null || true
