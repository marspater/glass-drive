# Phase 9 proposal: Folder merge

**Recommendation: build later.** Move with conflict handling already covers most of it, and this library has one realistic merge pair.

## What it is
"Merge folder B into A": everything in B ends up in A, same-name subfolders merge recursively, name clashes go through the existing Keep both / Skip / Replace dialog, and B (now empty) goes to the Trash. Nothing is permanently deleted, and one Undo reverses the whole merge.

## How it would work here
- **Service** (`lib/data/file_operations_service.dart`): add `merge(String sourceId, String destId, {onConflict})`, built from what `move()` already uses. The steps: `_checkFolder` and the `_within` self-nesting guard; `_place()` for B's direct children against `_names(destId)`; one `trash` intent for B; then one `_commit('Merge', ...)`. That gives a single journal batch, a single `op` task and a single Undo entry. The one new rule is for a folder that clashes with a folder: recurse into the pair instead of asking. Today's Replace would trash A's folder, which is wrong for a merge.
- **Journal** (`operation_journal.dart`): no schema or kind changes. The merge uses the existing `move`, `rename` (Keep both) and `trash` ops. `recordBatch` writes the whole batch or nothing, and `recover()` handles a crash mid-merge the same way it handles any batch: ops still pending are queued again, applied ops are replayed within 24 h, and a clash with Drive's current state marks the op failed with 'conflict'.
- **UI**: a "Merge into…" item on the folder context menu that opens the existing destination picker, and the existing `NameConflict` dialog with "Apply to all". `AppState` gets a `mergeFolder()` next to `moveItems()`. This overlaps Antigravity's Phase 5 native menus, so the menu entry belongs on their list.

## Measured cost on this library
Run on a `VACUUM INTO` copy of `library.db` with `scratchpad/phase9/folder-merge/measure.py`, which prints counts only. The script took 0.02 s.

| Measure | Value |
|---|---|
| My Drive folders (not trashed) | 64; 32 items sit directly in the root |
| Direct children per folder | median 14, p90 96, max 2,306 |
| Subtree items per folder | median 15, p90 132, max 2,478 |
| Realistic merge candidates (same name, or a " (n)" / " copy" suffix) | **1 group of 2 folders** |
| That pair, either direction | 26–42 Drive writes, 2 name clashes |
| Merge of the median folder | 15 writes ≈ **8 s** at 2 writes/s |
| Merge of the largest folder | 2,307 writes ≈ **19 min** at 2 writes/s |
| Worst clash count over all 4,032 ordered folder pairs | 38 clashes, 2,345 writes |

Cost scales with B's **direct** children, not its whole subtree. Moving a subfolder takes one `PATCH addParents/removeParents`, whatever is inside it. Each Keep both rename adds one write, and trashing B adds one. **Undo** records the inverse ops (`undoBatch`) and costs the same number of writes as the merge: 8 s for a typical merge, about 19 min for the largest. Both run as background `op` tasks that can be paused. The index changes at once, before Drive confirms.

## Value for this owner
Low. There are 64 folders and only one same-name pair. The same result is reachable today: select all in B, Move to A, then trash B. That route costs the same writes but gives two Undo entries and no recursive merge of subfolders. The feature adds one-step Undo and correct handling when a subfolder clashes with a subfolder.

## Risks
- A large merge holds every touched id in one batch for up to about 19 min. Other edits to those files wait (`_claim`).
- Replace inside a merge trashes A's copy of a file. That can be undone, but it is easy to click by mistake, so the default should be Keep both. Identical files (same md5 and size) are better handled by Antigravity's Phase 6 duplicates work than by a new merge rule.
- A partial failure reverts the rest of the batch (`_run`). B can end up half-moved but never lost, because the op that trashes B is the last one in the batch.
- The 2 writes/s rate is the planning budget. `drive_api_client.dart` does not pace writes today. It only backs off after a 429.

## Privacy
Everything stays local except the Drive metadata writes the user starts (move, rename, trash). These are the same calls Move already makes, so no new toggle is needed. No content is read and no external service is involved.

## Size estimate
About 80 lines in the service (recursion plus the merge entry point), 30 in `AppState` and the menu, and about 150 lines of tests. The tests need a nested clash, Keep both, Skip, cancel, Undo and recovery mid-merge. That is roughly 1 day and adds no packages.

## Recommendation
**Build later.** The pieces are cheap and safe because they reuse the journal, but there is one real candidate pair and multi-select Move already covers it. Revisit if Phase 6 duplicate detection turns up more same-name folder groups.
