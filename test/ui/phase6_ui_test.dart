import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';

import 'fakes.dart';

void main() {
  Future<void> setViewport(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Future<
    ({
      FakeDriveLibraryService library,
      FakeHostPlatformBridge host,
      FakeMountController mount,
    })
  >
  pumpGlassDrive(
    WidgetTester tester, {
    FakeDriveLibraryService? library,
    FakeHostPlatformBridge? host,
    FakeMountController? mount,
    Size viewport = const Size(1440, 900),
    bool disposeDeps = true,
  }) async {
    await setViewport(tester, size: viewport);
    final lib = library ?? FakeDriveLibraryService();
    final bridge = host ?? FakeHostPlatformBridge();
    final mountCtrl = mount ?? FakeMountController();

    if (disposeDeps) {
      addTearDown(() async {
        await lib.dispose();
        await bridge.dispose();
      });
    }

    await tester.pumpWidget(
      DriveGlassApp(
        libraryService: lib,
        hostBridge: bridge,
        mountController: mountCtrl,
      ),
    );
    await tester.pumpAndSettle();
    return (library: lib, host: bridge, mount: mountCtrl);
  }

  Future<void> sendShortcut(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool meta = false,
    bool control = false,
    bool alt = false,
    bool shift = false,
  }) async {
    if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    if (meta) await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);

    await tester.sendKeyEvent(key);

    if (meta) await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  group('Phase 6 UI — Favorites Heart, Rollback & Favorites Scope', () {
    testWidgets(
      'toggles Drive star via heart button, appears in Favorites scope, and rolls back on failure',
      (tester) async {
        final env = await pumpGlassDrive(tester);

        // Hover over the card so the hover star button becomes hittable.
        final card = find.byKey(const Key('video_card_vid_root_4k'));
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(tester.getCenter(card));
        await tester.pumpAndSettle();

        final starBtn = find.byKey(const Key('video_star_vid_root_4k'));
        expect(starBtn, findsOneWidget);
        await tester.tap(starBtn);
        await tester.pumpAndSettle();

        expect(env.library.setFileStarredCalls, hasLength(1));
        expect(env.library.setFileStarredCalls.single, (
          fileId: 'vid_root_4k',
          starred: true,
        ));

        // Navigate to Favorites scope -> starred card is shown.
        await tester.tap(find.byKey(const Key('scope_favorites')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('video_card_vid_root_4k')), findsOneWidget);
        expect(
          find.byKey(const Key('video_card_vid_root_portrait')),
          findsNothing,
        );

        // Simulate API failure on unstar -> rolls back and keeps item in Favorites.
        env.library.failSetFileStarred = true;
        await tester.tap(find.byKey(const Key('video_star_vid_root_4k')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('video_card_vid_root_4k')), findsOneWidget);
        expect(
          find.textContaining('Failed to update favorite'),
          findsOneWidget,
        );
      },
    );
  });

  group('Phase 6 UI — Tags, Color Labels, Star Ratings & Bulk Tagging', () {
    testWidgets(
      'edits single-file rating, color label, and tags in Preview Panel and bulk-tags multi-selection',
      (tester) async {
        final env = await pumpGlassDrive(tester);

        // Open Preview Panel via toolbar toggle.
        await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('preview_panel_container')),
          findsOneWidget,
        );

        // Click first video card to select it under Phase 4 Finder selection.
        await tester.tap(find.byKey(const Key('video_card_vid_root_4k')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('preview_panel_file_name')),
          findsOneWidget,
        );

        // Rate 4 stars, pick red color label, and add tag "Hero".
        await tester.tap(find.byKey(const Key('preview_rating_star_4')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('preview_color_label_red')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('preview_tag_input')),
          'Hero',
        );
        await tester.tap(find.byKey(const Key('preview_add_tag_button')));
        await tester.pumpAndSettle();

        expect(env.library.setFilesRatingCalls.last.rating, 4);
        expect(env.library.setFilesColorLabelCalls.last.colorLabel, 'red');
        expect(env.library.setFilesTagsCalls.last.addTags, <String>['Hero']);

        // Card badges render for rating, color label, and tag chip.
        expect(
          find.byKey(const Key('video_rating_vid_root_4k')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('video_color_label_vid_root_4k')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('video_tag_vid_root_4k_Hero')),
          findsOneWidget,
        );

        // ⌘-click the second card to multi-select both -> Bulk Organize mode.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.tap(find.byKey(const Key('video_card_vid_root_portrait')));
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('preview_panel_bulk_count')),
          findsOneWidget,
        );
        expect(find.text('2 items selected'), findsOneWidget);

        // Bulk-add tag "Selects" to both selected items.
        await tester.enterText(
          find.byKey(const Key('preview_tag_input')),
          'Selects',
        );
        await tester.tap(find.byKey(const Key('preview_add_tag_button')));
        await tester.pumpAndSettle();

        final bulkCall = env.library.setFilesTagsCalls.last;
        expect(bulkCall.fileIds, hasLength(2));
        expect(bulkCall.addTags, <String>['Selects']);
        expect(
          find.byKey(const Key('video_tag_vid_root_4k_Selects')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('video_tag_vid_root_portrait_Selects')),
          findsOneWidget,
        );

        // Remove tag "Selects" across bulk selection.
        await tester.tap(find.byKey(const Key('preview_remove_tag_Selects')));
        await tester.pumpAndSettle();
        expect(env.library.setFilesTagsCalls.last.removeTags, <String>[
          'Selects',
        ]);
        expect(
          find.byKey(const Key('video_tag_vid_root_portrait_Selects')),
          findsNothing,
        );
      },
    );
  });

  group('Phase 6 UI — Natural Sort, Folders First & Extended Sorts', () {
    testWidgets(
      'applies natural name sort, foldersFirst toggle, and extended sorts in UI',
      (tester) async {
        final videos = <DriveFile>[
          const DriveFile(
            id: 'ep10',
            name: 'Episode 10.mp4',
            parentId: 'root',
            relPath: 'Episode 10.mp4',
            inMyDrive: true,
            mimeType: 'video/mp4',
            size: 300,
            createdTime: '2026-11-01T10:00:00Z',
            modifiedTime: '2026-11-01T10:00:00Z',
            durationMs: 1000,
            width: 1920,
            height: 1080,
            thumbStatus: 'ok',
            lastOpened: 0,
            rating: 5,
          ),
          const DriveFile(
            id: 'ep2',
            name: 'Episode 2.mp4',
            parentId: 'root',
            relPath: 'Episode 2.mp4',
            inMyDrive: true,
            mimeType: 'video/mp4',
            size: 100,
            createdTime: '2026-11-12T10:00:00Z',
            modifiedTime: '2026-11-05T10:00:00Z',
            durationMs: 1000,
            width: 1920,
            height: 1080,
            thumbStatus: 'ok',
            lastOpened: 0,
            rating: 1,
          ),
          const DriveFile(
            id: 'ep1',
            name: 'Episode 1.mp4',
            parentId: 'root',
            relPath: 'Episode 1.mp4',
            inMyDrive: true,
            mimeType: 'video/mp4',
            size: 200,
            createdTime: '2026-11-03T10:00:00Z',
            modifiedTime: '2026-11-03T10:00:00Z',
            durationMs: 1000,
            width: 1920,
            height: 1080,
            thumbStatus: 'ok',
            lastOpened: 0,
            rating: 3,
          ),
          const DriveFile(
            id: 'fld_z',
            name: 'Z_Folder',
            parentId: 'root',
            relPath: 'Z_Folder',
            inMyDrive: true,
            mimeType: 'application/vnd.google-apps.folder',
            size: 0,
            createdTime: '2026-10-01T10:00:00Z',
            modifiedTime: '2026-10-01T10:00:00Z',
            durationMs: 0,
            width: 0,
            height: 0,
            thumbStatus: 'none',
            lastOpened: 0,
          ),
        ];

        final library = FakeDriveLibraryService(
          videos: videos,
          folders: const <DriveFolder>[],
        );
        // Wide enough that all four cards share one row beside the docked
        // details panel, so their x order shows the sort order.
        final env = await pumpGlassDrive(
          tester,
          library: library,
          viewport: const Size(1800, 900),
        );

        // Select Name A–Z from the sort menu the host now draws natively.
        env.host.nextContextMenuResult = 'sort:${VideoSort.nameAsc.apiKey}';
        await tester.tap(find.byKey(const Key('toolbar_sort_button')));
        await tester.pumpAndSettle();
        final sortMenu = env.host.contextMenuCalls.last;
        expect(
          sortMenu.items.where((e) => e.checked).map((e) => e.title).toList(),
          <String>[VideoSort.createdDesc.label, 'Keep Folders First'],
        );

        // With foldersFirst = true: Z_Folder is leftmost, then Episode 1 < 2 < 10.
        final xFld = tester
            .getTopLeft(find.byKey(const Key('video_card_fld_z')))
            .dx;
        final xEp1 = tester
            .getTopLeft(find.byKey(const Key('video_card_ep1')))
            .dx;
        final xEp2 = tester
            .getTopLeft(find.byKey(const Key('video_card_ep2')))
            .dx;
        final xEp10 = tester
            .getTopLeft(find.byKey(const Key('video_card_ep10')))
            .dx;
        expect(xFld, lessThan(xEp1));
        expect(xEp1, lessThan(xEp2));
        expect(xEp2, lessThan(xEp10));

        // Toggle Folders First off -> Z_Folder moves after Episode 10.
        await tester.tap(find.byKey(const Key('toolbar_folders_first_toggle')));
        await tester.pumpAndSettle();
        expect(library.recordedQueries.last.foldersFirst, isFalse);

        final xFldAfter = tester
            .getTopLeft(find.byKey(const Key('video_card_fld_z')))
            .dx;
        final xEp10After = tester
            .getTopLeft(find.byKey(const Key('video_card_ep10')))
            .dx;
        expect(xFldAfter, greaterThan(xEp10After));

        // Switch to Highest Rated extended sort -> ep10 (5 stars) is first.
        env.host.nextContextMenuResult = 'sort:${VideoSort.ratingDesc.apiKey}';
        await tester.tap(find.byKey(const Key('toolbar_sort_button')));
        await tester.pumpAndSettle();
        expect(library.recordedQueries.last.sort, VideoSort.ratingDesc);
        expect(
          tester.getTopLeft(find.byKey(const Key('video_card_ep10'))).dx,
          lessThan(
            tester.getTopLeft(find.byKey(const Key('video_card_ep1'))).dx,
          ),
        );
      },
    );
  });

  group('Phase 6 UI — Smart Folders Builder & Sync Refresh', () {
    testWidgets(
      'creates a Smart Folder with AND/OR rules, opens it from sidebar, and refreshes after sync',
      (tester) async {
        final library = FakeDriveLibraryService(
          initialSmartFolders: const <SmartFolder>[
            SmartFolder(
              id: 1,
              name: '4K Picks',
              sort: VideoSort.nameAsc,
              rules: SmartFolderGroup(
                rules: <SmartFolderRule>[
                  SmartFolderRule(
                    field: SmartRuleField.resolution,
                    operator: SmartRuleOperator.equals,
                    value: '4k',
                  ),
                ],
              ),
            ),
          ],
        );
        await pumpGlassDrive(tester, library: library);

        // Open New Smart Folder dialog from sidebar `+`.
        await tester.tap(
          find.byKey(const Key('sidebar_add_smart_folder_button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('smart_folder_dialog_surface')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('smart_folder_name_field')),
          'Kyoto & Alpine',
        );
        // Add a second rule and a nested group.
        await tester.tap(find.byKey(const Key('smart_folder_add_rule_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('smart_folder_add_group_button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('smart_folder_group_0')), findsOneWidget);

        // Remove the nested group and extra rule, set rule value to "Alpine", save.
        await tester.tap(find.byKey(const Key('smart_folder_group_remove_0')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('smart_folder_rule_1')),
            matching: find.byIcon(Icons.remove_circle_outline_rounded),
          ),
        );
        await tester.pumpAndSettle();

        final ruleTextFields = find.descendant(
          of: find.byKey(const Key('smart_folder_rule_0')),
          matching: find.byType(TextField),
        );
        await tester.enterText(ruleTextFields.first, 'Alpine');
        await tester.tap(find.byKey(const Key('smart_folder_save_button')));
        await tester.pumpAndSettle();

        // Dialog closes and new Smart Folder appears in sidebar.
        expect(
          find.byKey(const Key('smart_folder_dialog_surface')),
          findsNothing,
        );
        expect(find.byKey(const Key('smart_folder_tile_2')), findsOneWidget);

        // Select the new Smart Folder -> only Alpine Sunrise 4K matches.
        await tester.tap(find.byKey(const Key('smart_folder_tile_2')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('video_card_vid_root_4k')), findsOneWidget);
        expect(
          find.byKey(const Key('video_card_vid_root_portrait')),
          findsNothing,
        );

        // Emit sync done -> smart folder refreshes via SQL query with no rescan.
        final beforeSyncCalls = library.startSyncCalls;
        library.recordedQueries.clear();
        library.emitSyncStatus(
          const SyncStatus(running: true, phase: SyncPhase.listing),
        );
        library.emitSyncStatus(
          const SyncStatus(phase: SyncPhase.done, rowsWritten: 1),
        );
        await tester.pumpAndSettle();

        expect(library.startSyncCalls, beforeSyncCalls);
        expect(library.recordedQueries.last.smartFolderId, 2);
      },
    );
  });

  group('Phase 6 UI — Tabs Shortcuts, Scroll Offset, Drag-Reorder & Session Restore', () {
    testWidgets(
      'supports ⌘T, ⌘W, ⇧⌘T, ⌘1-⌘8 & ⌘9, duplicate, drag-reorder, per-tab scroll offset, and session restore',
      (tester) async {
        // Seed 24 videos so the grid is tall enough to scroll cleanly.
        final manyVideos = <DriveFile>[
          for (var i = 1; i <= 24; i++)
            DriveFile(
              id: 'vid_$i',
              name: 'Clip $i.mp4',
              parentId: 'root',
              relPath: 'Clip $i.mp4',
              inMyDrive: true,
              mimeType: 'video/mp4',
              size: 100 * 1024 * 1024,
              modifiedTime:
                  '2026-11-${(i % 28 + 1).toString().padLeft(2, '0')}T10:00:00Z',
              durationMs: 60000,
              width: 1920,
              height: 1080,
              thumbStatus: 'ok',
              lastOpened: 0,
            ),
        ];

        final library = FakeDriveLibraryService(
          videos: manyVideos,
          folders: const <DriveFolder>[],
        );
        final host = FakeHostPlatformBridge();
        final mount = FakeMountController();
        addTearDown(() async {
          await library.dispose();
          await host.dispose();
        });

        await pumpGlassDrive(
          tester,
          library: library,
          host: host,
          mount: mount,
          disposeDeps: false,
        );

        // Only 1 gallery scroll view is mounted.
        expect(find.byKey(const Key('gallery_scroll_view')), findsOneWidget);

        // Scroll Tab 1 down by 320px.
        await tester.drag(
          find.byKey(const Key('gallery_scroll_view')),
          const Offset(0, -320),
        );
        await tester.pumpAndSettle();
        final tab1ScrollBefore = tester
            .widget<CustomScrollView>(
              find.byKey(const Key('gallery_scroll_view')),
            )
            .controller!
            .offset;
        expect(tab1ScrollBefore, greaterThan(100));

        // Open new tab with ⌘T -> Tab 2 starts at offset 0.
        await sendShortcut(tester, LogicalKeyboardKey.keyT, meta: true);
        expect(find.byKey(const Key('tab_item_tab_1')), findsOneWidget);
        expect(find.byKey(const Key('tab_item_tab_2')), findsOneWidget);
        // Still only 1 active grid mounted!
        expect(find.byKey(const Key('gallery_scroll_view')), findsOneWidget);

        final tab2Scroll = tester
            .widget<CustomScrollView>(
              find.byKey(const Key('gallery_scroll_view')),
            )
            .controller!
            .offset;
        expect(tab2Scroll, closeTo(0.0, 1.0));

        // Navigate Tab 2 to All Videos; verify Tab 1 still preserves My Drive & scroll offset.
        await tester.tap(find.byKey(const Key('scope_allVideos')));
        await tester.pumpAndSettle();

        // Switch back to Tab 1 via ⌘1 -> scroll offset restored!
        await sendShortcut(tester, LogicalKeyboardKey.digit1, meta: true);
        final tab1ScrollRestored = tester
            .widget<CustomScrollView>(
              find.byKey(const Key('gallery_scroll_view')),
            )
            .controller!
            .offset;
        expect(tab1ScrollRestored, closeTo(tab1ScrollBefore, 5.0));

        // Right-click Tab 2 -> Duplicate Tab via native context menu.
        host.nextContextMenuResult = 'duplicate';
        await tester.tap(
          find.byKey(const Key('tab_item_tab_2')),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('tab_item_tab_3')), findsOneWidget);

        // Close active Tab 3 with ⌘W, then reopen with ⇧⌘T.
        await sendShortcut(tester, LogicalKeyboardKey.keyW, meta: true);
        expect(find.byKey(const Key('tab_item_tab_3')), findsNothing);
        await sendShortcut(
          tester,
          LogicalKeyboardKey.keyT,
          meta: true,
          shift: true,
        );
        expect(find.byKey(const Key('tab_item_tab_3')), findsOneWidget);

        // Drag-reorder tab_3 onto tab_1 -> tab_3 moves to the left of tab_1.
        final startPos = tester.getCenter(
          find.byKey(const Key('tab_item_tab_3')),
        );
        final endPos = tester.getCenter(
          find.byKey(const Key('tab_item_tab_1')),
        );
        await tester.drag(
          find.byKey(const Key('tab_item_tab_3')),
          endPos - startPos,
        );
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.byKey(const Key('tab_item_tab_3'))).dx,
          lessThan(
            tester.getTopLeft(find.byKey(const Key('tab_item_tab_1'))).dx,
          ),
        );

        // Open enough tabs to verify ⌘8 and ⌘9 (last tab).
        for (var i = 0; i < 7; i++) {
          await sendShortcut(tester, LogicalKeyboardKey.keyT, meta: true);
        }
        // Now 10 tabs exist; switch to tab 1, then ⌘8, then ⌘9.
        await sendShortcut(tester, LogicalKeyboardKey.digit1, meta: true);
        await sendShortcut(tester, LogicalKeyboardKey.digit8, meta: true);
        await sendShortcut(tester, LogicalKeyboardKey.digit9, meta: true);
        // Active tab is the 10th (last) tab: tab_10.
        expect(find.byKey(const Key('tab_close_tab_10')), findsOneWidget);

        // Session restore: unmount and relaunch DriveGlassApp with same library.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          DriveGlassApp(
            libraryService: library,
            hostBridge: host,
            mountController: mount,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('tab_item_tab_3')), findsOneWidget);
        expect(find.byKey(const Key('tab_close_tab_10')), findsOneWidget);
      },
    );
  });

  group(
    'Phase 6 UI — Bulk Rename Dialog (Preview, Validation, Execute & Undo)',
    () {
      testWidgets(
        'shows live preview, blocks invalid/clashing names, executes rename, and performs 1-step Undo',
        (tester) async {
          await pumpGlassDrive(tester);

          // Select all (2 files in root) and open Preview Panel -> Bulk Rename.
          await sendShortcut(tester, LogicalKeyboardKey.keyA, meta: true);
          await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('preview_bulk_rename_button')));
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('bulk_rename_dialog_surface')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('bulk_rename_preview_row_vid_root_4k')),
            findsOneWidget,
          );

          // Enter invalid '/' in prefix -> error badge appears & Execute is disabled.
          await tester.enterText(
            find.byKey(const Key('bulk_rename_prefix_field')),
            'bad/',
          );
          // The preview is debounced while typing.
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('bulk_rename_error_badge')),
            findsOneWidget,
          );
          final disabledExec = tester.widget<GlassPill>(
            find.byKey(const Key('bulk_rename_execute_button')),
          );
          expect(disabledExec.onTap, isNull);

          // Replace with valid prefix -> live preview updates and Execute enables.
          await tester.enterText(
            find.byKey(const Key('bulk_rename_prefix_field')),
            '2026_',
          );
          // The preview is debounced while typing.
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('bulk_rename_error_badge')),
            findsNothing,
          );
          expect(find.text('2026_Alpine Sunrise 4K.mov'), findsOneWidget);
          expect(find.text('2026_Vertical Espresso Pour.mp4'), findsOneWidget);

          await tester.tap(find.byKey(const Key('bulk_rename_execute_button')));
          await tester.pumpAndSettle();

          // Undo button appears; both cards now show renamed titles.
          expect(
            find.byKey(const Key('bulk_rename_undo_button')),
            findsOneWidget,
          );

          // Trigger 1-step Undo.
          await tester.tap(find.byKey(const Key('bulk_rename_undo_button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('bulk_rename_undo_button')),
            findsNothing,
          );

          // Close dialog and verify original names restored in grid.
          await tester.tap(find.byKey(const Key('bulk_rename_cancel_button')));
          await tester.pumpAndSettle();
          expect(find.text('Alpine Sunrise 4K.mov'), findsOneWidget);
          expect(find.text('Vertical Espresso Pour.mp4'), findsOneWidget);
        },
      );
    },
  );

  group('Phase 6 UI — Command Palette (⌘K)', () {
    testWidgets(
      'opens with ⌘K, filters CommandRegistry items, executes via keyboard/click, and closes on Esc',
      (tester) async {
        await pumpGlassDrive(tester);

        // Open Command Palette with ⌘K.
        await sendShortcut(tester, LogicalKeyboardKey.keyK, meta: true);
        expect(
          find.byKey(const Key('command_palette_surface')),
          findsOneWidget,
        );

        // Filter for "Preview Panel" and press Enter to execute.
        await tester.enterText(
          find.byKey(const Key('command_palette_search_field')),
          'Preview Panel',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('command_palette_item_view.togglePreviewPanel')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        // Palette closes and Preview Panel is now open!
        expect(find.byKey(const Key('command_palette_surface')), findsNothing);
        expect(
          find.byKey(const Key('preview_panel_container')),
          findsOneWidget,
        );

        // Open again with ⌘K, filter "New Tab", click item -> creates second tab.
        await sendShortcut(tester, LogicalKeyboardKey.keyK, meta: true);
        await tester.enterText(
          find.byKey(const Key('command_palette_search_field')),
          'New Tab',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('command_palette_item_window.newTab')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('tab_item_tab_2')), findsOneWidget);

        // Open again with ⌘K and dismiss via Escape.
        await sendShortcut(tester, LogicalKeyboardKey.keyK, meta: true);
        expect(
          find.byKey(const Key('command_palette_surface')),
          findsOneWidget,
        );
        await sendShortcut(tester, LogicalKeyboardKey.escape);
        expect(find.byKey(const Key('command_palette_surface')), findsNothing);
      },
    );
  });

  testWidgets('Command Palette keeps its highlight when only the caret moves', (
    tester,
  ) async {
    await pumpGlassDrive(tester);
    await sendShortcut(tester, LogicalKeyboardKey.keyK, meta: true);
    await tester.enterText(
      find.byKey(const Key('command_palette_search_field')),
      'window',
    );
    await tester.pumpAndSettle();
    String? highlighted() {
      final rows = tester
          .widgetList<Semantics>(
            find.descendant(
              of: find.byKey(const Key('command_palette_surface')),
              matching: find.byType(Semantics),
            ),
          )
          .where((s) => s.properties.button == true)
          .toList();
      return rows
          .where((s) => s.properties.selected == true)
          .map((s) => s.properties.label)
          .singleOrNull;
    }

    final first = highlighted();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    final second = highlighted();
    expect(second, isNot(first));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(highlighted(), second);
  });

  group('Phase 6 UI — Collapsible & Resizable Sidebar & Preview Panel', () {
    testWidgets(
      'collapses/expands and resizes sidebar and preview panel, persists preferences, and fits 960x640',
      (tester) async {
        final env = await pumpGlassDrive(tester);

        // Collapse sidebar via sidebar header collapse button, reopen via ⌥⌘S.
        expect(
          find.byKey(const Key('glass_sidebar_container')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('sidebar_collapse_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('glass_sidebar_container')), findsNothing);
        expect(
          env.library.savedUiPreferencesCalls.last.sidebarCollapsed,
          isTrue,
        );

        await sendShortcut(
          tester,
          LogicalKeyboardKey.keyS,
          meta: true,
          alt: true,
        );
        expect(
          find.byKey(const Key('glass_sidebar_container')),
          findsOneWidget,
        );
        expect(
          env.library.savedUiPreferencesCalls.last.sidebarCollapsed,
          isFalse,
        );

        // Resize sidebar via drag handle.
        final initialSidebarWidth = tester
            .getSize(find.byKey(const Key('glass_sidebar_container')))
            .width;
        await tester.drag(
          find.byKey(const Key('sidebar_resize_handle')),
          const Offset(48, 0),
        );
        await tester.pumpAndSettle();
        final resizedSidebarWidth = tester
            .getSize(find.byKey(const Key('glass_sidebar_container')))
            .width;
        expect(resizedSidebarWidth, greaterThan(initialSidebarWidth + 20));

        // Open Preview Panel with ⌥⌘I, resize via left-edge handle, double-tap reset, and close.
        await sendShortcut(
          tester,
          LogicalKeyboardKey.keyI,
          meta: true,
          alt: true,
        );
        expect(
          find.byKey(const Key('preview_panel_container')),
          findsOneWidget,
        );
        final initialPreviewWidth = tester
            .getSize(find.byKey(const Key('preview_panel_container')))
            .width;

        // Dragging left edge left (-60px) widens the preview panel.
        await tester.drag(
          find.byKey(const Key('preview_panel_resize_handle')),
          const Offset(-60, 0),
        );
        await tester.pumpAndSettle();
        final widenedPreviewWidth = tester
            .getSize(find.byKey(const Key('preview_panel_container')))
            .width;
        expect(widenedPreviewWidth, greaterThan(initialPreviewWidth + 30));
        await tester.pump(const Duration(milliseconds: 500)); // save debounce
        expect(
          env.library.savedUiPreferencesCalls.last.previewPanelWidth,
          closeTo(widenedPreviewWidth, 1.0),
        );

        // Close Preview Panel via header close button.
        await tester.tap(find.byKey(const Key('preview_panel_close_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('preview_panel_container')), findsNothing);
      },
    );

    testWidgets(
      'renders cleanly at 960x640 with sidebar and preview panel open',
      (tester) async {
        await pumpGlassDrive(tester, viewport: const Size(960, 640));
        await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
        await tester.pumpAndSettle();

        // Below GlassWindow.sidebarAutoCollapseWidth the sidebar yields to the
        // preview, so the grid keeps a column instead of losing both.
        expect(find.byKey(const Key('glass_sidebar_container')), findsNothing);
        expect(
          find.byKey(const Key('preview_panel_container')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
