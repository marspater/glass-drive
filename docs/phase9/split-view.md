# Phase 9 proposal: Split view

**Recommendation: build later.** It is cheap on this library, but it needs Phase 6 tabs (Antigravity) to land first, and the Move to sheet already covers its main use.

## What it is

Two file browsers side by side in one window. Each pane has its own folder, search, sort and selection. You can drag files from one pane to the other to move them. One pane has focus at a time, and the toolbar, keyboard shortcuts and details panel act on that pane.

## How it would work here

- **Data:** none new. `AppState` already keeps a list of `BrowserState`s (`browsers`, `activeBrowser`) from the Phase 3 split. A split shows two of them at once. To support it, add `AppState.splitPartner` (`BrowserState?`) plus `toggleSplit()`. `activeBrowser` stays as the focused pane. No schema or index change.
- **UI:** in `drive_glass_shell.dart`, `_GalleryContentGrid` reads the active browser through the `GalleryController` facade, about 40 reads (`controller.query`, `.videos`, `.selection`, `.browser.scrollOffsets` and others). These would change to read an explicit `BrowserState` passed in, so two grids can sit in a `Row` inside the existing `Expanded`. The pane header and breadcrumbs move into each pane. Clicking a pane calls `activate()`.
- **Drag between panes:** this reuses the Phase 4 `moveItems` file op, so it stays trash-safe with no new delete path.
- **Entry point:** a View > Split View menu item and a shortcut. The menus belong to Phase 5 (Antigravity), so they would add the item. A toolbar toggle would work until then.
- **Overlap:** Phase 6 tabs (Antigravity) owns the tab strip and the browser lifecycle. Split view should be built on top of that work, not alongside it, or both would edit `app_state.dart` and the shell at the same time.

## Measured cost on this library

Measured on a copy of `library.db` (made with `VACUUM INTO`, 16.6 MB), using the real `LibraryDatabase.queryFiles` at `bc5193c`. Each figure is the median of 20 runs after one warm-up, on the MacBook Air M5. The scratch script is outside the repo at `scratchpad/phase9/split-view/bench_test.dart`.

| Query (runs on the UI thread today) | Items | Median |
|---|---|---|
| Root folder | 11 folders | 15.2 ms |
| Largest folder | 2,068 files + 3 folders | 9.7 ms |
| Second-largest folder | 583 files | 2.5 ms |
| All videos, recursive from root | 3,689 | 9.6 ms |
| **Two panes requeried back to back:** largest + root | | **24.4 ms** |
| Two panes: largest + second | | 11.8 ms |
| Two panes: recursive root + largest | | 18.8 ms |

What this means:

- **Index change (sync or file op).** Today only the active browser requeries, and the other tabs are marked stale (`refreshAllAfterSync`). With split view, both visible panes must requery. In the worst pair measured, that is up to 24 ms of synchronous work, about 1.5 frames at 60 Hz.
- **Swapping in new results.** The perf baseline (`docs/perf/baseline-454ab7b.md`) found that this is one long build frame of 11–22 ms for the 2,074-item folder. With two panes, this can happen twice in one tick.
- **Fix for both:** requery and rebuild the unfocused pane one frame after the focused one. This adds about 10 lines and needs no isolate.
- **Scrolling.** Only one pane scrolls at a time, and the idle pane does not rebuild, so steady scrolling should stay at the baseline: frame p90 2.2 ms, nothing over 16.7 ms.
- **Thumbnails.** There are 3,858 thumbnail files on disk, 96.7 MB in total (about 25 KB each). A decoded card at the 360 px bucket uses about 0.39 MB.
- **Visible cards** (estimate, not profiled): the window is 1,320 px wide and the sidebar takes 264 px. That leaves one 1,056 px pane (about 6 columns at the 160 px minimum card width) or two 528 px panes (about 3 columns each). So the number of visible cards stays roughly the same. The only addition is a second viewport's cache-extent band, roughly one extra row per pane.
- **Memory.** The shared image cache is limited to 64 MB / 600 cached entries (as Flutter counts it; about 2.5x that on the GPU). This is an estimate for cached entries, not a bound: images still on screen stay resident outside the limit. The 245 MB peak RSS from the synthetic baseline should rise only slightly. This has not been measured in the real app: per the agent rules, no GUI was launched.

## Value for this owner

The owner has 2,892 folders, and folders are reorganized by hand. Dragging between two open folders is faster than opening the Move to sheet each time. Comparing two folders side by side also helps with tidying and duplicate checks. Duplicates and cleanup belong to Phase 7 (Antigravity), so split view would complement that work, not replace it. For browsing alone, it adds little.

## Risks

- Edits would conflict with Phase 6 tabs if both are built at once. This is the main reason to wait.
- Code that assumes the grid shows the active browser could break. The risk is in about 40 facade reads, the scroll restore keyed by `viewKey`, and the details panel inset.
- The keyboard focus model needs care: Cmd-A, arrow keys and Quick Look must act on the focused pane only.
- A narrow window (each pane about 528 px) gives only 3 columns. A minimum width, or auto-collapsing the sidebar, may be needed.

## Privacy

- Everything runs locally.
- Nothing new is sent to Google, so no toggle is needed.
- No external services.
- No new stored data. If the split state is saved later, only a flag and folder IDs go into prefs.

## Size estimate

Medium: about 300–450 lines changed in the shell, `app_state.dart`, `gallery_controller.dart` and the pane header, plus widget tests for focus routing, cross-pane drag-to-move and the two-pane requery. About 2–3 days, after Phase 6 lands.
