# UI, UX and motion audit, 2026-12-24

Audited commit: `04a954f`. Accessibility was out of scope, as asked.

**Status: all 45 findings now have a fix on this branch**, plus one found afterwards (46). Everything below this section describes the app *before* the fixes, and its fix labels are those of the audit itself.

| What | How it was checked after the fix |
|---|---|
| 46, dragging tabs | In the real app with real mouse events: 6 of 6 drags reordered the tabs with the window still, and the empty strip still dragged it. An earlier run without logging had its first drag fail, cause unknown; stray mouse input is likely |
| 1, full screen | In the real app, Dark and Light: the tabs are fully visible and no toolbar strip is on screen |
| 2–7, 12–17, 35 | Re-measured in the patched copy, as listed below; the tests still pass on this branch |
| Most of the others | Widget tests in `test/ui/audit_shell_test.dart`, `audit_chrome_test.dart` and `audit_views_test.dart`, named by finding number |
| 27 | The Dart side by a test. Not tried with a real file drag |
| 28 | Not tried. The same call from the empty tab strip moves the window |
| 34, 37, 45 | Not re-checked beyond the existing tests |
| Frame times | Still not measured |

#### 46. Tabs could not be dragged into a new order (P1)
- **Where:** `TabStrip`, `lib/ui/widgets/tab_strip.dart`; `MainFlutterWindow`
- **Evidence (measured):** in a test window built like this one, a drag in the title bar moved the window 119 pt along with a pointer that moved 120.
- **Root cause:** the tabs lie in the title bar, which macOS lets you drag the window by. The window followed the pointer, so the dragged tab never reached its neighbour. The widget test passed because it has no real window.
- **Fix:** the window cannot be moved while the pointer is on tabs that can change places.
- **Accept when:** a real mouse drag reorders the tabs, the window stays put, and the empty part of the strip still drags the window.

**How it was tested.** A profile (AOT) build ran the real shell, theme and native glass on made-up data, with a separate bundle ID and a cloned home folder, so the live library was never opened. It was driven over the VM service with synthetic pointer and trackpad events plus real background shortcuts. Layout errors and double-click behaviour were checked again with widget tests. Machine: MacBook Air M5, 2x Retina, 60 Hz, macOS 27.3.1, on battery.

**Evidence labels.** *Measured*: a number read from the running app or a test. *Seen*: visible in a screenshot. *Traced*: followed through the code, not observed on screen.

**Fix labels.** *Proven*: applied in a scratch copy and the same check re-run there. *Untested*: written and compiling only. *Not written*: a recommendation.

---

## 1. Executive health score

| Pillar | Score | Why |
|---|---|---|
| Visual precision | 6 / 10 | Disciplined tokens, clean nested radii and no raw paddings. But the wrong typeface is used everywhere, the frost is broken in the default layout, and full screen has a blank strip |
| Animation and frame fluidity | 7 / 10, provisional | Springs keep their velocity, tickers stop when idle. Three visible jumps. **Frame times were not measured**, so this score can move |
| macOS desktop UX | 5 / 10 | Strong menus, shortcuts and context menus. Too many places where the app does the wrong thing or says something untrue |
| Rendering architecture | 7 / 10 | Lazy lists, no leaks, no layout errors, decode sizes bounded. Selection and dragging rebuild far more than they need to |

---

## 2. Live telemetry summary

### Frame times: not measured

The timing session needs about 10 minutes with the Mac untouched and quiet, and it was skipped by choice. **No finding below claims a frame time or a dropped frame.** Where a finding is about cost, it reports how much work was done, not how long it took.

### What was measured instead

| Flow | Original | With the proven fixes |
|---|---|---|
| 40 arrow-key steps: native menu re-sent | 41 times, 267 KB | 2 times, 13 KB |
| 40 arrow-key steps: whole-grid rebuilds | 40 | not fixed yet |
| Size-slider drag: grid / card rebuilds | 147 / 2,674 | 5 / 130 |
| Sidebar reversed mid-flight: worst one-frame jump | 117 pt | 56 pt (a normal toggle: 54) |
| First-time size change: thumbnail opacity | drops to 11–19% | stays at 100% |
| Click a card's heart: delay before it acts | 303 ms | 0 ms |
| Idle for 5 s, window unfocused | 0 frames | not re-run |

**Cold start** is indicative only: one run each, with the window in the background. Made-up data: first grid after 0.34 s. The real app on a clone of the library: first frame at 0.49 s, first grid at 1.40 s. A repeat while the Mac was heavily loaded took 0.90 s and 6.3 s.

**Memory: no leak found.** After a warm-up lap, four more laps through every view, tab, panel and sheet, with a forced collection after each:

| | Lap 0 | 1 | 2 | 3 | 4 |
|---|---|---|---|---|---|
| Dart heap, MB | 21.2 | 21.3 | 21.4 | 21.5 | 21.7 |
| Process memory, MB | 268 | 277 | 320 | 324 | 332 |

AnimationController (168), Ticker (133), FocusNode (118) and ScrollController (6) counts did not change once. Flutter's leak tracker, run over the sweep below, found nothing the app failed to dispose. Process memory grew by 64 MB, most of it in lap 2, and was still up 8 MB in the last lap. The image cache is the likely reason, but that was not traced.

**Layout errors: none.** A sweep put 11 states on screen at 7 window sizes, from 1694 × 1000 down to 843 × 533, and laid out 2,937 frames, including mid-animation. No overflow or constraint error, with today's font or with San Francisco.

**Static checks.** `flutter analyze` is clean. A stricter lint set on a copy found no missing `const` and no deprecated UI API.

---

## 3. Prioritized findings

### P0 and P1 at a glance

| # | Severity | Finding | Widget | Fix status |
|---|---|---|---|---|
| 1 | P0 | Full screen puts a blank strip over the tabs | `MainFlutterWindow` | Untested |
| 2 | P0 | The whole app is set in Helvetica Neue | `DriveGlassTheme` | Proven |
| 3 | P0 | Frost and dialog blur fail while the sidebar shows | `_LiquidGlassLayer`, `_GlassModalScrimState` | Proven |
| 4 | P1 | Card buttons lag; double-clicking the heart plays | `_VideoGridCardState` | Proven |
| 5 | P1 | A resting pointer picks the palette command | `_CommandPaletteRow` | Proven |
| 6 | P1 | Below 1200 pt the preview hides a column of files | `_DriveGlassShellState` | Proven |
| 7 | P1 | The grid loses your place | `_GalleryContentGridState` | Proven |
| 8 | P1 | Empty and error states are untrue | `_EmptyGalleryState`, `_DuplicatesViewState` | Not written |
| 9 | P1 | Folder cards call every file a video | `_SubfolderMosaicCardState` | Not written |
| 10 | P1 | The toolbar acts on a folder you cannot see | `GlassToolbar` | Not written |
| 11 | P1 | ⌘D downloads one file out of a selection | `CommandRegistry` | Not written |

P2 (12–33) and P3 (34–45) follow as tables.

### P0: broken on every screen, or blocks a function

#### 1. Full screen puts a blank strip over the tabs
- **Where:** `MainFlutterWindow`, `macos/Runner/MainFlutterWindow.swift:98-100`, enter and exit handlers at `:600-627`
- **Evidence (user report and screenshot):** an opaque strip 40 pt tall across the top, dark grey in Dark, white in Light. The tab strip sits at 10–46 pt, so only the bottom few points of the tabs show and you cannot read them.
- **Root cause (inferred, not proven):** the window keeps an empty `NSToolbar`, which exists only to give the title bar room for the repositioned traffic lights. AppKit keeps a visible toolbar on screen in full screen, and nothing hides ours.
- **Fix (untested):** set `toolbar?.isVisible = false` in `windowWillEnterFullScreen`. Set it back to `true` in `windowDidExitFullScreen` and `windowDidFailToEnterFullScreen`. While `windowChrome.value.isFullScreen`, also drop the 92 pt traffic-light inset (`drive_glass_shell.dart:63`) and the sidebar's top spacer (`glass_sidebar.dart:125`); that part is not written.
- **Accept when:** in full screen, Light and Dark, the tab strip is fully visible and clickable, and after leaving it the traffic lights sit where they did.

#### 2. The whole app is set in Helvetica Neue, not San Francisco
- **Where:** `DriveGlassTheme`, `lib/ui/theme/drive_glass_theme.dart:650-660`
- **Evidence (measured):** the same string at 13 pt is 236.90 pt wide in the app's text style, 236.90 pt in Helvetica Neue and 247.97 pt in the system font. macOS finds no match for `.SF Pro Text`, `.SF Pro Display`, `-apple-system` or `SF Pro`. Monospaced text falls back to Menlo the same way.
- **Root cause:** those names are not font families on macOS 27. The first name in the fallback list that exists is Helvetica Neue.
- **Fix (proven):**
  ```dart
  static const String displayFont = '.AppleSystemUIFont';
  static const String textFont = '.AppleSystemUIFont';
  static const String monoFont = '.AppleSystemUIFontMonospaced';
  static const List<String> fontFallback = <String>['Helvetica Neue'];
  ```
- **Accept when:** both widths match. One knock-on to fix with it: the Settings tab "VFS Streaming Cache" becomes 0.3 pt too wide and gets an ellipsis.

#### 3. Frosted glass and dialog blur do not work while the sidebar is showing
- **Where:** `_LiquidGlassLayer`, `lib/core/platform/liquid_glass.dart:596`; `_GlassModalScrimState`, `lib/ui/widgets/glass_controls.dart:2444`; `_frost`, `lib/core/platform/macos_host_bridge.dart:39`
- **Evidence (seen):** with the sidebar open, which is the default, scrolled text shows razor-sharp through the toolbar and tabs. Behind every dialog, photos blur but all text stays sharp with a glowing halo. Hide the sidebar and the toolbar frost works.
- **Root cause:** the sidebar is a native AppKit view, so Flutter draws everything after it into a separate transparent layer. The blur of text on nothing is see-through, and the default blend lays it over the sharp original. Flutter's `BackdropFilter` docs describe the same effect inside any temporary buffer and suggest `BlendMode.src`.
- **Fix (proven):** pass `BlendMode.src` to the glass layer (not its shadow mode), the dialog scrim and the `_frost` helper, so the blurred backdrop replaces the original.
- **Accept when:** with the sidebar open and the page scrolled 105 pt, no readable text shows through the toolbar; with Tasks open, no sidebar label is readable.

### P1: wrong result, lost work, or an untrue message

#### 4. Card buttons lag, and double-clicking the heart plays the video
- **Where:** `_VideoGridCardState`, `lib/ui/widgets/video_card.dart:698` and `:428`
- **Evidence (measured):** the heart acts 303 ms after the click. Two quick clicks give 0 toggles and 1 playback, in the running app and in a widget test. With three files selected, clicking a fourth card's heart leaves only that card selected.
- **Root cause:** the buttons sit inside the card's double-tap detector, which holds every click for 300 ms to see whether a second one comes. The card's press handler also selects without checking for the buttons.
- **Fix (proven):** drop `onDoubleTap`. Detect the second press in `_handlePointerDown` with `kDoubleTapSlop` and a `Timer` of `kDoubleTapTimeout`, cancelled in `dispose`. Wrap the button row in a `Listener` that marks the press as belonging to a button. Do not compare event timestamps instead: widget tests stamp every press at zero, and that version broke the ⌘D test.
- **Accept when:** the heart acts at once, two clicks toggle it twice, the selection survives, and a double-click elsewhere on the card still plays once.

#### 5. A resting pointer chooses the command in the palette
- **Where:** `_CommandPaletteRow`, `lib/ui/widgets/command_palette.dart:530`
- **Evidence (measured and seen):** with the pointer resting mid-window, ⌘K opened with **Undo Rename** highlighted instead of the first row. Return would have run it.
- **Root cause:** `onEnter` also fires when a row appears under a pointer that has not moved.
- **Fix (proven):** use `onHover` instead, which needs real movement.
- **Accept when:** with the pointer anywhere, ⌘K always opens on the first row.

#### 6. Below 1200 pt the preview panel hides a whole column of files
- **Where:** `_DriveGlassShellState`, `lib/ui/widgets/drive_glass_shell.dart:1340-1346` and `:2221-2237`
- **Evidence (measured):** at 1100 and at 843 pt wide, the last column is 100% covered and the one before it by 11–13%. No scrolling reveals those files. The panel is also inset twice, so it floats 20 pt from the edge where the details panel sits at 10.
- **Root cause:** the grid reserves room for the details panel but not for the floating preview.
- **Fix (proven):** reserve the panel's width plus 10 pt whenever it floats, and let the panel supply its own margin. Raise `sidebarAutoCollapseWidth` to 1200 with it (not written), or only one column remains at 1100.
- **Accept when:** at 1100 and 843 pt no card overlaps the panel.

#### 7. The grid keeps losing your place
- **Where:** `_GalleryContentGridState`, `lib/ui/widgets/drive_glass_shell.dart:2718-2736`, `:2851`
- **Evidence (measured):**
  - Narrowing the window from 1400 to 1300 pt moves the first visible file from item 504 to 528, and widening it again does not bring it back.
  - Switching from icons to list at item 528 lands on item 871.
  - Searching while scrolled down opens the results at the old offset (6,000 pt), in the middle of the list.
- **Root cause:** only a change in column count is corrected, one frame late, and never for list view. Nothing resets the offset for a new search.
- **Fix (proven):** correct with `position.correctPixels` during layout on any change of row height, treat the list as one column, leave the header out of the sum, and go to 0 when a new search lands. Same test afterwards: 500 → 504 → 500, icons 500 → list 504 → icons 500, search at 0.
- **Accept when:** resizing and back returns to the same row, and new results start at the top.

#### 8. Empty and error states say things that are not true
- **Where:** `_EmptyGalleryState`, `drive_glass_shell.dart:4403-4433`; `_GalleryContentGridState`, `:3060-3081`; `_PaneHeader`, `:3806`; `_DuplicatesViewState`, `duplicates_view.dart:599`, `:1261`
- **Evidence (measured and seen):**
  - A date filter that matches nothing says "No files in this folder" and suggests including subfolders. The folder had 40 files.
  - A failed duplicate scan shows a green tick and "No duplicates found".
  - A folder that fails to load is titled "Home", says "0 items", and prints the raw exception. There is no Retry.
- **Root cause:** the empty state never looks at the filters. The duplicates view is never told the scan failed. The title falls back to the scope name when there is no result.
- **Fix (not written):** with a filter active, say "No files match these filters" and offer Clear Filters. Pass the failure to Duplicates, Analytics and Cleanup and show "Could not scan" with Retry. Keep the folder's own name on error, use plain wording, and add a Retry button that calls `requery()`.
- **Accept when:** each of the three states names the real cause and offers the action that fixes it.

#### 9. Folder cards call every file a video
- **Where:** `_SubfolderMosaicCardState`, `lib/ui/widgets/subfolder_card.dart:314`
- **Evidence (measured):** the label is wrong for any folder that holds a file other than a video, including folders with no video at all.
- **Root cause:** the count covers every live file in Home, but the label always says "videos".
- **Fix (not written):** say "item" or "items". `test/ui/drive_glass_ui_test.dart` pins the old wording.
- **Accept when:** a folder of 40 PDFs reads "40 items".

#### 10. In Analytics, Duplicates and Cleanup the toolbar acts on a folder you cannot see
- **Where:** `GlassToolbar`, `lib/ui/widgets/glass_toolbar.dart:188-342`; it never reads the active section
- **Evidence (measured):** New Folder clicked in Analytics created a folder inside the hidden browser folder. Upload, sort, size, view and preview are live there too (traced).
- **Root cause:** the menu disables New Folder outside the browser, but the toolbar does not.
- **Fix (not written):** gate those controls on `controller.activeSection == WorkspaceSection.browser`. Keep search, history, sync and the sidebar toggle.
- **Accept when:** they are disabled in all three sections.

#### 11. ⌘D downloads one file out of a multi-selection
- **Where:** `CommandRegistry`, `lib/ui/commands/command_registry.dart:483-488`
- **Evidence (traced):** the command takes only the focused file, while Trash and Move act on everything selected. Nothing tells you the rest were skipped.
- **Root cause:** `_downloadSelected` reads the single focused file instead of the selection.
- **Fix (not written):** loop over the selected files that are in My Drive, show one summary toast, and put the count in the title. The same applies to the card's context menu.
- **Accept when:** ⌘D on three selected files starts three downloads.

### P2: visible roughness or missing desktop behaviour

| # | Finding and cause | Where | Evidence | Fix, and accept when | Fix status |
|---|---|---|---|---|---|
| 12 | **Reversing the sidebar mid-flight jumps it 117 pt.** Opening and closing use different curves, and the curve switches the instant you reverse | `_AnimatedSidebarSlotState`, `drive_glass_shell.dart:4922` | Measured | One `CurvedAnimation` with a `reverseCurve`. **Accept when** the largest step stays within a few points of a normal toggle's 54 | Proven (56 pt) |
| 13 | **Thumbnails blink out** the first time a card crosses a decode size. The new size counts as "not loaded" although the old picture is still there | `_ThumbnailImageState`, `thumbnail_image.dart:172` | Measured | Remember that a picture was shown, and reset only for a new file. **Accept when** opacity never drops | Proven |
| 14 | **Too much rebuilds.** Every selection change rebuilds the grid, the chrome and the native menu; every slider tick rebuilds every card; `tabs` and `activeTab` rescan all files in all tabs for data nobody reads | `BrowserState`, `browser_state.dart:68`; `CommandMenuState`, `command_registry.dart:150`; `AppState`, `app_state.dart:433-438`; `drive_glass_shell.dart:1327` | Measured counts; time not measured | Key the menu on *whether* a file is selected; rebuild on column change only; skip the scan; then let each card listen to its own selection. **Accept when** 40 steps cause at most 2 menu sends and no whole-grid rebuild | Menu and slider proven; the scan fix is in but not measured alone; per-card selection not written |
| 15 | **Selecting a card pushes its content 1.5 pt sideways**, because the border width becomes padding | `video_card.dart:710-730`, `subfolder_card.dart:409-433` | Measured | Draw the border in `foregroundDecoration`. **Accept when** the title's x does not change | Proven for file cards |
| 16 | **Labelled buttons do not react to being pressed.** Hover and mouse-down are pixel-identical, because the builder ignores its `pressed` flag | `GlassPill`, `glass_controls.dart:888` | Measured | Use the flag and darken the fill. **Accept when** the two captures differ | Proven |
| 17 | **The Smart Folder match control reads "All (…" and "Any…"**, squeezed into a fixed 116 pt | `_CombinatorSegmented`, `smart_folder_dialog.dart:994` | Seen | `expand: false`, no fixed width. **Accept when** both labels are fully readable | Proven |
| 18 | **Overall progress runs backwards.** It fell from 31% to 3% when one of three downloads finished, because finished files leave the sum | `_FloatingHudCard`, `floating_hud.dart:169` | Measured | Keep finished bytes in the total until the queue empties. **Accept when** the bar never decreases | Not written |
| 19 | **Toasts cover the downloads card** in narrower windows. The offset is fixed at 136 pt but the card is taller | `drive_glass_shell.dart:78`, `:2339-2351` | Seen at 843 pt | Stack toasts on the card's real height. **Accept when** nothing overlaps at 843 or 1100 pt | Not written |
| 20 | **List view is only half a list.** Column headers scroll away; folders stay cards, where ↓ moves right; Kind cuts "SPREADS…" and "PRESENT…"; the size slider does nothing; loading shows cards | `FileListView`, `file_list_view.dart:282`, `:329`; `BrowserState`, `browser_state.dart:850`; `drive_glass_shell.dart:3096` | Measured and seen | Pin the header, step by row in the folder section, use the badge names (Sheets, Slides), hide the slider, add row skeletons. **Accept when** the header stays put, ↓ goes down, and no Kind is cut | Not written |
| 21 | **While a folder loads, the header still names the previous one**, with its item count. The header reads the last result, not the folder being opened | `_PaneHeader`, `drive_glass_shell.dart:3784-3812` | Seen | Take the name from the folder tree and hide the count until results land. **Accept when** a slow folder shows its own name at once | Not written |
| 22 | **Two different toolbar buttons share one icon**: Folders First and New Folder | `GlassToolbar`, `glass_toolbar.dart:221`, `:312` | Seen | Give Folders First its own glyph, for example `folder_copy`. **Accept when** no two toolbar buttons look alike | Not written |
| 23 | **The silent background check is not silent.** Every 60 s the sidebar flashes "Syncing library…" and the sync icon spins, while the page says "Synced". Both test `running` and ignore `quiet` | `_BrandHeader`, `glass_sidebar.dart:715`; `_SyncButtonState`, `glass_toolbar.dart:833`, `:867` | Measured | Test `running && !quiet`. **Accept when** nothing on screen changes during a quiet check | Not written |
| 24 | **A sync failure shows twice**, as a banner and in the activity card, both with raw text such as "dial tcp: lookup…". The friendly copy only appears when there is no error text | `_RecoveryBanner`, `drive_glass_shell.dart:4130-4136` | Seen | Show one of them, friendly text first, the raw error behind Details. **Accept when** going offline shows one plain message | Not written |
| 25 | **The preview panel closes in one frame**, while the details panel and sidebar animate. Crossing 1200 pt also resets a half-typed tag, because the docked and floating panels are separate widgets | `_DriveGlassShellState`, `drive_glass_shell.dart:2221-2237`, `:2285` | Exit measured; reset traced | Use the details panel's transition and a `GlobalKey`. **Accept when** it animates out and the typed tag survives a resize | Not written |
| 26 | **Rating a file moves the stars 10 pt** down under the pointer, because a Clear button appears in the row above | `_PreviewPanelState`, `preview_panel.dart:539-556` | Measured | Give that row a fixed height. **Accept when** the stars do not move | Not written |
| 27 | **No drop feedback while dragging files in.** Swift reports only the drop, so the highlight appears after it | `MainFlutterWindow.swift:701`; `drive_glass_shell.dart:366-380` | Traced | Send drag entered and exited to Dart. **Accept when** the target, or the refusal, shows while hovering | Not written |
| 28 | **Parts of the title bar do not drag the window**: the docked preview's header, and the gap beside the traffic lights when the sidebar is hidden. Both answer double-clicks only | `preview_panel.dart:162-171`, `drive_glass_shell.dart:2034-2048` | Traced | Add the drag handler the toolbar and tabs already have. **Accept when** dragging either area moves the window | Not written |
| 29 | **The activity card's × cancels interrupted transfers** and clears failed ones and the history. Its tooltip only says "Close and clear finished" | `AppState`, `app_state.dart:628`, `:3377` | Traced | × only hides. Keep Clear for clearing. **Accept when** an interrupted transfer can still be resumed after × | Not written |
| 30 | **Cleanup: one click deletes every cached thumbnail**, with no confirmation. The Largest and Oldest rows highlight but do nothing, because no caller passes `onInspectFile` | `_CleanupViewState`, `cleanup_view.dart:801`, `:910` | Traced | Confirm with count and size. Wire the rows or drop the hover. **Accept when** the button asks first and no dead row highlights | Not written |
| 31 | **Bulk Rename and Share open with nothing focused** | `bulk_rename_dialog.dart:838`, `share_sheet.dart:365` | Traced | Focus the first field. **Accept when** you can type straight away | Not written |
| 32 | **Dropdowns in Settings, Smart Folder and Bulk Rename are Material menus**; the rest of the app uses native ones | `GlassDropdown`, `glass_controls.dart:1523` | Traced | Rebuild on the existing `NativeMenuTrigger`. **Accept when** all three open a native menu | Not written |
| 33 | **Missing commands:** Next and Previous Tab; Upload and icons/list exist only in the toolbar | `CommandRegistry`, `command_registry.dart` | Traced | Add them to the Window, File and View menus. **Accept when** all are in the menu bar and in ⌘K | Not written |

### P3: polish

| # | Finding | Where | Evidence | Fix, and accept when |
|---|---|---|---|---|
| 34 | Right-hand edges do not line up: details panel 10 pt from the window edge, toolbar and tabs 14, cards 18, floating preview 20 | `drive_glass_shell.dart:1897-1900`, `:2034-2038`, `:2812` | Measured | One gutter for chrome and panels. **Accept when** those edges share one x |
| 35 | Card rows land on quarter pixels, which softens the hairline borders | `drive_glass_shell.dart:2827-2849` | Measured | Round heights to whole pixels. **Proven**, for rows. **Accept when** every row's y is a whole pixel |
| 36 | Labels and the smaller numbers beside them are centre-aligned, so baselines sit 0.69 pt apart in every sidebar row. A rating badge shifts a card's metadata by 1 pt against its neighbour | `glass_sidebar.dart:946-1100`, `video_card.dart:1069` | Measured | Baseline alignment, and a fixed height for the metadata row. **Accept when** baselines match |
| 37 | The colour label dot touches the file size | `video_card.dart:1071-1094` | Seen | A 4 pt gap. In the scratch copy, not re-checked. **Accept when** the gap shows |
| 38 | Breadcrumb text starts 4 pt right of the title | `MainPaneHeader`, `main_pane_header.dart:209-212` | Measured | No left padding on the first crumb. **Accept when** both start at the same x |
| 39 | Search popover: × floats mid-row, and on closing it disappears at full opacity | `SearchPopover`, `search_popover.dart:200`; `drive_glass_shell.dart:2145` | × seen; exit traced | `Expanded` instead of `Flexible`; use `GlassSurfaceTransition`. **Accept when** × sits at the edge and the popover fades |
| 40 | Move to…: rows with subfolders are taller and their icons sit about 2 pt further right | `_MoveToSheetState`, `move_to_sheet.dart:267-286` | Seen | Same spacer size for leaf rows. **Accept when** all icons share one x |
| 41 | At 843 pt wide, Back and Forward disappear although the toolbar has room for them | `glass_tokens.dart:564` | Seen | Show them from about 412 pt. **Accept when** they show at 843 pt |
| 42 | The sidebar says Recent, the page and tab say Recently Watched, and the tab cuts it to "Recently Watch…" beside an empty strip | `glass_tokens.dart:397` | Measured | One name, or let tabs grow. **Accept when** the tab is not cut |
| 43 | Analytics charts have gridlines without values | `_MonthlyBarChartPainter`, `analytics_view.dart:1080-1256` | Seen | Print the minimum and maximum. **Accept when** a bar's size can be read |
| 44 | Clicking a list row draws the keyboard focus ring; cards avoid this | `_RowState`, `file_list_view.dart:623-635` | Traced | Use the cards' keyboard-only flag. **Accept when** a click draws no ring |
| 45 | Small wording and glyph slips: "1080p ▯" looks like a missing character; one button is labelled with an entire shell command; Cleanup says "No duplicate files" while the sidebar shows 40 | `video_card.dart:896`, `drive_glass_shell.dart:4211`, `cleanup_view.dart:576` | Seen | An icon; "Copy Command"; "No confirmed duplicates". **Accept when** all three are replaced |

### Checked and clean
- **Layout:** no overflow at any tested size, and every dialog fits the minimum window. A scripted resize to 700 × 400 was held at 843 × 533.
- **Precision:** nested corner radii are concentric, spacing comes from tokens, numbers use tabular figures.
- **Rendering:** no Material ripples, one legitimate `MediaQuery.of`, lazy grids and lists, bounded image decodes, no blur inside list items.
- **Motion:** springs keep their velocity when interrupted, ambient tickers stop when idle or unfocused, exiting views take no clicks.
- **Desktop:** standard shortcuts (⌘W, ⌘T, ⌘, ⌘Z, ⇧⌘Z, ⌘F, ⌘A, ⌘I, ⌘⌫, Esc), native context menus, Undo after Trash.
- **Earlier audit:** of its UI items, most are fixed. Still partly open: selection fan-out (now 14) and a few SQLite reads on the UI thread, which you had already parked. `GlassToolbar.build` is one of those call sites (`glass_toolbar.dart:51`).

---

## 4. Fix and re-profile loop

At the time of the audit nothing had been applied; the results here are from a patched copy.

### The existing tests, run on the patched copy

| Check | Result |
|---|---|
| Format and `flutter analyze` on `lib` | Clean |
| Non-UI tests | 933 passed, 2 skipped |
| UI tests | 675 passed, 1 skipped, **4 failed** |

The four failures pin the old look or behaviour, so applying the patch meant updating them, which is done. With their expectations changed, all three files pass, leak checks included:

- `card_focus_ring_test.dart`, "VideoGridCard selection draws the selection look": looks for the border in `decoration`, and finding 15 moves it to `foregroundDecoration`.
- `rebuild_isolation_test.dart`, "menus are re-sent on a selection change, not on ticks": expects a menu send when the selection moves from one file to another, which finding 14 removes.
- `view_state_test.dart`, two density tests: expect exact card heights, and finding 35 rounds them by up to half a point.

**Pixel goldens:** two of eight fail, `chrome_toolbar_dpr1.png` and `chrome_toolbar_dpr2.png`. They fail by the same number of pixels on `main`, on this PR and on the patched copy, so neither the PR nor the patch caused it.

### Not verified
- Frame times and dropped frames, as above. After any fix, the same scenarios can be timed before and after once the Mac is free.
- Full screen (finding 1): the cause is inferred, and the fix has only been compiled. The native Xcode tests were not run on the patched copy.
- The *traced* findings were read in code, not watched on screen.
- Dragging the window edge by mouse: the scripted drag never took hold, so only scripted resizes were tested.
- A 120 Hz display, ultrawide displays, and real trackpad momentum.
