# Finder error -8058 on ~/RcloneDrive

## Summary

**The -8058 dialog itself was not reproduced** (see below). What was measured
is a set of Finder metadata failures on the deployed mount: setting a label
fails with -5000, and every xattr write fails with EPERM. `locallocks` fixes
all of them. That makes it the leading candidate cause, but not a proven one.

The mount is `rclone serve nfs` + `/sbin/mount_nfs` (NFSv3). macOS's NFS
client defaults to `locks`, which forwards byte-range locks to the server's
NLM lock manager. rclone does not serve NLM, and every lock on the mount
fails with `ENOLCK` within milliseconds. `rpcinfo -p 127.0.0.1` shows the
Mac's own `nlockmgr` registered on loopback. It is inferred, not traced, that
the lock request goes there and is rejected because that daemon does not know
rclone's file handles.

NFSv3 has no extended attributes, so the kernel stores them in AppleDouble
`._name` sidecar files. Before it writes a sidecar, the kernel takes a lock
on it. The kernel ignores `ENOTSUP` from that lock but not `ENOLCK`. So it
creates `._name`, fails the lock, deletes `._name` again, and the xattr call
returns `EPERM`. As a result, every FinderInfo write, tag or colour label,
`kMDItemWhereFroms` and `com.apple.lastuseddate#PS` write fails on the mount,
and reads of existing sidecars come back empty.

**Fix:** add `locallocks` to the mount options. Locks are then handled in the
client's VFS layer, the sidecar lock succeeds, and xattr writes work.

## Evidence

The repro used a local backend only. It had the same VFS flags as the
deployed script (`--vfs-cache-mode full`, the same cache, chunk and buffer
settings), its own `--cache-dir` and config, port 41877, and was mounted with
`mount_nfs` on a scratch mountpoint. The probe was a small C tool that runs
each syscall and prints errno. The Finder rows used `osascript` against
Finder; no windows opened.

| Operation | deployed `tcp,port,mountport` | new defaults `+actimeo=1,nonegnamecache` | `+locallocks` | `+nolocks` |
|---|---|---|---|---|
| `setxattr com.apple.FinderInfo` | EPERM | EPERM | ok | ok |
| `setxattr kMDItemWhereFroms` | EPERM | EPERM | ok | ok |
| `setxattr lastuseddate#PS` | EPERM | EPERM | ok | ok |
| `setattrlist ATTR_CMN_FNDRINFO` | EPERM | EPERM | ok | ok |
| `flock(LOCK_EX)` / `open(O_EXLOCK)` | ENOLCK | ENOLCK | ok | ENOTSUP |
| `cp -p` of a file with xattrs onto the mount | "could not copy extended attributes: Operation not permitted" | same | ok | ok |
| Finder: set label | **-5000 "Network file permission error"** | **-5000** | ok | ok |
| Finder: move file/folder, rename | ok | ok | ok | ok |
| `rename`, `mv`, `copyfile(MOVE)`, chmod, utimes | ok | ok | ok | ok |
| `renamex_np(RENAME_EXCL/SWAP)`, `clonefile`, `chflags` | ENOTSUP | ENOTSUP | ENOTSUP | ENOTSUP |

rclone DEBUG logs for the deployed options show the kernel's xattr fallback
for every xattr write: `nfs.Create ._clip.mp4`, two `nfs.Lookup`s, then
`nfs.Remove ._clip.mp4`. Nothing is written in between, and the syscall
returns EPERM. With `locallocks`, the `._name` files are written and
uploaded.

The production log (`~/Library/Logs/rclone-gdrive.log`, read only) shows
AppleDouble sidecars being created on Drive and their uploads being
cancelled, for example
`historical/._IMG_0877.MOV: Failed to copy: couldn't list directory: context canceled`.
Locally, each sidecar lived under a second and was removed before its 5 s
write-back, so no such line appeared. Why the production sidecar lived long
enough to start uploading is unexplained; Drive latency is a guess. Mounting
through the deployed host name (`totally-homework.localhost:/`) instead of
`localhost:/` gave the same results: EPERM and ENOLCK in under 0.1 s, and
Finder moves still succeeded.

The production log also has "failing create to indicate lack of support for
'exclusive' mode" errors at 03:33–03:35. In the repro, each of those errors
was a Finder `.DS_Store` create, and the kernel retried it successfully, so
they are harmless.

`locallocks` is preferred over `nolocks`: both fix xattrs, but `nolocks` makes
every `flock`/`O_EXLOCK` fail with ENOTSUP. Apps that lock files, such as
SQLite or document editors, then break. With `locallocks` they get working
locks, which are correct for this single-client mount.

The new cache options (`actimeo=1,nonegnamecache`) change nothing here. All
runs used the deployed 1M chunks and 4G cache, not the new 128M/10G defaults.
Lock handling does not depend on those flags.

## What was not reproduced

Scripted Finder `move` (file, folder, back up, rename) succeeded with the
deployed options on the local backend. It also succeeded on a
latency-throttled WebDAV backend (`--tpslimit 4`) that does real server-side
moves. The literal -8058 dialog therefore was not reproduced. A drag in the
Finder GUI was not tried, because it opens windows on the owner's screen.

The broken operations above are the only failures on the mount that a mount
option can fix. A GUI drag that also writes Finder metadata (FinderInfo, date
added, last-used date), or a move that copies xattrs, hits exactly these
EPERMs. If -8058 continues after the fix, the remaining suspects are the
`ENOTSUP`s in the last table row. They are NFS-client limits that no mount
option fixes, and Finder normally falls back from them. In that case, capture
`log stream --predicate 'process == "Finder"'` during the failing drag.

Things that differ on Drive and that the local backend does not exercise:
- API latency
- Drive's server-side `Move`
- read-only "shared with me" items, where a rename would fail with a
  permission error rather than -8058

## Side effect: AppleDouble files on Drive

With working xattrs, macOS stores them as `._name` files next to the item, and
rclone uploads them. In the repro, `._lab.mp4` appeared after a Finder label
and `._dst` after a Finder move into `dst`. This is standard macOS behaviour
on any share without native xattrs. Production was already creating these
files, but it deleted them again.

The library index should filter out names that start with `._`. Drive will
likely report `._clip.mp4` as `video/mp4` (not verified), so these sidecars
would show up as broken videos. That filter belongs in `lib/data`. Do not run
`dot_clean -m` on the mount: it deletes the `._` files, and here that means
deleting them on Drive.

## Applying it

The code change is in `MacosMountController._renderMountScript`: the
`mount_nfs` options are now
`tcp,port=…,mountport=…,actimeo=1,nonegnamecache,locallocks`.

The deployed script `~/.local/bin/rclone-gdrive-mount.sh` changes only when it
is regenerated. Open **Settings → Apply & Remount**. This rewrites the script
from the current settings, even when nothing was edited, and restarts the
LaunchAgent, which remounts ~/RcloneDrive. To check it took effect, run:

```sh
nfsstat -m | grep -A8 RcloneDrive | grep -o locallocks
```
