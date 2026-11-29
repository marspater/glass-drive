#!/bin/zsh
# Streaming bench: throwaway read-only rclone instances (serve nfs + mount_nfs
# rdonly, or serve http) on the real remote, each with its own cache dir, timed
# by headless probes (AVFoundation, IINA's libmpv with vo=null, raw reads).
# Never writes to Drive, never touches the production mount, LaunchAgent or
# live rclone.conf, never changes routing. Output is JSONL with V1..V6 labels
# only: no file names or paths.
#
#   tool/stream_bench/run_bench.sh <vpn-label> <plan-file> <out.jsonl>
#
# Plan lines (# comments allowed), run interleaved: rep 1 of every line, then
# rep 2, ... so link drift spreads over all configs.
#   profile <name> <rclone flags...>          define/override a flag profile
#   <kind> <profile> <nfs|http> <V1,V2,..> <reps> [probe args...]
#     kind: raw | av | mpv (args: playSecs [mpv-opt=val ...]) | seq (args: secs)
#           | evict (cache eviction check, args: none)
#           | dl (read-only rclone copyto of the file into the temp dir with the
#             profile's transfer flags, e.g. --multi-thread-streams; no serve)
# Env: BUDGET_GB (default 40) aborts once the out file's Drive bytes exceed it.
#      BENCH_FILE=<rel path in the remote>: use that file as V1 instead of a pick.
#      tool/profile_bench/emit_plan.dart prints a plan from the app's presets.
#      PICKS_FILE: reuse the V1..V6 selection across runs. It holds Drive paths,
#      so it is written 0600; keep it outside the repo and delete it when done.
set -euo pipefail
zmodload zsh/datetime zsh/mathfunc

VPN=${1:?vpn label (on|off)}
PLAN=${2:?plan file}
OUT=${3:?out.jsonl}
BUDGET=$(( ${BUDGET_GB:-40} * 1000000000 ))
HERE=${0:A:h}
RCLONE=/opt/homebrew/bin/rclone
FW=/Applications/IINA.app/Contents/Frameworks
LIVE_CONF="$HOME/.config/rclone/rclone.conf"
LIBRARY_DB="$HOME/Library/Application Support/DriveGallery/library.db"
AGENT="gui/$UID/com.marspater.rclone-gdrive"
PROD_MNT="$HOME/RcloneDrive"

T=$(mktemp -d) || exit 1
T=$(cd -- "$T" && pwd -P) || exit 1
# Never fall back to the current directory: rclone.conf is copied into $T.
[[ $T == /private/var/folders/* ]] || { print -u2 "unexpected temp dir: $T"; exit 1; }
SOCK="$T/rc.sock"
SERVE_PID=""
TORN_DOWN=0

snapshot() {
  print -r -- "mount=$(/sbin/mount | grep -F " on $PROD_MNT " || true)"
  print -r -- "agentPid=$(launchctl print "$AGENT" 2>/dev/null | awk '$1=="pid"{print $3; exit}')"
  print -r -- "conf=$(stat -f '%Lp' "$LIVE_CONF")"
  print -r -- "route=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')"
}

mounted() { /sbin/mount | grep -qF " on $T/mnt "; }
unmount_bench() {
  mounted || return 0
  /sbin/umount "$T/mnt" 2>/dev/null || /sbin/umount -f "$T/mnt" 2>/dev/null || true
}

stop_serve() {
  unmount_bench
  [[ -n $SERVE_PID ]] || return 0
  # Signal only the rclone this run started.
  if [[ $(ps -p $SERVE_PID -o comm= 2>/dev/null) == *rclone ]]; then
    kill -TERM $SERVE_PID 2>/dev/null || true
    local i
    for i in {1..50}; do kill -0 $SERVE_PID 2>/dev/null || break; sleep 0.1; done
    kill -9 $SERVE_PID 2>/dev/null || true
  fi
  wait $SERVE_PID 2>/dev/null || true
  SERVE_PID=""
}

teardown() {
  (( TORN_DOWN )) && return 0
  TORN_DOWN=1
  set +e
  stop_serve
  # Never rm -rf over a still-live mount: keep $T if $T/mnt is busy.
  if [[ -e "$T/mnt" ]] && ! rmdir "$T/mnt" 2>/dev/null; then
    print -u2 "bench: WARNING $T/mnt is still busy; kept $T: unmount, then remove it"
  elif [[ -n "$T" && "$T" == /private/var/folders/* && -d "$T" ]]; then
    rm -rf "$T"
  fi
  set -e
}
# ZERR too: zsh skips the EXIT trap when errexit fires inside a function.
trap teardown EXIT ZERR
trap 'teardown; exit 130' INT
trap 'teardown; exit 143' TERM

free_port() {
  /usr/bin/python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

typeset -A PROFILES
# Balanced = the app's defaults (emitted from drive_models.dart so it cannot
# drift), plus the mount flags the presets do not carry, minus rc.
PROD_FLAGS="--vfs-cache-mode full --vfs-cache-min-free-space 10G --vfs-cache-poll-interval 1m --dir-cache-time 15m --poll-interval 1m --vfs-fast-fingerprint $(command dart "$HERE/../profile_bench/emit_plan.dart" flags balanced)"
PROFILES[baseline]=$PROD_FLAGS

# Flags of a profile: later flags win in rclone, so overrides are appended.
profile_flags() {
  local name=$1
  [[ -n ${PROFILES[$name]-} ]] || { print -u2 "unknown profile $name"; exit 2; }
  print -r -- "$PROD_FLAGS ${PROFILES[$name]}"
}

# start_serve <nfs|http> <profile> <cachedir>; retries a lost port race.
start_serve() {
  local transport=$1 flags=(${(z)$(profile_flags $2)}) try i
  for try in 1 2 3; do
    PORT=$(free_port)
    rm -f "$SOCK"
    "$RCLONE" serve $transport gdrive: --read-only --addr "127.0.0.1:$PORT" \
      --config "$T/rclone.conf" --cache-dir "$3" $flags \
      --rc --rc-addr "unix://$SOCK" --rc-no-auth \
      --log-level DEBUG --log-file "$T/rclone.log" &
    SERVE_PID=$!
    for i in {1..150}; do
      kill -0 $SERVE_PID 2>/dev/null || break
      [[ -S "$SOCK" ]] && /usr/bin/nc -z 127.0.0.1 "$PORT" 2>/dev/null && break
      sleep 0.1
    done
    kill -0 $SERVE_PID 2>/dev/null && break
    wait $SERVE_PID 2>/dev/null || true
    SERVE_PID=""
    print -u2 "bench rclone exited early (try $try)"
    (( try == 3 )) && exit 1
    sleep 2
  done
  [[ $transport == nfs ]] && mount_bench
  return 0
}
mount_bench() { /sbin/mount_nfs -o "tcp,rdonly,port=$PORT,mountport=$PORT" 127.0.0.1:/ "$T/mnt"; }

drive_bytes() {
  curl -s --unix-socket "$SOCK" -X POST http://rc/core/stats | jq '.bytes // 0'
}
range_opens() { local n; n=$(grep -c 'ChunkedReader.openRange' "$T/rclone.log" 2>/dev/null) || true; print ${n:-0}; }

# src <transport> <V>: what the player would be given.
src() {
  local rel=${PICK_REL[$2]}
  if [[ $1 == nfs ]]; then
    print -r -- "$T/mnt/$rel"
  else
    print -r -- "http://127.0.0.1:$PORT/$(/usr/bin/python3 -I -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$rel")"
  fi
}

# Directory listing cost (cold dir cache), kept out of TTFF.
warm_listing() {
  local s=$EPOCHREALTIME
  if [[ $1 == nfs ]]; then stat "$2" >/dev/null 2>&1 || true
  else curl -s -o /dev/null -I "$2" || true; fi
  print -n $(( int(rint((EPOCHREALTIME - s) * 1000)) ))
}

# seq_curl <url> <secs> [maxBytes]: sequential read over http with curl (the
# probe's URLSession stream path timed out every run). No maxGapMs here.
seq_curl() {
  local size off r rc=0
  size=$(curl -sI "$1" | awk 'tolower($1)=="content-length:"{print $2+0}')
  off=$(( ${size:-0} / 10 ))  # start at 10%, like the file probe
  local range="$off-"
  [[ -n $3 && $3 != 0 ]] && range="$off-$(( off + $3 - 1 ))"
  r=$(curl -s -o /dev/null -r "$range" --max-time "$2" -w '%{size_download} %{time_total} %{time_starttransfer}' "$1") || rc=$?
  (( rc == 0 || rc == 28 )) || return $rc  # 28 = hit --max-time, the normal end
  local w=(${=r})
  jq -nc --argjson b $w[1] --argjson t $w[2] --argjson f $w[3] \
    '{mode:"seq", via:"curl", bytes:$b, secs:(($t*10)|round/10), MBps:((($b/1e6/$t)*10)|round/10), firstByteMs:(($f*1000)|round)}'
}

RAND_FRACS=(0.37 0.61 0.13 0.83 0.29)
probe() { # probe <kind> <src> <rep> <args...>
  local kind=$1 s=$2 rep=$3; shift 3
  # Descending, so no target sits inside data a previous read already pulled in.
  local fr=$(print -l 0.25 0.5 0.9 ${RAND_FRACS[$rep]} | sort -rn | paste -sd, -)
  local out rc=0
  out=$(case $kind in
    raw) PROBE_TIMEOUT=120 "$T/probe" raw "$s" "$fr" ;;
    av) PROBE_TIMEOUT=120 "$T/probe" av "$s" "$fr" ;;
    mpv) PROBE_TIMEOUT=240 "$T/mpvprobe" "$s" "$fr" "$@" ;;
    seq) if [[ $s == http* ]]; then seq_curl "$s" "${1:-60}" "${2:-}"
         else PROBE_TIMEOUT=$(( ${1:-60} + 60 )) "$T/probe" seq "$s" "${1:-60}" 0.1 ${2:-}; fi ;;
  esac 2>/dev/null) || rc=$?
  # A probe that failed or timed out may have printed half a line.
  if (( rc )) || ! print -r -- "$out" | jq -e . >/dev/null 2>&1; then out="{\"error\":\"probe exit $rc\"}"; fi
  print -r -- "$out"
}

ledger() { [[ -s $OUT ]] && jq -s '[.[] | .bytesTotal // ((.bytesCold // 0) + (.bytesWarm // 0))] | add // 0' "$OUT" || print 0; }

# run_cell <kind> <profile> <transport> <V> <rep> <args...>
run_cell() {
  local kind=$1 prof=$2 tr=$3 v=$4 rep=$5; shift 5
  local cache="$T/cache-$RANDOM"
  start_serve $tr $prof "$cache"
  local s=$(src $tr $v)
  local listMs=$(warm_listing $tr "$s")
  local b0=$(drive_bytes)
  local cold=$(probe $kind "$s" $rep "$@")
  # Background read-ahead keeps downloading; read the meter right away.
  local b1=$(drive_bytes) opens=$(range_opens)
  # Warm = re-watch from the rclone VFS cache: same rclone, kernel NFS cache
  # dropped by a remount (http has no client cache).
  [[ $tr == nfs ]] && { unmount_bench; mount_bench; stat "$s" >/dev/null 2>&1 || true; }
  local b2=$(drive_bytes)
  local warmArgs=("$@")
  [[ $kind == seq ]] && warmArgs=(${1:-60} $(print -r -- "$cold" | jq '.bytes // 0'))
  local warm=$(probe $kind "$s" $rep $warmArgs)
  local b3=$(drive_bytes)
  local cacheKB=$(du -sk "$cache" 2>/dev/null | awk '{print $1}')
  stop_serve
  # KEEP_LOGS=<dir outside the repo>: keep the rclone log of a failed probe
  # (it holds file names, so never point this into the repo).
  if [[ -n ${KEEP_LOGS:-} ]] && print -r -- "$cold$warm" | grep -q '"error"'; then
    cp "$T/rclone.log" "$KEEP_LOGS/fail-$kind-$prof-$tr-$v-$rep.log" 2>/dev/null || true
  fi
  rm -rf "$cache"
  : > "$T/rclone.log"
  jq -nc --arg vpn "$VPN" --arg kind $kind --arg prof $prof --arg tr $tr --arg v $v --argjson rep $rep \
    --arg args "$*" --argjson listMs $listMs --argjson meta "${PICK_META[$v]}" \
    --argjson cold "$cold" --argjson warm "$warm" --argjson bc $(( b1 - b0 )) --argjson bw $(( b3 - b2 )) --argjson bt $(( b3 )) \
    --argjson opens $opens --argjson cacheKB ${cacheKB:-0} --arg ts "$(date -u +%FT%TZ)" \
    '{ts:$ts, vpn:$vpn, kind:$kind, profile:$prof, transport:$tr, video:$v, rep:$rep, args:$args,
      video_meta:$meta, listMs:$listMs, cold:$cold, warm:$warm, bytesCold:$bc, bytesWarm:$bw, bytesTotal:$bt,
      rangeOpensCold:$opens, cacheKB:$cacheKB}' >> "$OUT"
}

# run_dl <profile> <V> <rep>: read-only download of one file with the profile's
# transfer flags (no serve), so transfer-only differences show up. The cutoff
# is lowered so a 100-400 MB file really uses --multi-thread-streams.
run_dl() {
  local prof=$1 v=$2 rep=$3 k keep=()
  local all=(${(z)$(profile_flags $prof)}) # separate statement: zsh expands it before prof is assigned
  for (( k = 1; k <= $#all; k++ )); do
    case $all[k] in
      --multi-thread-streams|--bwlimit|--timeout|--contimeout|--retries|--low-level-retries|--tpslimit|--drive-chunk-size|--drive-pacer-min-sleep)
        keep+=($all[k] $all[k+1]) ;;
    esac
  done
  local dst="$T/dl/out"; mkdir -p "$T/dl"
  local s=$EPOCHREALTIME rc=0
  "$RCLONE" copyto "gdrive:${PICK_REL[$v]}" "$dst" --config "$T/rclone.conf" \
    --multi-thread-cutoff 1M $keep --log-level ERROR 2>/dev/null || rc=$?
  local secs=$(( EPOCHREALTIME - s )) bytes=$(stat -f %z "$dst" 2>/dev/null || print 0)
  rm -rf "$T/dl"
  jq -nc --arg vpn "$VPN" --arg prof $prof --arg v $v --argjson rep $rep --argjson rc $rc \
    --argjson bytes ${bytes:-0} --argjson secs $secs --arg flags "$keep" --argjson meta "${PICK_META[$v]}" \
    '{ts:(now|todate), vpn:$vpn, kind:"dl", profile:$prof, transport:"nfs", video:$v, rep:$rep, args:"",
      video_meta:$meta, flags:$flags, exit:$rc, bytes:$bytes, secs:(($secs*100|round)/100),
      MBps:(if $secs>0 then (($bytes/1e6/$secs*10|round)/10) else 0 end), bytesCold:(if $rc==0 then $bytes else 0 end)}' >> "$OUT"
}

# Eviction: a cache capped below what one viewing pulls; is the start of the
# file still cached after the cap is enforced, and what is left on disk?
run_evict() {
  local prof=$1 v=$2 rep=$3
  local cache="$T/cache-evict"
  PROFILES[__evict]="${PROFILES[$prof]} --vfs-cache-max-size 200M --vfs-cache-poll-interval 5s"
  start_serve nfs __evict "$cache"
  local s=$(src nfs $v)
  stat "$s" >/dev/null 2>&1 || true
  local b0=$(drive_bytes)
  "$T/probe" seq "$s" 60 0 400000000 >/dev/null 2>&1 || true
  local b1=$(drive_bytes) kbFull=$(du -sk "$cache" | awk '{print $1}')
  sleep 12
  local kbAfter=$(du -sk "$cache" | awk '{print $1}')
  unmount_bench; mount_bench
  local b2=$(drive_bytes)
  local again=$("$T/probe" raw "$s" "" 2>/dev/null || print '{}')
  local b3=$(drive_bytes)
  stop_serve; rm -rf "$cache"
  jq -nc --arg vpn "$VPN" --arg prof $prof --arg v $v --argjson rep $rep --argjson kbFull $kbFull \
    --argjson kbAfter $kbAfter --argjson again "$again" --argjson b1 $(( b1 - b0 )) --argjson b3 $(( b3 - b2 )) \
    '{vpn:$vpn, kind:"evict", profile:$prof, video:$v, rep:$rep, capMB:200, read400MB:$b1, cacheKBAfterRead:$kbFull,
      cacheKBAfterPoll:$kbAfter, rereadStart:$again, bytesCold:$b1, bytesWarm:$b3}' >> "$OUT"
}

# ---------- setup ----------
BEFORE=$(snapshot)
mkdir -p "$T/mnt"
chmod 700 "$T"
cp "$LIVE_CONF" "$T/rclone.conf"
chmod 600 "$T/rclone.conf"
swiftc -O "$HERE/probe.swift" -o "$T/probe" 2>/dev/null
clang -O2 "$HERE/mpvprobe.c" -o "$T/mpvprobe" -Wl,"$FW/libmpv.2.dylib" -Wl,-rpath,"$FW"

# ---------- pick V1..V6 (deterministic; names stay in $T) ----------
# A read-only open of a WAL database fails when no -shm exists (app not running),
# so snapshot the files and vacuum the copy; the live DB is only read.
mkdir -p "$T/dbsrc"
for ext in "" -wal; do [[ -f "$LIBRARY_DB$ext" ]] && cp "$LIBRARY_DB$ext" "$T/dbsrc/library.db$ext"; done
/usr/bin/sqlite3 "$T/dbsrc/library.db" "VACUUM INTO '$T/lib.db'"
rm -rf "$T/dbsrc"
if [[ -n "$(/usr/bin/sqlite3 "$T/lib.db" "SELECT 1 FROM sqlite_master WHERE type='table' AND name='files'")" ]]; then
  BASE="files WHERE mime_type LIKE 'video/%' AND trashed=0"
else
  BASE="videos WHERE 1"
fi
BASE="$BASE AND in_my_drive=1 AND duration_ms>0 AND rel_path<>'' AND instr(rel_path, char(9))=0 AND instr(rel_path, char(10))=0"
MBPS="(size*8.0/duration_ms/1000)"
typeset -A POOL PRE WANT PICK_REL PICK_META
# PRE filters on the box layout (cheap header reads) before decoding anything.
POOL[V1]="mime_type='video/mp4' AND width=1920 AND height=1080 AND size BETWEEN 100000000 AND 400000000 ORDER BY abs(size-200000000) LIMIT 15"
PRE[V1]='.moovFirst'; WANT[V1]='.codec=="avc1"'
POOL[V2]="mime_type='video/mp4' AND width=1920 AND height=1080 AND size > 3000000000 ORDER BY size LIMIT 15"
PRE[V2]='.moovFirst'; WANT[V2]='.codec=="avc1"'
POOL[V3]="mime_type='video/quicktime' AND max(width,height)>=1920 AND size > 100000000 ORDER BY abs(size-500000000) LIMIT 15"
PRE[V3]='true'; WANT[V3]='true'
POOL[V4]="mime_type='video/mp4' AND max(width,height)>=3840 AND size > 1000000000 ORDER BY $MBPS DESC LIMIT 10"
PRE[V4]='true'; WANT[V4]='true'
POOL[V5]="mime_type='video/x-matroska' ORDER BY size DESC LIMIT 3"
PRE[V5]='true'; WANT[V5]='true'
POOL[V6]="mime_type='video/mp4' AND size BETWEEN 100000000 AND 2000000000 ORDER BY abs(size-600000000) LIMIT 40"
PRE[V6]='(.moovFirst | not) and .boxes[0] != "notbmff"'; WANT[V6]='true'

# Classify with small chunks and no read-ahead so header reads stay small.
PROFILES[__pick]="--vfs-read-chunk-size 1M --vfs-read-chunk-size-limit 4M --vfs-read-ahead 0 --buffer-size 2M"
if [[ -n ${PICKS_FILE:-} && -s $PICKS_FILE ]]; then
  while IFS=$'\t' read -r v meta rel; do PICK_META[$v]=$meta; PICK_REL[$v]=$rel; done < "$PICKS_FILE"
fi
if [[ -n ${BENCH_FILE:-} ]]; then
  [[ $BENCH_FILE != *$'\t'* && $BENCH_FILE != *$'\n'* && $BENCH_FILE != /* ]] || { print -u2 "BENCH_FILE must be a relative path without tabs/newlines"; exit 2; }
  PICK_REL[V1]=$BENCH_FILE; PICK_META[V1]='{"explicit":true}'
fi
for v in V1 V2 V3 V4 V5 V6; do [[ -n ${PICK_META[$v]-} ]] || { start_serve nfs __pick "$T/cache-pick"; break; }; done
for v in V1 V2 V3 V4 V5 V6; do
  [[ -n ${PICK_META[$v]-} ]] && continue
  print -u2 "[$(date +%T)] picking $v"
  while IFS=$'\t' read -r size mbps rel; do
    [[ -n $rel ]] || continue
    (( ${${(v)PICK_REL}[(Ie)$rel]} )) && continue
    f="$T/mnt/$rel"
    atoms=$("$T/probe" atoms "$f" 2>/dev/null) || atoms='{"boxes":["?"],"moovFirst":false}'
    [[ $(print -r -- "$atoms" | jq "${PRE[$v]}") == true ]] || continue
    if [[ $v == V5 ]]; then
      av=$(PROBE_TIMEOUT=60 "$T/mpvprobe" "$f" "" 0 cache=no 2>/dev/null | jq -c '{codec:.vcodec, container:.format}') || av='{"codec":"?"}'
    else
      av=$(PROBE_TIMEOUT=60 "$T/probe" av "$f" "" 2>/dev/null | jq -c '{codec, dims, durationS:(.durationS|round), container:"mp4"}') || av='{"codec":"?"}'
    fi
    meta=$(jq -nc --argjson a "$atoms" --argjson b "$av" --argjson size $size --argjson mbps $mbps \
      '{sizeMB:($size/1e6|round), mbps:(($mbps*10|round)/10), moovFirst:$a.moovFirst} + $b')
    if [[ $(print -r -- "$meta" | jq "${WANT[$v]}") == true ]]; then
      PICK_REL[$v]=$rel
      PICK_META[$v]=$meta
      break
    fi
  done < <(/usr/bin/sqlite3 -noheader -separator $'\t' "$T/lib.db" "SELECT size, round($MBPS,2), rel_path FROM $BASE AND ${POOL[$v]}")
  [[ -n ${PICK_REL[$v]-} ]] || { PICK_REL[$v]=""; PICK_META[$v]='{"missing":true}'; }
done
PICK_BYTES=0
if [[ -n $SERVE_PID ]]; then
  PICK_BYTES=$(drive_bytes)
  stop_serve; rm -rf "$T/cache-pick"
  if [[ -n ${PICKS_FILE:-} ]]; then
    (umask 077; for v in V1 V2 V3 V4 V5 V6; do print -r -- "$v"$'\t'"${PICK_META[$v]}"$'\t'"${PICK_REL[$v]}"; done > "$PICKS_FILE")
  fi
fi
jq -nc --arg vpn "$VPN" --argjson b $PICK_BYTES \
  --argjson m "{$(for v in V1 V2 V3 V4 V5 V6; do print -n "\"$v\":${PICK_META[$v]},"; done | sed 's/,$//')}" \
  '{kind:"picks", vpn:$vpn, videos:$m, bytesCold:$b}' >> "$OUT"

# ---------- plan ----------
typeset -a PLAN_LINES
MAXREP=0
while IFS= read -r line; do
  line=${line%%\#*}
  [[ -n ${line// } ]] || continue
  w=(${(z)line})
  if [[ $w[1] == profile ]]; then PROFILES[$w[2]]="${w[3,-1]}"; continue; fi
  PLAN_LINES+=("$line")
  (( w[5] > MAXREP )) && MAXREP=$w[5]
done < "$PLAN"

ABORTED=false
for rep in {1..$MAXREP}; do
  for line in $PLAN_LINES; do
    w=(${(z)line})
    (( rep <= w[5] )) || continue
    for v in ${(s:,:)w[4]}; do
      [[ -n ${PICK_REL[$v]-} ]] || continue
      # Resume: a cell already in the out file is not run again.
      [[ -s $OUT ]] && jq -e --arg k $w[1] --arg p $w[2] --arg t $w[3] --arg v $v --argjson r $rep --arg a "${w[6,-1]}" \
        'select(.kind==$k and .profile==$p and (.transport // "nfs")==$t and .video==$v and .rep==$r and (.args // "")==$a)' \
        "$OUT" >/dev/null 2>&1 && continue
      if (( $(ledger) > BUDGET )); then ABORTED=true; break 3; fi
      print -u2 "[$(date +%T)] rep $rep: $w[1] $w[2] $w[3] $v"
      if [[ $w[1] == evict ]]; then run_evict $w[2] $v $rep
      elif [[ $w[1] == dl ]]; then run_dl $w[2] $v $rep
      else run_cell $w[1] $w[2] $w[3] $v $rep ${w[6,-1]}; fi
    done
  done
done

teardown
AFTER=$(snapshot)
same() { [[ $(print -r -- "$BEFORE" | grep "^$1=") == $(print -r -- "$AFTER" | grep "^$1=") ]] && print true || print false; }
jq -nc --arg vpn "$VPN" --argjson aborted $ABORTED --argjson ledger $(ledger) \
  --argjson mount $(same mount) --argjson pid $(same agentPid) --argjson conf $(same conf) --argjson route $(same route) \
  --argjson tmpGone $([[ -e $T ]] && print false || print true) \
  '{kind:"safety", vpn:$vpn, budgetAborted:$aborted, driveBytesTotal:$ledger, productionMountUnchanged:$mount,
    launchAgentPidUnchanged:$pid, liveConfModeUnchanged:$conf, defaultRouteUnchanged:$route, tempDirRemoved:$tmpGone,
    pass:($mount and $pid and $conf and $route and $tmpGone)}' | tee -a "$OUT"
