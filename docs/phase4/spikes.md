# Phase 4 spikes

## Folder addressing by id: `<remote>,root_folder_id=<id>:` as an rc fs

**Question.** Uploads (and folder downloads) should address a Drive folder by its id, so a `rel_path` that is stale after a rename or move cannot misroute a transfer (plan risk 3). Does rclone accept the connection string `gdrive,root_folder_id=<folderId>:` as the `fs` of an rc call?

**Result: yes. The runner uses it; the `<remote>:<rel_path>` fallback is not needed.**

Two runs, each on 3 random folders:

| Check | Result |
|---|---|
| `operations/list` on `gdrive,root_folder_id=<id>:` vs `gdrive:<rel_path>` | same entry count in all 6 folders (8, 20, 10, 87, 39 and 143 entries) |
| `operations/stat` of a known child file by name, on the id-rooted fs | HTTP 200 and found in 6 of 6; the returned `ID` equals the file's indexed id in 6 of 6 |
| `operations/stat` of a child folder by name (run 2) | found, with `IsDir: true`, in 3 of 3, so an existing folder blocks `uploadFolder` |
| `operations/stat` of a name that does not exist | HTTP 200 with `item: null` in 6 of 6 (the runner reads `null` as free) |
| My Drive root by id (`root_folder_id=<meta.root_id>`) vs `gdrive:` | same count (142 entries) in both runs |
| rclone log errors | 0 in both runs |

**How it ran.** `tool/rc_gate/spike_root_folder_id.sh`, rclone v1.76.0, 2026-11-27:
- a throwaway `rclone rcd` on a temp Unix socket with `--rc-no-auth` and a 0600 copy of `rclone.conf`;
- folders picked at random from a `VACUUM INTO` copy of `library.db` (opened with `immutable=1`, so nothing is created next to the live db): untrashed My Drive folders with at most 200 files and at least one untrashed file;
- only `operations/list` and `operations/stat` were called, so nothing was written to Drive;
- the production mount, LaunchAgent and live conf were not touched, and the temp dir was removed on exit;
- the output has counts and booleans only, no names or ids.

**Limits.**
- It ran on a standalone `rcd`, not the production `serve nfs` process. The fs is built from the connection string, not from the VFS, so the result should carry over. The e2e run confirms it on the real mount process.
- It covers the read side and My Drive folders only. The index has no `in_my_drive = 0` folder with files, so a shared folder addressed by id was not tried. Uploads into such folders are refused, but a folder download from one is not, and is unverified.
- Each distinct folder id creates its own cached `Fs` in rclone. This is harmless at upload rates, but it is not free.

**Deferred to the e2e PR** (write-side, on the run's own `GlassDrive-e2e-<ts>` folder):
- `operations/copyfile` and `sync/copy` into `gdrive,root_folder_id=<id>:`;
- `_config: {IgnoreExisting: true}` leaving an existing remote file's md5 unchanged;
- `files.copy` accepting a pre-generated `id`.
