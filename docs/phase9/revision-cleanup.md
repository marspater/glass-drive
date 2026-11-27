# Phase 9 proposal: Old-revision cleanup

**Recommendation: skip.** Deleting a revision is permanent, so the owner's rules rule it out. On this library the measured saving is effectively zero anyway (about 2.5 MB).

## What it is
The idea is to list each file's Drive revisions (`revisions.list`) and delete the old ones (`revisions.delete`) to free storage quota. Old revisions of binary files count against quota for as long as Drive keeps them.

## Can it be offered at all?
- **Delete:** no. `revisions.delete` cannot be undone and has no Trash, and the owner forbids permanent deletes in the app.
- **Clearing `keepForever`:** no. It is not a loophole. Drive's documented policy is that an unpinned binary revision is purged after 30 days, or once a file has more than 100 revisions. Unpinning therefore hands the revision to Google's auto-purge, which is a permanent delete by proxy.
- **Report-only:** this is the only compliant shape. It would show which files carry pinned or recent old revisions and their bytes, with a "Manage versions in Drive" link (`webViewLink`, which `drive_api_client.dart` already fetches). The owner would decide in Drive itself.

## How it would work here (report-only)
- **Data:** `files` already stores `version` and `head_revision_id`, written by `drive_sync_isolate.dart:879`. A report would add a `revisions` table (file id, revision id, size, modifiedTime, keepForever), filled by a background `TaskCentre` task that calls `revisions.list` for each blob.
- **UI:** a "Version history storage" row in Settings or in Antigravity's Phase 6/7 analytics and cleanup screens. Those screens own storage reports, so this belongs on their list, not as a new surface.
- **Gate:** one `about.get` call gives `storageQuota.usage`. If that minus the indexed live and trashed bytes (1,124.6 GB + 1.26 GB) is near zero, there is nothing to report and nothing to build.

## Measured cost on this library
I ran these on a `VACUUM INTO` copy with `sqlite3` and no Drive calls. Each query took under 3 ms. The scripts are `/private/tmp/claude-501/-Users-marspater--gemini-antigravity-scratch-glass-drive/58d7f85f-154c-4291-8d07-e6940369ab7f/scratchpad/phase9/revision-cleanup/measure.sql`, `measure2.sql` and `measure3.sql` in the same folder.

| Measure | Value |
|---|---|
| Owned, non-native files in My Drive (the only ones with binary revisions) | 4,835 · 1,124.6 GB (another 69 Google-native files have no binary revisions) |
| `version` > 1 | 4,831 (median 9, max 15,099) |
| `version` buckets 2–3 / 4–10 / 11–50 / >50 | 986 / 3,429 / 322 / 94 |
| Content changed since upload (modified > 1 day after created) | 48 files · 4.4 GB, all older than 30 days |
| Content changed **and** within the 30-day purge window | **2 files · 2.5 MB** |
| Files with modifiedTime earlier than createdTime (mtime kept from the source) | 1,119 |
| Owned trashed blobs (already reclaimable through Trash) | 76 · 1.26 GB |
| Full report scan | 4,835 `revisions.list` reads, about 40 min at 2 req/s |

`version` cannot estimate revisions. Drive bumps it on every change, including renames, moves and rclone's mtime set after upload. So 4,831 of 4,835 files read as "versioned" although only 48 show any sign of a content change. `modifiedTime` is a weak signal too, because the client sets it (see the 1,119 files above).

The code supports a near-zero saving:
- App uploads use `IgnoreExisting` (`transfer_runner.dart:260`), so the app never overwrites a file id.
- Nothing in `lib/` sets `--drive-keep-revision-forever` or `keepRevisionForever`, so nothing written through the app pins a revision.

Revisions pinned through the Drive web UI or by other clients are the only unknown. Only the `about.get` gate above can show them.

## Value for this owner
None measurable. The likely saving is about 2.5 MB of 1.1 TB, and old revisions expire by themselves after 30 days. Emptying the Trash frees 500 times more (1.26 GB) and is already possible.

## Risks
- The scan sends every file id to Google: 4,835 metadata reads that use rate budget the sync also needs.
- A report invites the follow-up "just add a delete button", which the owner's rules forbid.
- The `about.get` usage figure includes Gmail and Photos, so the gate can show a gap that is not Drive revisions.

## Privacy
The scan is metadata-only and reads no content, but it is new traffic to Google. It would need its own visible toggle, off by default. No external AI service is involved. This doc gives only counts and sizes.

## Size estimate
A report-only version needs a migration, a sync task, a settings toggle, a report row and tests. That is about 250 lines, or 1–1.5 days, with no new packages. Delete and unpin would add 0 lines, because they are not offered.

## Recommendation
**Skip.** The useful action is a permanent delete the owner forbids, and the report would show about 2.5 MB. If Antigravity's Phase 7 storage analytics ever shows quota usage well above the indexed bytes, revisit it as one `about.get` line there.
