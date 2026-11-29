#!/bin/zsh
# Read-only spike: does "<remote>,root_folder_id=<id>:" resolve as an rc fs
# for operations/stat and operations/list? A throwaway `rclone rcd` on a temp
# socket with a 0600 copy of rclone.conf; no mount, no Drive writes, and the
# production mount, LaunchAgent and live conf are never touched.
# Output: one JSON summary (counts and booleans; no file names or ids).
#
#   tool/rc_gate/spike_root_folder_id.sh [summary.json]    SPIKE_FOLDERS=3
set -euo pipefail

OUT=${1:-}
RCLONE=/opt/homebrew/bin/rclone
LIVE_CONF="$HOME/.config/rclone/rclone.conf"
LIBRARY_DB="$HOME/Library/Application Support/DriveGallery/library.db"
REMOTE=${SPIKE_REMOTE:-gdrive}
N=${SPIKE_FOLDERS:-3}

T=$(mktemp -d) || exit 1
T=$(cd -- "$T" && pwd -P) || exit 1
# Never fall back to the current directory: rclone.conf is copied into $T.
[[ $T == /private/var/folders/* ]] || { print -u2 "unexpected temp dir: $T"; exit 1; }
SOCK="$T/rc.sock"
PID=
teardown() {
  set +e
  [[ -n "$PID" && $(ps -p $PID -o comm= 2>/dev/null) == *rclone ]] && kill -TERM $PID 2>/dev/null
  sleep 0.5
  [[ -n "$T" && "$T" == /private/var/folders/* && -d "$T" ]] && rm -rf "$T"
}
trap teardown EXIT
trap 'teardown; exit 130' INT
trap 'teardown; exit 143' TERM

chmod 700 "$T"
cp "$LIVE_CONF" "$T/rclone.conf"
chmod 600 "$T/rclone.conf"
# immutable=1: a read-only open that never creates -shm/-journal files next
# to the live db (plain -readonly fails when it cannot).
/usr/bin/sqlite3 -readonly "file:${${LIBRARY_DB// /%20}}?immutable=1" "VACUUM INTO '$T/lib.db'"

"$RCLONE" rcd --rc-addr "unix://$SOCK" --rc-no-auth --config "$T/rclone.conf" \
  --cache-dir "$T/cache" --log-level INFO --log-file "$T/rclone.log" &
PID=$!
for i in {1..100}; do [[ -S "$SOCK" ]] && break; sleep 0.1; done

rc() { # rc <method> <json> -> body on stdout; HTTP status in $T/status
  curl -s -o "$T/out" -w '%{http_code}' --unix-socket "$SOCK" -X POST \
    -H 'content-type: application/json' -d "$2" "http://rc/$1" > "$T/status" || print -n 000 > "$T/status"
  cat "$T/out"
}
q() { jq -nc --arg fs "$1" --arg r "$2" '{fs: $fs, remote: $r}'; }
count() { rc operations/list "$(q "$1" "$2")" | jq '.list | length' 2>/dev/null || print -- -1; }

ROOT_ID=$(/usr/bin/sqlite3 "$T/lib.db" "SELECT value FROM meta WHERE key='root_id'")
# Small untrashed My Drive folders that hold at least one untrashed file.
/usr/bin/sqlite3 -noheader -separator $'\t' "$T/lib.db" "
  SELECT d.id, d.rel_path, f.id, f.name FROM folders d
  JOIN files f ON f.parent_id = d.id AND f.trashed = 0
  WHERE d.in_my_drive = 1 AND d.trashed = 0 AND d.rel_path <> ''
    AND instr(d.rel_path, char(9)) = 0 AND instr(f.name, char(9)) = 0
    AND instr(f.name, char(10)) = 0 AND instr(f.name, '/') = 0
    AND (SELECT count(*) FROM files c WHERE c.parent_id = d.id) <= 200
  GROUP BY d.id ORDER BY random() LIMIT $N" > "$T/pick.tsv"

RESULTS=()
while IFS=$'\t' read -r fid rel cid cname; do
  BYID="$REMOTE,root_folder_id=$fid:"
  n_id=$(count "$BYID" "")
  n_path=$(count "$REMOTE:" "$rel")
  item=$(rc operations/stat "$(q "$BYID" "$cname")")
  st_status=$(cat "$T/status")
  found=$(print -r -- "$item" | jq '.item != null' 2>/dev/null || print false)
  same_id=$(print -r -- "$item" | jq --arg id "$cid" '.item.ID == $id' 2>/dev/null || print false)
  miss=$(rc operations/stat "$(q "$BYID" "glass-drive-spike-missing-$RANDOM$RANDOM")")
  miss_null=$(print -r -- "$miss" | jq '.item == null' 2>/dev/null || print false)
  RESULTS+=("$(jq -nc --argjson nId "$n_id" --argjson nPath "$n_path" --arg st "$st_status" \
    --argjson found "$found" --argjson sameId "$same_id" --argjson missNull "$miss_null" \
    '{listCountById: $nId, listCountByPath: $nPath, listCountsMatch: ($nId == $nPath and $nId >= 0),
      statStatus: $st, statFindsChild: $found, statChildIdMatches: $sameId, statMissingIsNull: $missNull}')")
done < "$T/pick.tsv"

# A child folder must stat as an existing item too (uploadFolder relies on it).
/usr/bin/sqlite3 -noheader -separator $'\t' "$T/lib.db" "
  SELECT p.id, c.name FROM folders c JOIN folders p ON p.id = c.parent_id
  WHERE p.in_my_drive = 1 AND p.trashed = 0 AND c.trashed = 0
    AND instr(c.name, char(9)) = 0 AND instr(c.name, char(10)) = 0 AND instr(c.name, '/') = 0
  ORDER BY random() LIMIT $N" > "$T/dirs.tsv"
DIR_RESULTS=()
while IFS=$'\t' read -r pid cname; do
  item=$(rc operations/stat "$(q "$REMOTE,root_folder_id=$pid:" "$cname")")
  DIR_RESULTS+=("$(print -r -- "$item" | jq -c '{found: (.item != null), isDir: (.item.IsDir == true)}' 2>/dev/null || print '{"found":false,"isDir":false}')")
done < "$T/dirs.tsv"

# A folder outside My Drive (shared with me), listed by id vs its indexed children.
SHARED=$(/usr/bin/sqlite3 -noheader -separator $'\t' "$T/lib.db" "
  SELECT d.id, (SELECT count(*) FROM files f WHERE f.parent_id = d.id AND f.trashed = 0)
    + (SELECT count(*) FROM folders c WHERE c.parent_id = d.id AND c.trashed = 0)
  FROM folders d WHERE d.in_my_drive = 0 AND d.trashed = 0
    AND EXISTS (SELECT 1 FROM files f WHERE f.parent_id = d.id AND f.trashed = 0)
  ORDER BY random() LIMIT 1")
if [[ -n "$SHARED" ]]; then
  SH_COUNT=$(count "$REMOTE,root_folder_id=${SHARED%%$'\t'*}:" "")
  SH_INDEXED=${SHARED##*$'\t'}
else
  SH_COUNT=null; SH_INDEXED=null
fi

ROOT_BYID=$(count "$REMOTE,root_folder_id=$ROOT_ID:" "")
ROOT_PLAIN=$(count "$REMOTE:" "")
ERRORS=$(grep -c ' ERROR ' "$T/rclone.log" || true)

SUMMARY=$(jq -n --argjson folders "[${(j:,:)RESULTS}]" --argjson rootById "$ROOT_BYID" \
  --argjson childDirs "[${(j:,:)DIR_RESULTS}]" --argjson shCount "$SH_COUNT" --argjson shIndexed "$SH_INDEXED" \
  --argjson rootPlain "$ROOT_PLAIN" --argjson errors "$ERRORS" --arg ver "$("$RCLONE" version | head -1)" '{
    rclone: $ver, folders: $folders,
    root: {listCountById: $rootById, listCountPlain: $rootPlain, match: ($rootById == $rootPlain and $rootById >= 0)},
    childFolderStat: $childDirs,
    sharedFolderById: {listCount: $shCount, indexedChildren: $shIndexed},
    rcloneLogErrors: $errors,
    pass: (($folders | length) > 0 and ($folders | all(.listCountsMatch and .statFindsChild
           and .statChildIdMatches and .statMissingIsNull)) and $rootById == $rootPlain
           and ($childDirs | length) > 0 and ($childDirs | all(.found and .isDir)))
  }')
print -r -- "$SUMMARY"
[[ -n "$OUT" ]] && print -r -- "$SUMMARY" > "$OUT"
exit 0
