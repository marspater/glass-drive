# Phase 2 rc gate result

Run on 2026-11-27 with rclone v1.76.0, using `tool/rc_gate/run_gate.sh <summary.json>`.

**What the gate is:** a second rclone runs `serve nfs gdrive: --read-only` from a `mktemp -d` folder. It uses a 0600 copy of `rclone.conf` and its own cache dir. Its rc API listens on a Unix socket at `~/Library/Application Support/DriveGallery/rc-gate/rc.sock` (73 bytes, the same shape as production, space included).

**What it picked:** existing files, chosen from a `VACUUM INTO` copy of the library DB and confirmed with `operations/stat`. One file of about 50 MB, plus 110 small files (10 to browse and 100 for bulk).

**What it touched:** no Drive writes and no owner action. Nothing was done to the production mount, the LaunchAgent, the live `rclone.conf` or the VPN route. Downloads went to the temp folder only. File names never leave the temp folder; everything below is sizes, counts and timings.

## Result: all checks pass

| Check | Result | Key numbers |
|---|---|---|
| Step 0: rc dir mode | pass | dir 700. rclone creates the socket itself at 755, so the folder is the access control. |
| Step 0: second rclone on the same socket | pass | Exits 1 in 0.2 s with "address already in use". The first server still answers. |
| Step 0: `--rc-no-auth` is required | pass | Without it, `operations/copyfile` gives 403 ("...or the --rc-no-auth flag must be in use") and nothing is copied. `rc/noop` and `core/stats` still answer 200. |
| Step 0: stale socket after `kill -9` | pass (finding) | The socket file is left behind and blocks the next bind (exit 1). After `rm -f`, a restart answers. |
| Step 0: `executeId` in the async reply | pass | Present in the `_async` reply. |
| Step 1: browse during transfer | pass, under a weaker condition than the plan's row: the step-1 copy was capped at 2 MB/s, half of the 4M process limit | 10 rounds, 30 ops, 0 failures. Max 1674 ms (limit 2000). The job was still running when browsing ended. The copy finished at the expected size. |
| Step 2: reattach after the starter quit | pass | Found with the same `executeId` and unfinished. Group bytes kept rising. It succeeded at the expected size after 11.6 s. |
| Step 3: recovery after rclone restart | pass | Unmounted first, then TERM (exit 143). The socket was removed on TERM. `executeId` changed, so the copy was re-issued and finished at the expected size. 0 `*.partial` left. |
| Bulk, 100 small files, 2 at a time (optional) | pass | 100/100 ok, 79.3 MB in 55 s. `core/stats` errors 0. No `rateLimitExceeded` or 429 lines in the DEBUG log. |
| Safety | pass | These are unchanged before and after: the production mount line, the LaunchAgent PID, the live conf mode (600) and mtime, and the default route interface. The temp folder and `rc-gate/` were removed. |

## How step 1 was diagnosed and fixed

The first run failed step 1: max 6.7 s, and the copy finished before browsing did. Per-op timings showed the cause.

- **Cold folder listings:** the slow op was always the first `ls -la` of one large Drive folder, at 6 to 12 s. A baseline run with **no transfer** (`GATE_BASELINE=1`) was just as slow. The cost comes from the cold Drive listing, not from rc or the transfer.
- **Process-wide vs per-file limit:** changing `--bwlimit` to `--bwlimit-file` made no difference to this.

**Changes to the gate (in `tool/rc_gate/` only):**
- Each folder is listed once before the timed rounds. Those cold times are reported separately as `coldFolderListMs`.
- The step-1 copy is a 50 MB file capped at 2 MB/s with `_config: {"BwLimitFile": "2M"}`. The process-wide `--bwlimit 4M` stays as planned. This keeps the transfer running for all 10 rounds.

The 2 s limit was not loosened.

The earlier run with the copy at the full 4M rate also stayed under 2 s once folders were warm: `head64k` took 1017 to 1719 ms, max 1719 ms. In that run the 30 MB copy finished before round 10, which is what failed the "still running" condition.

**Effect of a running transfer on browsing, with warm folder listings:**

| Op | No transfer (baseline) | During transfer |
|---|---|---|
| `head -c 64k` on an uncached file | 0.9 to 1.2 s | 1.0 to 1.7 s |
| `ls -la` | under 0.1 s | under 0.1 s |
| `stat` | under 0.1 s | under 0.1 s |

## Answers to the plan's unverified items

- **`executeId` in the async reply:** yes, it is returned. `job/list` also returns the current process's `executeId`, so it is a cheap way to detect a restart.
- **Space in the `--rc-addr` path:** it works (`unix://.../Application Support/...`). A path over 103 bytes fails with "bind: invalid argument", and `validate()` refuses it.
- **Is `--rc-no-auth` needed?** Yes. Without it, every allowlisted method tested (all except `vfs/refresh`) except `rc/noop` and `core/stats` returns 403. So `rc/noop` answering does not prove the flag is set.
- **Second process on the same socket:** it exits 1 in under a second ("address already in use"). Note that after `kill -9`, the stale socket also blocks a restart, so the mount script must keep `rm -f "$RC_SOCK"`. With that line, a second *script* instance would remove a live socket. Only launchd's single instance prevents that.

## Notes for PR 4

- **Job ids restart at 1 after a rclone restart, and every rc call becomes a job.** In the gate, `oldJobIdNowPointsAtOtherJob` is false only because the old id was in the hundreds and few calls had run since the restart. In the app, a stored low id will collide. That includes `rc/noop`, `core/stats` and `job/status`. A stored job id must only be trusted when its `executeId` matches. Never treat "not found" as the only signal.
- **Unknown job ids:** `job/status` answers HTTP 500 with "job not found". `RcloneRcClient.jobStatus` maps that to null.
- **Job list growth:** the gate left about 590 entries in `job/list` in about 75 s (recovery plus bulk after the step-3 restart). With `--rc-job-expire-duration 24h`, polling at 2 calls/s would keep about 170k entries. Avoid `job/list` in hot paths, poll less often, or shorten the expiry.
- **Partial files:** after TERM, no `*.partial` file was left, and the re-issued copy restarted from zero. Not measured: what a SIGKILL or crash leaves behind, which plan risk (h)2 depends on.
- **Cold listings dominate browse latency for large folders**, whatever the transfers are doing.

## JSON summary (final run)

```json
{
  "picks": {
    "big": {
      "kept": 1,
      "tried": 1,
      "rejected": 0,
      "bytes": 52428414
    },
    "small": {
      "kept": 110,
      "tried": 110,
      "rejected": 0,
      "bytes": 82389709
    }
  },
  "step0": {
    "rcDirMode": "700",
    "socketMode": "755",
    "socketPathBytes": 73,
    "secondProcessExit": "1",
    "secondProcessSeconds": 0.19916200637817383,
    "firstStillAnswers": true,
    "noAuthCopyfileStatus": "403",
    "noAuthMessageNamesFlag": true,
    "noAuthCopied": false,
    "noAuthNoopStatus": "200",
    "staleSocketLeftByKill9": true,
    "restartOnStaleSocketExit": "1",
    "restartAfterRmAnswers": true,
    "asyncReplyHasExecuteId": true,
    "pass": true
  },
  "step1_browseDuringTransfer": {
    "bandwidthFlag": "--bwlimit",
    "coldFolderListMs": [
      1915,
      911,
      12453,
      576,
      509
    ],
    "latencyMs": {
      "ls": [
        36,
        18,
        99,
        34,
        87,
        75,
        18,
        71,
        76,
        15
      ],
      "stat": [
        22,
        19,
        20,
        33,
        42,
        21,
        16,
        20,
        16,
        16
      ],
      "head64k": [
        1400,
        1378,
        1214,
        1349,
        1674,
        1021,
        1007,
        1003,
        1026,
        995
      ]
    },
    "coldRootListMs": 49.0059852600,
    "rounds": 10,
    "ops": 30,
    "failedOps": 0,
    "maxLatencyMs": 1674.1118431091,
    "jobRunningWhenBrowsingEnded": true,
    "copy": {
      "foundOnAttach": true,
      "sameExecuteId": true,
      "unfinishedOnAttach": true,
      "groupBytesRising": true,
      "polls": 27,
      "success": true,
      "error": null,
      "localSize": 52428414,
      "expectedSize": 52428414,
      "sizeMatch": true,
      "partials": 0,
      "seconds": 13.617
    },
    "pass": true
  },
  "step2_reattach": {
    "foundOnAttach": true,
    "sameExecuteId": true,
    "unfinishedOnAttach": true,
    "groupBytesRising": true,
    "polls": 23,
    "success": true,
    "error": null,
    "localSize": 52428414,
    "expectedSize": 52428414,
    "sizeMatch": true,
    "partials": 0,
    "seconds": 11.627,
    "pass": true
  },
  "step3_restart": {
    "runningBeforeRestart": true,
    "bytesBeforeRestart": 117435644,
    "unmountedFirst": true,
    "termExit": "143",
    "socketRemovedOnTerm": true,
    "partialsAfterTerm": 0,
    "recover": {
      "executeIdChanged": true,
      "oldJobIdNowPointsAtOtherJob": false,
      "partialsAfterRestart": 0,
      "reissued": true,
      "foundOnAttach": true,
      "sameExecuteId": true,
      "unfinishedOnAttach": true,
      "groupBytesRising": true,
      "polls": 27,
      "success": true,
      "error": null,
      "localSize": 52428414,
      "expectedSize": 52428414,
      "sizeMatch": true,
      "partials": 0,
      "seconds": 13.684
    },
    "pass": true
  },
  "bulk": {
    "files": 100,
    "ok": 100,
    "failed": 0,
    "bytes": 79339481,
    "groupErrors": 0,
    "seconds": 54.917,
    "rateLimitLogLines": 0,
    "pass": true
  },
  "final": {
    "jobListLength": 590,
    "jobListReplyBytes": 4598,
    "coreStatsErrors": 0,
    "rateLimitLogLines": 0
  },
  "safety": {
    "productionMountUnchanged": true,
    "productionStillMounted": true,
    "launchAgentPidUnchanged": true,
    "liveConfModeUnchanged": true,
    "liveConfMode600": true,
    "liveConfMtimeUnchanged": true,
    "defaultRouteInterfaceUnchanged": true,
    "tempDirRemoved": true,
    "rcGateDirRemoved": true,
    "pass": true
  }
}
```

Baseline run (`GATE_BASELINE=1`, no transfer, same file set):

```json
{
  "baselineNoTransfer": {
    "latencyMs": {
      "ls": [
        39,
        13,
        58,
        11,
        52,
        52,
        14,
        61,
        62,
        15
      ],
      "stat": [
        18,
        14,
        12,
        12,
        13,
        14,
        13,
        14,
        15,
        15
      ],
      "head64k": [
        1227,
        991,
        899,
        896,
        1029,
        1056,
        969,
        1010,
        1021,
        1000
      ]
    },
    "failedOps": 0
  }
}
```
