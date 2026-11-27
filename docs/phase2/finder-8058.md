# Finder error -8058 on ~/RcloneDrive

## Summary

**The -8058 dialog itself was not reproduced** (see below). What was measured
is a set of Finder metadata failures on the deployed mount: setting a label
fails with -5000, and every xattr write fails with EPERM. `locallocks` fixes
all of them. These were real failures, but they are not the -8058 (see the update below).

**Update: `locallocks` does not fix -8058.** The production mount already
has `locallocks` (checked with `nfsstat -m`), and its server restarted at
03:53:00. -8058 fired again at 03:53:51. The owner narrowed -8058 down to
Keep Both on a same-name move. Finder's own log of those failures is analysed
under "Same-name conflicts (Keep Both / Replace)", and the root cause is
still open. Case-only renames are a separate failure, covered in
"Case-only renames".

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

## Same-name conflicts (Keep Both / Replace)

The owner narrowed -8058 down to one case: moving a file into a folder that
already holds a file with the same name, then choosing **Keep Both**.

### What Finder logged on the production mount

The unified log (`log show --predicate 'process == "Finder"'`) has four
-8058 failures on 2026-11-27, at 03:33:54, 03:34:41, 03:35:27 and 03:53:51.
Here is the 03:53 one (names masked by the log):

```
03:53:47 CopyEngine  ChildCreateLock failed: dupFNErr
                     source …/RcloneDrive/O…R.mkv  destination …/RcloneDrive/v…a
                     name 'O… copy.mkv'      options 16384
03:53:48 CopyEngine  ChildCreateLock failed: dupFNErr   name 'O… copy 2.mkv'
03:53:51 CopyEngine  ProcessSelection returned status: invalidNodeErr
03:53:51 CopyEngine  Error invalidNodeErr at path: '' on read (3)
03:53:51 Finder      Task::GetStandardErrorMessage error=-8058 operationType=3
```

- **-8058 is DesktopServices' `invalidNodeErr`.** Finder shows it after the
  copy engine gives up.
- **One step is common to all four failures.** In the same second, an NFSv3
  EXCLUSIVE CREATE reaches rclone and is rejected. The production rclone log
  (INFO level) has `nfs: failing create to indicate lack of support for
  'exclusive' mode` at 03:33:54, 03:34:41, 03:35:27 and 03:53:51. At 03:53:51
  the reject and `invalidNodeErr` are 27 ms apart.
- **What comes after the reject is unknown.** The macOS client normally
  retries a rejected create in a non-exclusive mode. Locally that retry always
  succeeded: the probes' O_EXCL creates, and Finder `duplicate`. In
  production the step that fails is invisible, because the server logs at
  INFO.
- **The dupFNErr lines are not common to all four.** For a move with Keep
  Both, Finder picks the name "<name> copy.mkv". `ChildCreateLock` reserves
  that name and steps to "copy 2" on EEXIST. The 03:35 and 03:53 attempts hit
  dupFNErr this way, but 03:33:54 and 03:34:41 have no ChildCreateLock
  failure. The 03:53:47 and 03:53:48 dupFNErr lines have no matching rclone
  log line.
- **How the reservation works is inferred.** The mechanism (create an empty
  placeholder, remove it, then create or rename the real file) comes from the
  rclone DEBUG trace of a local Finder `duplicate`. It was not seen in
  production.
- **Leftover placeholders could explain some dupFNErrs. Not verified:** the
  production folder was not listed. Attempts that got one name further each
  time ("copy", then "copy 2") fit failed attempts leaving placeholders behind.
  To check, look in the destination folder for "… copy.mkv", "… copy 2.mkv"
  and "… copy 3.mkv". Delete them from Finder (they go to Drive's trash) only
  after confirming they are 0 bytes.
- **No -8058 since 03:53:51.** Finder's log has no -8058, ChildCreateLock
  or invalidNodeErr on the production mount after 03:53:51, up to 04:14.

### Local reproduction (throwaway mounts, live options)

Setup:
- Server: `rclone serve nfs` on a local or `:memory:` backend, loopback
  only, `--vfs-cache-mode full`.
- Client: `mount_nfs -o tcp,port,mountport,nonegnamecache,locallocks,actimeo=1`.
- The `:memory:` backend is case-sensitive, like Drive. The local backend
  sits on APFS, which is case-insensitive.
- Probes:
  - `conflict.c`, `free.c` and `ph.c`: rename and create syscalls.
  - `case.c`: case-only renames.
  - `pc.c`: pathconf.
  - `getattrlist`: `ATTR_VOL_CAPABILITIES` (volume capability bits).
- The probes are in the investigation scratch folder (`f8058/tools`).
- Finder was driven only through `osascript`.

Each cell is the errno or result. "dst x" is the file already in the
destination folder. APFS is the baseline.

| Operation | APFS | NFS (live options) | WebDAV (`mount_webdav`) |
|---|---|---|---|
| `renamex_np(RENAME_EXCL)` onto existing dst x | EEXIST | EEXIST | EEXIST |
| `renamex_np(RENAME_EXCL)` to a free name ("x 3") | ok | **ENOTSUP** | **ENOTSUP** |
| `renamex_np(RENAME_SWAP)` | ok | **ENOTSUP** | **ENOTSUP** |
| `exchangedata` | ENOTSUP | ENOTSUP | ENOTSUP |
| `mv -n` onto existing dst x | rc 0, dst kept, src kept | same | (not run) |
| `mv -f` onto existing dst x | rc 0, dst replaced | same | (not run) |
| `rename()` over existing dst x (Replace) | ok | ok | ok |
| `rename()` to "x 2" (Keep Both by hand) | ok | ok | ok |
| `copyfile(MOVE\|EXCL)` to a free name | ok | ok (falls back) | ok |
| `copyfile(MOVE\|EXCL)` onto existing dst x | EEXIST | EEXIST | EEXIST |
| `link()` | ok | **EBADRPC** (no LINK in rclone's DEBUG log, so the request likely isn't handled) | ENOTSUP |
| `open(O_CREAT\|O_EXCL)` new name | ok | ok (server rejects EXCLUSIVE, client retries) | ok |
| Placeholder (`O_EXCL`), then `rename(src, placeholder)` | ok | ok (local and memory backends) | not run |
| `VOL_CAP_INT_RENAME_EXCL` / `RENAME_SWAP` | valid, set | **not valid** (unknown) | not valid |
| `VOL_CAP_FMT_CASE_SENSITIVE`, `_PC_CASE_SENSITIVE` | 0 | **1** | not valid / -1 |
| Finder `move` (plain) onto a same-named file | (not run) | -15267 "already exists" (scripting never shows the dialog) | -15267 |
| Finder `move … with replacing` | (not run) | ok (rclone: Remove dst, Rename src) | ok |
| Finder `duplicate` twice ("copy", "copy 2") | (not run) | ok (Create placeholder, Remove, Create, write) | ok |

- **The capability bits.** The NFS client does not report RENAME_EXCL or
  RENAME_SWAP as valid. So the volume does not claim support. For "x 3",
  rclone's log shows only a lookup and no Rename request; the client
  returns ENOTSUP itself.
- **Finder doesn't call those primitives.** Neither `Finder` nor
  `DesktopServicesPriv` imports `renamex_np`, `renameatx_np` or
  `exchangedata`. DesktopServicesPriv does import `rename`, `link`,
  `clonefile` and `copyfile`. The ENOTSUP rows are therefore real NFS-client
  limits, but nothing shows they cause -8058.
- **The step that fails in production works locally.** Every syscall
  pattern the trace points at succeeds on the local mounts with the live
  options: the O_EXCL placeholder, the exclusive-create fallback, and a
  rename over the placeholder.

**What was not reproduced:** Keep Both itself. Scripting cannot choose
Keep Both: `move` without `replacing` fails with -15267 before the copy engine
runs. Driving the GUI dialog needs a Finder window. The approval request for
that went unanswered, so it was not done. The production -8058 is therefore
known only from the logs above.

### Can a mount setting fix it?

**No mount option was found to fix it, but the option matrix was not run
against Keep Both.** There is no local failure to test options against.

| Setting | Finding |
|---|---|
| NFSv4 (`vers=4`) | `rclone serve nfs` implements NFSv3 only (`--help`: "This implements an NFSv3 server"). `mount_nfs -o vers=4` fails with "RPC struct is bad". |
| RENAME_EXCL, RENAME_SWAP, clonefile, exchangedata | ENOTSUP with every option set, measured against rclone (not against other NFS servers). The capability bits are reported as not valid. |
| Exclusive create | Rclone always rejects EXCLUSIVE mode, and no rclone flag changes that. The client fallback works locally. |
| `locallocks` and the cache options | No effect on any row above. Production already runs `locallocks` (checked with `nfsstat -m`). |

The evidence points to something specific to Drive in the reservation step.
Two candidates:
- leftover placeholders from earlier failed attempts
- Drive and VFS latency between the placeholder create and the lookup that
  follows

Both are unverified.

### Options, ranked

1. **Use the app's own move for conflicts.** The app's own file operations
   (`FileOperationsService`, which already supports keep both, replace and
   skip, and works through the Drive API by file ID) do not depend on the
   NFS client at all. Point users there for moves that hit a same-name
   conflict. Cost: none.
   - From reading the code, `move` records rename and move intents keyed
     by item id, and `_mountPath` is used only afterwards, to refresh the
     mount's directory cache.
   - Not run against Drive here.
2. **In Finder, Replace works, and Keep Both can be done by hand.** Scripted
   Replace succeeded on the mount. To keep both, rename one file first, then
   move it. A plain `rename()` to "x 2" works on NFS. Cost: an extra step.
   Unverified: whether GUI Replace also works on production, since only the
   scripted path was tested.
3. **Check for and delete leftover "… copy N" placeholders** in the
   folders where -8058 appeared, then retry Keep Both once while capturing
   the log:

   ```sh
   log stream --predicate 'process == "Finder" AND subsystem == "com.apple.DesktopServices"' --style compact
   ```

   If it then works, leftover placeholders were the cause of later failures,
   and the first failure (03:33) still needs an explanation.
4. **WebDAV (`rclone serve webdav` + `mount_webdav`).** Not better:
   - It has the same ENOTSUP rows and the same scripted Finder results.
   - Case-only renames fail even at the syscall level (see below).
   - Ranged reads work: a cold 1 MiB read at offset 90 MiB issued a ranged
     GET (~1 MiB of reads at that offset). The client also started a GET from
     offset 0 that read ~7 MiB. Unverified: what that does with Drive
     latency.
   - There is no file locking. It is not worth switching.
5. **FUSE (`rclone mount` via macFUSE or FUSE-T).** Not installed and not
   tested. The following is from memory; no docs or source were read for
   this:
   - With macFUSE, rclone's VFS gets rename calls directly. macFUSE advertises
     RENAME_EXCL/RENAME_SWAP only when the filesystem implements them, and
     rclone's cgofuse layer does not.
   - So Finder would see the same ENOTSUP for those primitives, but would go
     through a different client for create and lookup.
   - FUSE-T is itself an NFSv4 server in user space, with its own client
     quirks.
   - Both need a kernel extension or a third-party install, which the
     project avoids.
   - Unverified whether either fixes Keep Both.

## Case-only renames

Owner report: renaming the folder "Main Shared" to "main shared" on the
mount fails with "The name “main shared” is already taken."

### Cause

The NFS volume reports that it is **case-sensitive**
(`VOL_CAP_FMT_CASE_SENSITIVE` = 1 and `pathconf(_PC_CASE_SENSITIVE)` = 1). But
rclone's VFS looks names up **case-insensitively**: `--vfs-case-insensitive`
defaults to true on macOS (`rclone serve nfs --help`), and the deployed
script does not set it.

So when Finder checks whether "main shared" is free, the lookup returns the
existing "Main Shared". On a volume that says it is case-sensitive, a hit for
a differently-cased name means a different item. Finder therefore refuses the
rename with dupFNErr (-48), and the GUI shows "already taken". APFS reports
case-insensitive, so Finder knows the hit is the item itself.

### Evidence

Each row lists the folder rename, then the file rename.

| Test | APFS | NFS, default (`--vfs-case-insensitive` = true) | NFS, `--vfs-case-insensitive=false` | WebDAV |
|---|---|---|---|---|
| `stat("main shared")` while only "Main Shared" exists | found | found | **ENOENT** | found |
| `rename()` "Main Shared" → "main shared", "Clip.MP4" → "clip.mp4" | ok, ok | ok, ok | ok, ok | ENOTEMPTY, EPERM |
| Two-step `rename()` through a temporary name | ok | ok | ok | ok |
| Finder `set name` "Fin Folder" → "fin folder", "Fin.MP4" → "fin.mp4" | (not run) | **-48, -48** | **ok, ok** | -48, -48 |
| Finder two-step rename through "tmp_fin" | (not run) | ok | (not run) | (not run) |

The default NFS column was run on both the local backend and the `:memory:`
backend, with the same results. The `=false` column was run on `:memory:`
only. Production's command line was checked with `ps`: it does not set
`--vfs-case-insensitive`.

### Side effects of `--vfs-case-insensitive=false`

1. **Exact case is required.** Paths opened with the wrong case fail with
   ENOENT. That matches what the volume already advertises and how Drive
   itself works.
2. **Names that differ only by case now both show.** Drive allows "A.txt"
   and "a.txt" in one folder. With the default, only one is listed, and
   creating "dup.txt" next to "Dup.txt" opens and overwrites "Dup.txt". With
   `false`, both are listed.
3. **But their cache files collide, and this loses data.** Rclone's VFS cache
   (`--cache-dir`) lives on case-insensitive APFS. "Dup.txt" and "dup.txt" map
   to the same cache file, `vfs/<remote>/dir/Dup.txt`. Measured: writing
   "UPPER" to one name and "lower" to the other made both read "lower". The
   default setting avoids this only by hiding one of the two names. A safe
   `false` needs the cache on a case-sensitive volume, for example a
   case-sensitive APFS sparse bundle.

### Options, ranked

1. **Rename case-only in the app.** The app renames by Drive file ID.
   `FileOperationsService.renameAll` compares names case-insensitively, but
   it first removes the renamed item's own entry from the taken set:
   `if (!renamed.contains(value)) key`. So a case-only rename of a unique
   item passes. It is blocked only when another non-trashed item in the same
   folder has the same lowercased name.
   - A read-only copy of the library shows a single "Main Shared" folder.
     So if the owner's message came from the app, it was not from this check
     on current data.
   - Small quirk: `_names` maps each lowercased name to one id, so when two
     items share a lowercased name, only the last one's id is kept.
   - Code read only, no test run.
2. **Two-step rename in Finder** ("Main Shared" → "tmp" → "main shared").
   This works with the current settings and needs no change.
3. **`--vfs-case-insensitive=false` in the mount script.** It fixes Finder
   case-only renames directly. Adopt it only together with a case-sensitive
   cache volume, because of side effect 3. Otherwise keep the default.
