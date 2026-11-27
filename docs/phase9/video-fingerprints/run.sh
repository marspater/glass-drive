#!/bin/sh
# Reruns the video-fingerprint measurements. No network, no writes to the live library.
# Output is counts, sizes and timings only. Usage: sh run.sh [work dir]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
w=${1:-$(mktemp -d)}; mkdir -p "$w"
app="$HOME/Library/Application Support/DriveGallery"
sqlite3 "file:$app/library.db?immutable=1" "VACUUM INTO '$w/lib.db'"
q="FROM files WHERE in_my_drive=1 AND trashed=0 AND mime_type LIKE 'video/%'"
sqlite3 -separator ' ' "$w/lib.db" "SELECT id, COALESCE(NULLIF(md5,''),'-') $q" > "$w/ids.txt"
sqlite3 -separator ' ' "$w/lib.db" "SELECT id, COALESCE(NULLIF(md5,''),'-'), size $q" > "$w/sz.txt"
sqlite3 -separator ' ' "$w/lib.db" "SELECT id, COALESCE(NULLIF(md5,''),'-'), size, duration_ms, width, height $q" > "$w/rows.txt"
for s in hashbench candidates metadata framebench; do swiftc -O "$here/$s.swift" -o "$w/$s"; done
echo "== traffic model (project.sql)"; sqlite3 -header "$w/lib.db" < "$here/project.sql"
echo "== exact md5 copies"; sqlite3 "$w/lib.db" "WITH g AS (SELECT md5, COUNT(*) n, MAX(size) s $q AND md5 <> '' GROUP BY md5 HAVING n > 1) SELECT COUNT(*) groups, SUM(n) videos, ROUND(SUM(s*(n-1))/1e9,1) redundant_gb FROM g"
echo "== hashbench"; "$w/hashbench" "$w/ids.txt" "$app/thumbs"
echo "== candidates"; "$w/candidates" "$w/sz.txt" "$app/thumbs"
echo "== metadata"; "$w/metadata" "$w/rows.txt" "$app/thumbs"
echo "== framebench (synthetic local files)"
"$w/framebench" 1920 1080 avc1 "$w/a.mov"; "$w/framebench" 1920 1080 hvc1 "$w/b.mov"; "$w/framebench" 3840 2160 hvc1 "$w/c.mov"
