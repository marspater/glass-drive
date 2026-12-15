#!/bin/zsh
# Throwaway rc gate: a second, read-only rclone serving the real remote from a
# temp dir, with rc on a Unix socket shaped like production's. It never writes
# to Drive and never touches the production mount, LaunchAgent or rclone.conf.
# Output: one JSON summary (sizes, counts, timings; no file names).
#
#   tool/rc_gate/run_gate.sh [summary.json]     GATE_BULK=0 skips the bulk step
set -euo pipefail
zmodload zsh/datetime zsh/mathfunc

OUT=${1:-}
REPO=${0:A:h:h:h}
RCLONE=/opt/homebrew/bin/rclone
LIVE_CONF="$HOME/.config/rclone/rclone.conf"
LIBRARY_DB="$HOME/Library/Application Support/DriveGallery/library.db"
RC_GATE_DIR="$HOME/Library/Application Support/DriveGallery/rc-gate"
SOCK="$RC_GATE_DIR/rc.sock"
AGENT="gui/$UID/com.marspater.rclone-gdrive"
PROD_MNT="$HOME/RcloneDrive"
BIG_TARGET=52428800 # step 1 caps this copy at 2M/s (~25 s) so it outlasts 10 browse rounds
# --bwlimit (plan) caps the whole process, so browsing shares 4M/s with the
# copy; --bwlimit-file caps each file, like an unthrottled production mount.
BW_FLAG=${GATE_BW_FLAG:---bwlimit}
[[ $BW_FLAG == --bwlimit || $BW_FLAG == --bwlimit-file ]] || { print -u2 "bad GATE_BW_FLAG"; exit 2; }

T=$(mktemp -d) || exit 1
T=$(cd -- "$T" && pwd -P) || exit 1
# Never fall back to the current directory: rclone.conf is copied into $T.
[[ $T == /private/var/folders/* ]] || { print -u2 "unexpected temp dir: $T"; exit 1; }
PIDS=()
TORN_DOWN=0

snapshot() {
  print -r -- "mount=$(/sbin/mount | grep -F " on $PROD_MNT " || true)"
  print -r -- "agentPid=$(launchctl print "$AGENT" 2>/dev/null | awk '$1=="pid"{print $3; exit}')"
  print -r -- "conf=$(stat -f '%Lp' "$LIVE_CONF")"
  print -r -- "confMtime=$(stat -f '%m' "$LIVE_CONF")"
  print -r -- "route=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')"
}

mounted() { /sbin/mount | grep -qF " on $T/mnt "; }

unmount_gate() {
  if mounted; then
    /sbin/umount "$T/mnt" 2>/dev/null || /sbin/umount -f "$T/mnt" 2>/dev/null || true
  fi
}

teardown() {
  (( TORN_DOWN )) && return 0
  TORN_DOWN=1
  set +e
  unmount_gate
  # Signal only pids this run started that are still rclone.
  local pid
  for pid in $PIDS; do
    [[ $(ps -p $pid -o comm= 2>/dev/null) == *rclone ]] && kill -TERM $pid 2>/dev/null
  done
  sleep 1
  for pid in $PIDS; do
    [[ $(ps -p $pid -o comm= 2>/dev/null) == *rclone ]] && kill -9 $pid 2>/dev/null
  done
  # Remove only what this run created.
  # rm -rf over a still-live mount would walk the whole Drive: keep $T if it is busy.
  if [[ -e "$T/mnt" ]] && ! rmdir "$T/mnt" 2>/dev/null; then
    print -u2 "gate: WARNING $T/mnt is still busy; kept $T: unmount, then remove it"
  elif [[ -n "$T" && "$T" == /private/var/folders/* && -d "$T" ]]; then
    rm -rf "$T"
  fi
  [[ "$RC_GATE_DIR" == "$HOME/Library/Application Support/DriveGallery/rc-gate" ]] && rm -rf "$RC_GATE_DIR"
  set -e
}
trap teardown EXIT
trap 'teardown; exit 130' INT
trap 'teardown; exit 143' TERM

free_port() {
  /usr/bin/python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

# Sets EXITED to the exit code of pid, or "alive" if it outlives $2 s.
wait_exit() {
  local pid=$1 limit=$2 start=$EPOCHREALTIME
  EXITED=alive
  while (( EPOCHREALTIME - start <= limit )); do
    if ! kill -0 $pid 2>/dev/null; then
      EXITED=0
      wait $pid 2>/dev/null || EXITED=$?
      return 0
    fi
    sleep 0.05
  done
}

rcpost() { # rcpost <sock> <method> <json> -> "<http status> <body>"
  curl -s -o "$T/curl.out" -w '%{http_code}' --unix-socket "$1" -X POST \
    -H 'content-type: application/json' -d "$3" "http://rc/$2" || print -n 000
  print -n ' '
  tr -d '\n\t' < "$T/curl.out" 2>/dev/null || true
}

start_serve() {
  PORT=$(free_port)
  rm -f "$SOCK"
  "$RCLONE" serve nfs gdrive: --read-only --addr "127.0.0.1:$PORT" \
    --config "$T/rclone.conf" --cache-dir "$T/cache" \
    --vfs-cache-mode full --vfs-cache-max-size 1G $BW_FLAG 4M \
    --rc --rc-addr "unix://$SOCK" --rc-no-auth --rc-job-expire-duration 2h \
    --log-level DEBUG --log-file "$T/rclone.log" &
  SERVE_PID=$!
  PIDS+=($SERVE_PID)
  local i
  for i in {1..150}; do
    kill -0 $SERVE_PID 2>/dev/null || { print -u2 "gate rclone exited early"; exit 1; }
    [[ -S "$SOCK" ]] && /usr/bin/nc -z 127.0.0.1 "$PORT" 2>/dev/null && break
    sleep 0.1
  done
  /sbin/mount_nfs -o "tcp,rdonly,port=$PORT,mountport=$PORT" 127.0.0.1:/ "$T/mnt"
}

gate() { "$T/rc_gate" "$@"; }

# Times one command in ms; failures counted in OPS_FAILED.
typeset -F MAX_MS=0
OPS_FAILED=0
OPS=0
timed() {
  local s=$EPOCHREALTIME
  "$@" >/dev/null 2>&1 || (( OPS_FAILED += 1 ))
  local -F ms=$(( (EPOCHREALTIME - s) * 1000 ))
  (( OPS += 1 ))
  (( ms > MAX_MS )) && MAX_MS=$ms
  LAST_MS=$(( int(rint(ms)) ))
  print -n $ms
}

# ---------- setup ----------
BEFORE=$(snapshot)
mkdir -p "$T"/{mnt,cache,cache0,dl/s1,dl/s2,dl/s3,dl/bulk,s0/src,s0/dst,src/tool/rc_gate,src/lib/core/platform}
chmod 700 "$T"
cp "$LIVE_CONF" "$T/rclone.conf"
chmod 600 "$T/rclone.conf"
mkdir -p "$RC_GATE_DIR"
chmod 700 "$RC_GATE_DIR"

# Compile the helper outside the repo so no pub get or build hooks run here.
cp "$REPO/tool/rc_gate/rc_gate.dart" "$T/src/tool/rc_gate/"
cp "$REPO/lib/core/platform/rclone_rc_client.dart" "$T/src/lib/core/platform/"
(cd "$T" && dart compile exe src/tool/rc_gate/rc_gate.dart -o "$T/rc_gate" >/dev/null)

/usr/bin/sqlite3 -readonly "$LIBRARY_DB" "VACUUM INTO '$T/lib.db'"
SAFE="in_my_drive=1 AND rel_path<>'' AND instr(rel_path, char(9))=0 AND instr(rel_path, char(10))=0"
# Works on the legacy videos table and on schema v2+ files.
if [[ -n "$(/usr/bin/sqlite3 "$T/lib.db" "SELECT 1 FROM sqlite_master WHERE type='table' AND name='files'")" ]]; then
  SRC="files WHERE mime_type LIKE 'video/%' AND trashed=0"
else
  SRC="videos WHERE 1"
fi
/usr/bin/sqlite3 -noheader -separator $'\t' "$T/lib.db" \
  "SELECT size, rel_path FROM $SRC AND $SAFE AND size BETWEEN 20000000 AND 60000000 ORDER BY abs(size-$BIG_TARGET) LIMIT 10" > "$T/big.tsv"
/usr/bin/sqlite3 -noheader -separator $'\t' "$T/lib.db" \
  "SELECT size, rel_path FROM $SRC AND $SAFE AND size BETWEEN 1 AND 2000000 ORDER BY size LIMIT 140" > "$T/small.tsv"

start_serve

PICK_BIG=$(gate pick "$SOCK" "$T/big.tsv" "$T/big.sel" 1)
PICK_SMALL=$(gate pick "$SOCK" "$T/small.tsv" "$T/small.sel" 110)
head -n 10 "$T/small.sel" > "$T/browse.sel"
tail -n +11 "$T/small.sel" > "$T/bulk.sel"

# ---------- step 0 ----------
DIR_MODE=$(stat -f '%Lp' "$RC_GATE_DIR")
SOCK_MODE=$(stat -f '%Lp' "$SOCK")
SOCK_BYTES=$(print -rn -- "$SOCK" | wc -c | tr -d ' ')

s=$EPOCHREALTIME
"$RCLONE" rcd --rc-addr "unix://$SOCK" --rc-no-auth --config /dev/null --cache-dir "$T/cache0" >/dev/null 2>&1 &
P=$!; PIDS+=($P)
wait_exit $P 5; SECOND_EXIT=$EXITED
SECOND_SECS=$(( EPOCHREALTIME - s ))
[[ $SECOND_EXIT == alive ]] && kill -9 $P 2>/dev/null
FIRST_STILL_OK=$(rcpost "$SOCK" rc/noop '{}' | cut -c1-3)

head -c 100000 /dev/urandom > "$T/s0/src/f.bin"
AUTH_SOCK="$RC_GATE_DIR/auth.sock"
"$RCLONE" rcd --rc-addr "unix://$AUTH_SOCK" --config /dev/null --cache-dir "$T/cache0" >/dev/null 2>&1 &
P=$!; PIDS+=($P)
for i in {1..50}; do [[ -S "$AUTH_SOCK" ]] && break; sleep 0.1; done
AUTH_REPLY=$(rcpost "$AUTH_SOCK" operations/copyfile \
  "{\"srcFs\":\"$T/s0/src\",\"srcRemote\":\"f.bin\",\"dstFs\":\"$T/s0/dst\",\"dstRemote\":\"f.bin\"}")
AUTH_NOOP=$(rcpost "$AUTH_SOCK" rc/noop '{}' | cut -c1-3)
kill -TERM $P 2>/dev/null; wait_exit $P 5
AUTH_STATUS=${AUTH_REPLY%% *}
AUTH_MSG_OK=false; [[ $AUTH_REPLY == *"--rc-no-auth flag must be in use"* ]] && AUTH_MSG_OK=true
AUTH_COPIED=false; [[ -f "$T/s0/dst/f.bin" ]] && AUTH_COPIED=true

STALE_SOCK="$RC_GATE_DIR/stale.sock"
stale_rcd() {
  "$RCLONE" rcd --rc-addr "unix://$STALE_SOCK" --rc-no-auth --config /dev/null --cache-dir "$T/cache0" >/dev/null 2>&1 &
  P=$!; PIDS+=($P)
}
stale_rcd
for i in {1..50}; do [[ -S "$STALE_SOCK" ]] && break; sleep 0.1; done
kill -9 $P; wait_exit $P 5
STALE_LEFT=false; [[ -S "$STALE_SOCK" ]] && STALE_LEFT=true
stale_rcd
wait_exit $P 5; STALE_RESTART_EXIT=$EXITED
[[ $STALE_RESTART_EXIT == alive ]] && kill -9 $P 2>/dev/null
rm -f "$STALE_SOCK"
stale_rcd
for i in {1..50}; do [[ -S "$STALE_SOCK" ]] && break; sleep 0.1; done
AFTER_RM=$(rcpost "$STALE_SOCK" rc/noop '{}' | cut -c1-3)
kill -TERM $P 2>/dev/null; wait_exit $P 5

# ---------- step 1: browse during transfer ----------
COLD_ROOT_MS=$(timed ls -la "$T/mnt")
# A cold listing of a large Drive folder is slow with or without rc (see
# GATE_BASELINE), so list each folder once first and report it separately.
LAT_COLD_LS=()
typeset -U WARM_DIRS
while IFS= read -r rel; do WARM_DIRS+=("$T/mnt/${rel:h}"); done < "$T/browse.sel"
for d in $WARM_DIRS; do timed ls -la "$d" >/dev/null; LAT_COLD_LS+=($LAST_MS); done
MAX_MS=0; OPS=0; OPS_FAILED=0; LAT_LS=(); LAT_STAT=(); LAT_HEAD=()

# GATE_BASELINE=1: same browse on a cold cache with no transfer, then stop.
[[ ${GATE_BASELINE:-0} == 1 ]] || S1_START=$(gate start "$SOCK" "$T/big.sel" "$T/dl/s1" "$T/s1.json" 2M)
i=0
while IFS= read -r rel; do
  (( i += 1 ))
  f="$T/mnt/$rel"
  timed ls -la "${f:h}" >/dev/null; LAT_LS+=($LAST_MS)
  timed stat "$f" >/dev/null; LAT_STAT+=($LAST_MS)
  timed head -c 65536 "$f" >/dev/null; LAT_HEAD+=($LAST_MS)
done < "$T/browse.sel"
BROWSE_ROUNDS=$i
BROWSE_MAX_MS=$MAX_MS; BROWSE_OPS=$OPS; BROWSE_FAILED=$OPS_FAILED
if [[ ${GATE_BASELINE:-0} == 1 ]]; then
  B=$(jq -nc --argjson ls "[${(j:,:)LAT_LS}]" --argjson st "[${(j:,:)LAT_STAT}]" --argjson hd "[${(j:,:)LAT_HEAD}]" \
    --argjson failed "$BROWSE_FAILED" '{baselineNoTransfer: {latencyMs: {ls: $ls, stat: $st, head64k: $hd}, failedOps: $failed}}')
  print -r -- "$B"; [[ -n "$OUT" ]] && print -r -- "$B" > "$OUT"
  exit 0
fi
S1_STATUS=$(gate status "$SOCK" "$T/s1.json")
S1_DONE=$(gate attach "$SOCK" "$T/s1.json")

# ---------- step 2: reattach after the starter quit ----------
S2_START=$(gate start "$SOCK" "$T/big.sel" "$T/dl/s2" "$T/s2.json")
sleep 1
S2_ATTACH=$(gate attach "$SOCK" "$T/s2.json")

# ---------- step 3: rclone restart ----------
S3_START=$(gate start "$SOCK" "$T/big.sel" "$T/dl/s3" "$T/s3.json")
sleep 3
S3_BEFORE=$(gate status "$SOCK" "$T/s3.json")
unmount_gate
UNMOUNTED=true; mounted && UNMOUNTED=false
kill -TERM $SERVE_PID
wait_exit $SERVE_PID 15; TERM_EXIT=$EXITED
[[ $TERM_EXIT == alive ]] && kill -9 $SERVE_PID 2>/dev/null
SOCK_REMOVED_ON_TERM=true; [[ -S "$SOCK" ]] && SOCK_REMOVED_ON_TERM=false
PARTIALS_AFTER_KILL=$(ls -A "$T/dl/s3" | grep -c '\.partial$' || true)
start_serve
S3_RECOVER=$(gate recover "$SOCK" "$T/s3.json")

# ---------- bulk (optional) ----------
if [[ ${GATE_BULK:-1} != 0 && -s "$T/bulk.sel" ]]; then
  BULK=$(gate bulk "$SOCK" "$T/bulk.sel" "$T/dl/bulk" 2)
else
  BULK=null
fi
FINAL=$(gate final "$SOCK")
RATE_LIMIT_LINES=$(grep -cE 'rateLimitExceeded|userRateLimitExceeded|Error 429' "$T/rclone.log" || true)

teardown
AFTER=$(snapshot)
LEFTOVER_T=false; [[ -e "$T" ]] && LEFTOVER_T=true
LEFTOVER_RC=false; [[ -e "$RC_GATE_DIR" ]] && LEFTOVER_RC=true
line() { print -r -- "$1" | grep "^$2=" ; }

SUMMARY=$(jq -n \
  --argjson pickBig "$PICK_BIG" --argjson pickSmall "$PICK_SMALL" \
  --arg dirMode "$DIR_MODE" --arg sockMode "$SOCK_MODE" --argjson sockBytes "$SOCK_BYTES" \
  --arg secondExit "$SECOND_EXIT" --argjson secondSecs "$SECOND_SECS" --arg firstOk "$FIRST_STILL_OK" \
  --arg authStatus "$AUTH_STATUS" --argjson authMsg "$AUTH_MSG_OK" --argjson authCopied "$AUTH_COPIED" --arg authNoop "$AUTH_NOOP" \
  --argjson staleLeft "$STALE_LEFT" --arg staleExit "$STALE_RESTART_EXIT" --arg afterRm "$AFTER_RM" \
  --argjson coldRoot "$COLD_ROOT_MS" --argjson rounds "$BROWSE_ROUNDS" --argjson maxMs "$BROWSE_MAX_MS" \
  --argjson ops "$BROWSE_OPS" --argjson failed "$BROWSE_FAILED" --arg bwFlag "$BW_FLAG" \
  --argjson latColdLs "[${(j:,:)LAT_COLD_LS}]" --argjson latLs "[${(j:,:)LAT_LS}]" --argjson latStat "[${(j:,:)LAT_STAT}]" --argjson latHead "[${(j:,:)LAT_HEAD}]" \
  --argjson s1start "$S1_START" --argjson s1status "$S1_STATUS" --argjson s1done "$S1_DONE" \
  --argjson s2start "$S2_START" --argjson s2 "$S2_ATTACH" \
  --argjson s3start "$S3_START" --argjson s3before "$S3_BEFORE" --argjson unmounted "$UNMOUNTED" \
  --arg termExit "$TERM_EXIT" --argjson sockGone "$SOCK_REMOVED_ON_TERM" --argjson partials "$PARTIALS_AFTER_KILL" \
  --argjson s3 "$S3_RECOVER" --argjson bulk "$BULK" --argjson final "$FINAL" --argjson rl "$RATE_LIMIT_LINES" \
  --argjson mountSame "$([[ $(line "$BEFORE" mount) == $(line "$AFTER" mount) ]] && print true || print false)" \
  --argjson pidSame "$([[ $(line "$BEFORE" agentPid) == $(line "$AFTER" agentPid) ]] && print true || print false)" \
  --argjson confSame "$([[ $(line "$BEFORE" conf) == $(line "$AFTER" conf) ]] && print true || print false)" \
  --argjson confMode600 "$([[ $(line "$AFTER" conf) == "conf=600" ]] && print true || print false)" \
  --argjson confMtimeSame "$([[ $(line "$BEFORE" confMtime) == $(line "$AFTER" confMtime) ]] && print true || print false)" \
  --argjson routeSame "$([[ $(line "$BEFORE" route) == $(line "$AFTER" route) ]] && print true || print false)" \
  --argjson prodMounted "$([[ -n $(line "$AFTER" mount | cut -d= -f2-) ]] && print true || print false)" \
  --argjson leftT "$LEFTOVER_T" --argjson leftRc "$LEFTOVER_RC" \
  '{
    picks: {big: $pickBig, small: $pickSmall},
    step0: {
      rcDirMode: $dirMode, socketMode: $sockMode, socketPathBytes: $sockBytes,
      secondProcessExit: $secondExit, secondProcessSeconds: $secondSecs, firstStillAnswers: ($firstOk == "200"),
      noAuthCopyfileStatus: $authStatus, noAuthMessageNamesFlag: $authMsg, noAuthCopied: $authCopied, noAuthNoopStatus: $authNoop,
      staleSocketLeftByKill9: $staleLeft, restartOnStaleSocketExit: $staleExit, restartAfterRmAnswers: ($afterRm == "200"),
      asyncReplyHasExecuteId: $s1start.asyncReplyHasExecuteId,
      pass: ($dirMode == "700" and $secondExit != "alive" and $secondExit != "0" and $secondSecs < 5 and $firstOk == "200"
             and $authStatus == "403" and $authMsg and ($authCopied | not)
             and $staleExit != "alive" and $staleExit != "0" and $afterRm == "200")
    },
    step1_browseDuringTransfer: {
      bandwidthFlag: $bwFlag, coldFolderListMs: $latColdLs, latencyMs: {ls: $latLs, stat: $latStat, head64k: $latHead},
      coldRootListMs: $coldRoot, rounds: $rounds, ops: $ops, failedOps: $failed, maxLatencyMs: $maxMs,
      jobRunningWhenBrowsingEnded: $s1status.running, copy: $s1done,
      pass: ($rounds == 10 and $failed == 0 and $maxMs < 2000 and $s1status.running and $s1done.success and $s1done.sizeMatch)
    },
    step2_reattach: ($s2 + {
      pass: ($s2.foundOnAttach and $s2.sameExecuteId and $s2.unfinishedOnAttach and $s2.groupBytesRising
             and $s2.success and $s2.sizeMatch)
    }),
    step3_restart: {
      runningBeforeRestart: $s3before.running, bytesBeforeRestart: $s3before.bytes,
      unmountedFirst: $unmounted, termExit: $termExit, socketRemovedOnTerm: $sockGone,
      partialsAfterTerm: $partials, recover: $s3,
      pass: ($s3before.running and $unmounted and $s3.executeIdChanged and $s3.reissued
             and $s3.success and $s3.sizeMatch)
    },
    bulk: (if $bulk == null then null else ($bulk + {
      rateLimitLogLines: $rl,
      pass: ($bulk.failed == 0 and $bulk.groupErrors == 0 and $rl == 0)
    }) end),
    final: ($final + {rateLimitLogLines: $rl}),
    safety: {
      productionMountUnchanged: $mountSame, productionStillMounted: $prodMounted,
      launchAgentPidUnchanged: $pidSame, liveConfModeUnchanged: $confSame, liveConfMode600: $confMode600,
      # The gate only ever reads a 0600 copy, so an mtime change is the production
      # mount refreshing its hourly OAuth token; reported, not a failure.
      liveConfMtimeUnchanged: $confMtimeSame,
      defaultRouteInterfaceUnchanged: $routeSame, tempDirRemoved: ($leftT | not), rcGateDirRemoved: ($leftRc | not),
      pass: ($mountSame and $prodMounted and $pidSame and $confSame and $confMode600 and $routeSame and ($leftT | not) and ($leftRc | not))
    }
  }')

print -r -- "$SUMMARY"
[[ -n "$OUT" ]] && print -r -- "$SUMMARY" > "$OUT"
exit 0
