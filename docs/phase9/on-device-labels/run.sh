#!/bin/sh
# Reruns the on-device label measurements. No network, no writes to the live library.
# Output is counts and timings only. Usage: sh run.sh [work dir] [full passes, default 3]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
w=${1:-$(mktemp -d)}; mkdir -p "$w"; passes=${2:-3}
app="$HOME/Library/Application Support/DriveGallery"
sqlite3 "file:$app/library.db?immutable=1" "VACUUM INTO '$w/lib.db'"
sqlite3 -separator "$(printf '\t')" "$w/lib.db" "SELECT id,
  CASE WHEN mime_type LIKE 'image/%' THEN 'image' WHEN mime_type LIKE 'video/%' THEN 'video' ELSE 'other' END,
  replace(replace(name, char(9), ' '), char(10), ' ')
  FROM files WHERE in_my_drive=1 AND trashed=0" > "$w/rows.txt"
echo "== library: files by kind, and how many have a cached thumb"
cut -f1,2 "$w/rows.txt" | while read -r id k; do
  [ -f "$app/thumbs/$id.jpg" ] && echo "$k thumb" || echo "$k none"; done | sort | uniq -c
swiftc -O "$here/vision_probe.swift" -o "$w/probe"
# The compiled-model cache is keyed per executable: a fresh name shows the first-launch cost.
echo "== cold start: fresh executable name, 50 thumbs"
for i in 1 2; do n="c$i$$"; cp "$w/probe" "$w/probe_$n"; "$w/probe_$n" "$app/thumbs" "$w/rows.txt" 50 | head -3; done
echo "== same executable again (warm)"; "$w/probe_c1$$" "$app/thumbs" "$w/rows.txt" 50 | head -3
echo "== cold start with all network denied to the process"
cp "$w/probe" "$w/probe_n$$"
sandbox-exec -p '(version 1)(allow default)(deny network*)' "$w/probe_n$$" "$app/thumbs" "$w/rows.txt" 50
echo "== image thumbs only, accurate then fast"
"$w/probe" "$app/thumbs" "$w/rows.txt" all accurate image
"$w/probe" "$app/thumbs" "$w/rows.txt" all fast image
i=1; while [ "$i" -le "$passes" ]; do
  echo "== full cache pass $i; $(uptime | sed 's/.*load/load/')"
  "$w/probe" "$app/thumbs" "$w/rows.txt" all || echo "pass $i failed"; i=$((i + 1))
done
