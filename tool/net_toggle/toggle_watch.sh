#!/bin/zsh
# Read-only 1 s sampler for the VPN toggle test (docs/phase8/vpn-toggle.md).
# Reads: production rc core/stats (a read-only call), the library DB tasks
# table (sqlite -readonly), scutil --nwi, the default route, and new
# NetworkWatch lines of the app log. Writes only the TSV you name. It never
# changes the mount, LaunchAgent, rclone.conf, routing or the VPN, and prints
# no file names or secrets.
#
#   tool/net_toggle/toggle_watch.sh [out.tsv] [seconds]   (Ctrl-C to stop)
zmodload zsh/datetime
OUT=${1:-/dev/null}
LIMIT=${2:-0}
SOCK="$HOME/Library/Application Support/DriveGallery/rc/rc.sock"
DB="$HOME/Library/Application Support/DriveGallery/library.db"
LOG="$HOME/Library/Logs/glass-drive.log"
t0=$EPOCHSECONDS
off=$(stat -f %z "$LOG" 2>/dev/null || print 0)

hdr=$'t\tvpn\tprimary\troute\treach\trcBytes\trcSpeedBps\trcXfers\trcErrors\ttasks(id:state:attempts)\tnote'
print -r -- $hdr | tee -a "$OUT"
while :; do
  now=$EPOCHSECONDS
  nwi=$(scutil --nwi 2>/dev/null)
  ifs=$(print -r -- "$nwi" | awk -F': ' '/^Network interfaces:/{print $2}')
  vpn=no; [[ $ifs == *utun* ]] && vpn=yes
  primary=$(print -r -- "$nwi" | awk '/^ +(en|utun|ppp)[0-9]+ :/{print $1; exit}')
  reach=$(print -r -- "$nwi" | awk '/REACH : flags/{print $4; exit}')
  route=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')
  rc=$(curl -s -m 2 --unix-socket "$SOCK" -X POST http://rc/core/stats 2>/dev/null \
    | jq -r '[(.bytes // "-"), (.speed // "-" | if type=="number" then round else . end), ((.transferring // []) | length), (.errors // "-")] | @tsv' 2>/dev/null)
  [[ -n $rc ]] || rc=$'-\t-\t-\t-'
  tasks=$(/usr/bin/sqlite3 -readonly "$DB" \
    "SELECT group_concat(id||':'||state||':'||coalesce(json_extract(payload,'\$.attempts'),0), ' ') FROM (SELECT * FROM tasks ORDER BY id DESC LIMIT 4)" 2>/dev/null)
  # New NetworkWatch lines since the last sample (the log is size-capped and
  # rotates; a shrink restarts from 0).
  size=$(stat -f %z "$LOG" 2>/dev/null || print 0)
  (( size < off )) && off=0
  note=$(tail -c +$((off + 1)) "$LOG" 2>/dev/null | grep -i 'NetworkWatch' | tr '\t\n' '  ' | cut -c1-300)
  off=$size
  print -r -- "$(( now - t0 ))"$'\t'"$vpn"$'\t'"$primary"$'\t'"$route"$'\t'"$reach"$'\t'"$rc"$'\t'"${tasks:--}"$'\t'"$note" | tee -a "$OUT"
  (( LIMIT > 0 && now - t0 >= LIMIT )) && break
  sleep 1
done
