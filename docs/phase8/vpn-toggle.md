# VPN toggle test (owner procedure)

Goal: a transfer survives a network or VPN change with no clicks. The sampler
is read-only; you start the download in the app and toggle the VPN by hand.

## Setup

1. Quit nothing; leave the app and the production mount as they are.
2. In a terminal, start the sampler (1 s samples, stops after 5 minutes):

   ```sh
   cd <repo>
   tool/net_toggle/toggle_watch.sh ~/toggle-run1.tsv 300
   ```

   Columns: seconds, VPN present (`utun` in `scutil --nwi`), primary interface,
   default-route interface, reachability flags, rclone `core/stats` bytes,
   speed, active transfers and error count (production rc socket), the four
   newest tasks as `id:state:attempts` (library DB, read-only), and any new
   `NetworkWatch` log lines. It writes nothing but the TSV you name.
3. In the app, download V2 (the 3 GB file) to Downloads.

## Scenarios

Run each with a fresh download. Note the seconds shown in the sampler when you
toggle.

1. VPN on throughout (control).
2. VPN off throughout (control).
3. VPN on, switch off at about 30 s, back on at about 90 s.
4. Quick off and on (a few seconds apart).

Do not use `--bind`, routes or any other change besides the VPN switch itself.

## Pass criteria

- The download finishes with no clicks (no Retry, no Reconnect).
- Time from the path change (`vpn` or `route` column changes) to bytes moving
  again (`rcBytes` increasing) is under 60 s.
- The task shows queued/retrying while offline and never ends in `failed`.
- A single file restarts from zero after the drop; that is expected.

## Results

Not run yet. For each scenario record: toggle times, recovery seconds, final
task state, and the TSV file name.
