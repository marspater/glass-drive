#!/bin/zsh
# Phase 4 end-to-end test against the real Drive (the only sanctioned Drive
# writes): a throwaway `rclone serve nfs` with rc on a temp socket, a 0600 copy
# of rclone.conf, its own cache dir and a fresh library DB, all under one temp
# dir. The test creates `GlassDrive-e2e-<ts>` in My Drive root, works only
# inside it (a guard refuses every other target) and moves it to Trash at the
# end; never deletes. The trap trashes it too if the run dies. The production
# mount, LaunchAgent, live conf and live DB are never touched.
#
# The NFS mount is read-only at the OS level: every write goes through rc or
# the Drive API, and the mount is only listed to time what Finder would see.
#
#   tool/drive_e2e/run_e2e.sh [result.json]
#     E2E_STOP_AFTER=create   only create the scratch folder and trash it
#     E2E_NFS_OPTS=...  mount_nfs options (default matches production)
#     E2E_FIX_REFRESH=1       send vfs/refresh `recursive` as a string (works
#                             around the services' bool, see e2e-result.md)
#     E2E_SKIP_TRASH=1        with E2E_STOP_AFTER=create: leave the folder for
#                             the trap, to exercise trap cleanup
# Output: one JSON summary (counts, booleans, timings; no names but the
# generic test ones, no ids).
set -euo pipefail
zmodload zsh/datetime zsh/mathfunc

OUT=${1:-}
REPO=${0:A:h:h:h}
RCLONE=/opt/homebrew/bin/rclone
LIVE_CONF="$HOME/.config/rclone/rclone.conf"
AGENT="gui/$UID/com.marspater.rclone-gdrive"
PROD_MNT="$HOME/RcloneDrive"
NFS_OPTS=${E2E_NFS_OPTS:-actimeo=1,nonegnamecache}  # matches production
[[ $NFS_OPTS =~ '^[a-z0-9=,]*$' ]] || { print -u2 "bad E2E_NFS_OPTS"; exit 2; }
STOP_AFTER=${E2E_STOP_AFTER:-}
[[ -z $STOP_AFTER || $STOP_AFTER == create ]] || { print -u2 "bad E2E_STOP_AFTER"; exit 2; }

T=$(mktemp -d) || exit 1
T=$(cd -- "$T" && pwd -P) || exit 1
# Never fall back to the current directory: rclone.conf is copied into $T.
[[ $T == /private/var/folders/* ]] || { print -u2 "unexpected temp dir: $T"; exit 1; }
SOCK="$T/rc.sock"
SERVE_PID=
TORN_DOWN=0
RESULT='{}'
TRAP_CLEANUP=null

snapshot() {
  print -r -- "mount=$(/sbin/mount | grep -F " on $PROD_MNT " || true)"
  print -r -- "agentPid=$(launchctl print "$AGENT" 2>/dev/null | awk '$1=="pid"{print $3; exit}')"
  print -r -- "conf=$(stat -f '%Lp' "$LIVE_CONF")"
  print -r -- "route=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')"
}

mounted() { /sbin/mount | grep -qF " on $T/mnt "; }

# run_test [VAR=value ...]: the Dart side, with this run's paths.
run_test() {
  (cd "$REPO" && env GLASS_DRIVE_E2E=1 E2E_DIR="$T" E2E_CONF="$T/rclone.conf" \
    E2E_SOCK="$SOCK" E2E_MNT="$T/mnt" E2E_OUT="$T/result.json" "$@" \
    flutter test tool/drive_e2e/drive_e2e_test.dart -r expanded)
}

teardown() {
  (( TORN_DOWN )) && return 0
  TORN_DOWN=1
  set +e
  # 1. Scratch folder to Trash if the run did not (needs the conf copy).
  if [[ -f "$T/scratch_id" && ! -f "$T/scratch_trashed" ]]; then
    print -u2 "e2e: moving the scratch folder to Trash from the trap"
    run_test E2E_MODE=cleanup > "$T/cleanup.log" 2>&1
    TRAP_CLEANUP=$(jq -nc --argjson trashed "$([[ -f "$T/scratch_trashed" ]] && print true || print false)" \
      --arg by "$(cat "$T/scratch_trashed" 2>/dev/null)" '{trashed: $trashed, by: $by}')
  fi
  [[ -f "$T/result.json" ]] && RESULT=$(cat "$T/result.json")
  # 2. Our mount only, then our rclone only.
  if mounted; then
    /sbin/umount "$T/mnt" 2>/dev/null || /sbin/umount -f "$T/mnt" 2>/dev/null
  fi
  if [[ -n "$SERVE_PID" && $(ps -p $SERVE_PID -o comm= 2>/dev/null) == *rclone ]]; then
    kill -TERM $SERVE_PID 2>/dev/null
    for _ in {1..50}; do kill -0 $SERVE_PID 2>/dev/null || break; sleep 0.1; done
    kill -0 $SERVE_PID 2>/dev/null && kill -9 $SERVE_PID 2>/dev/null
  fi
  # 3. Remove the temp dir only when the mountpoint is provably an empty dir
  #    (rm -rf over a live mount would walk the whole Drive) and the scratch
  #    folder is in Trash (the conf copy is needed to retry).
  if [[ -f "$T/scratch_id" && ! -f "$T/scratch_trashed" ]]; then
    print -u2 "e2e: WARNING the scratch folder may not be in Trash. Kept $T (0700, holds a conf copy);"
    print -u2 "e2e: move it to Trash in Drive (never delete), then remove $T"
  elif [[ -e "$T/mnt" ]] && ! rmdir "$T/mnt" 2>/dev/null; then
    print -u2 "e2e: WARNING $T/mnt is still busy; kept $T (holds a conf copy): unmount, then remove it"
  elif [[ "$T" == /private/var/folders/* && -d "$T" ]]; then
    rm -rf "$T"
  fi
  set -e
}
trap teardown EXIT
trap 'teardown; exit 130' INT
trap 'teardown; exit 143' TERM

free_port() {
  /usr/bin/python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

# ---------- setup ----------
BEFORE=$(snapshot)
chmod 700 "$T"
mkdir -p "$T"/{mnt,cache}
cp "$LIVE_CONF" "$T/rclone.conf"
chmod 600 "$T/rclone.conf"

# Same VFS flags as the production script, minus its sizes; no --read-only
# (rc writes); rc on a Unix socket in the 0700 temp dir.
PORT=$(free_port)
"$RCLONE" serve nfs gdrive: --addr "127.0.0.1:$PORT" \
  --config "$T/rclone.conf" --cache-dir "$T/cache" \
  --vfs-cache-mode full --vfs-cache-max-size 1G --dir-cache-time 15m \
  --poll-interval 1m --vfs-fast-fingerprint \
  --rc --rc-addr "unix://$SOCK" --rc-no-auth --rc-job-expire-duration 2h \
  --log-level INFO --log-file "$T/rclone.log" &
SERVE_PID=$!
for _ in {1..150}; do
  kill -0 $SERVE_PID 2>/dev/null || { print -u2 "e2e rclone exited early"; exit 1; }
  [[ -S "$SOCK" ]] && /usr/bin/nc -z 127.0.0.1 "$PORT" 2>/dev/null && break
  sleep 0.1
done
/sbin/mount_nfs -o "tcp,rdonly,port=$PORT,mountport=$PORT${NFS_OPTS:+,$NFS_OPTS}" 127.0.0.1:/ "$T/mnt"

# ---------- the test ----------
s=$EPOCHREALTIME
set +e
run_test ${STOP_AFTER:+E2E_STOP_AFTER=$STOP_AFTER} > "$T/test.log" 2>&1
TEST_EXIT=$?
set -e
TEST_SECS=$(( int(EPOCHREALTIME - s) ))
# Step lines and the test runner's verdict lines only (no stack traces).
grep -E '^E2E_|All tests passed|Some tests failed|\[E\]' "$T/test.log" || true
if (( TEST_EXIT != 0 )); then
  grep -E 'check failed|GuardViolation|Expected|Actual|reason' "$T/test.log" | head -20 |
    sed -E 's#/(private|var|Users)/[^ ]*#<path>#g' || true
fi
RCLONE_ERRORS=$(grep -c ' ERROR ' "$T/rclone.log" || true)
RCLONE_DELETES=$(grep -ciE 'deleted|purge|removing' "$T/rclone.log" || true)
RCLONE_COPIES=$(grep -cE 'Copied \(' "$T/rclone.log" || true)
RCLONE_REFRESH_ERRORS=$(grep -c 'value must be string' "$T/rclone.log" || true)

teardown
AFTER=$(snapshot)
line() { print -r -- "$1" | grep "^$2=" ; }
same() { [[ $(line "$BEFORE" $1) == $(line "$AFTER" $1) ]] && print true || print false; }

SUMMARY=$(print -r -- "$RESULT" | jq \
  --argjson testExit "$TEST_EXIT" --argjson testSecs "$TEST_SECS" \
  --arg nfsOpts "$NFS_OPTS" --arg stopAfter "$STOP_AFTER" \
  --argjson refreshErrors "$RCLONE_REFRESH_ERRORS" --argjson trapCleanup "$TRAP_CLEANUP" \
  --arg fixRefresh "${E2E_FIX_REFRESH:-}" --argjson errors "$RCLONE_ERRORS" --argjson deletes "$RCLONE_DELETES" --argjson copies "$RCLONE_COPIES" \
  --argjson mountSame "$(same mount)" --argjson pidSame "$(same agentPid)" \
  --argjson confSame "$(same conf)" --argjson routeSame "$(same route)" \
  --argjson tempRemoved "$([[ -e "$T" ]] && print false || print true)" \
  '. + {
    run: {testExit: $testExit, seconds: $testSecs, nfsExtraOptions: $nfsOpts, stopAfter: $stopAfter,
          fixRefresh: ($fixRefresh == "1")},
    trapCleanup: $trapCleanup,
    rcloneLog: {errorLines: $errors, refreshStringErrors: $refreshErrors, deleteLines: $deletes, copiedLines: $copies},
    safety: {
      productionMountUnchanged: $mountSame, launchAgentPidUnchanged: $pidSame,
      liveConfModeUnchanged: $confSame, defaultRouteInterfaceUnchanged: $routeSame,
      tempDirRemoved: $tempRemoved,
      pass: ($mountSame and $pidSame and $confSame and $routeSame and $tempRemoved)
    }
  }')
print -r -- "$SUMMARY"
[[ -n "$OUT" ]] && print -r -- "$SUMMARY" > "$OUT"
exit $TEST_EXIT
