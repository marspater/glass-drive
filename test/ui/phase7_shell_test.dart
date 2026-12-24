import 'dart:async';
import 'dart:math' as math;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/file_details_panel.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  Future<
    ({
      FakeDriveLibraryService library,
      FakeHostPlatformBridge host,
      FakeMountController mount,
      FakeFileOps ops,
      GalleryController controller,
    })
  >
  pumpPhase7Shell(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
    FakeDriveLibraryService? library,
    FakeMountController? mount,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final lib =
        library ??
        FakeDriveLibraryService(
          videos: <DriveFile>[
            ...FakeDriveLibraryService.sampleVideos,
            const DriveFile(
              id: 'dup_keep',
              name: 'Demo_Reel.mp4',
              parentId: 'root',
              relPath: 'Demo_Reel.mp4',
              inMyDrive: true,
              mimeType: 'video/mp4',
              size: 50 * 1024 * 1024,
              modifiedTime: '2026-01-10T10:00:00Z',
              durationMs: 60000,
              width: 1920,
              height: 1080,
              thumbStatus: 'ok',
              lastOpened: 0,
              md5: 'abc123',
              shared: true,
            ),
            const DriveFile(
              id: 'dup_copy',
              name: 'Demo_Reel_copy.mp4',
              parentId: 'folder_trips',
              relPath: 'Trips/Demo_Reel_copy.mp4',
              inMyDrive: true,
              mimeType: 'video/mp4',
              size: 50 * 1024 * 1024,
              modifiedTime: '2026-02-10T10:00:00Z',
              durationMs: 60000,
              width: 1920,
              height: 1080,
              thumbStatus: 'ok',
              lastOpened: 0,
              md5: 'abc123',
            ),
            const DriveFile(
              id: 'prob_a',
              name: 'Rough_Cut.mov',
              parentId: 'root',
              relPath: 'Rough_Cut.mov',
              inMyDrive: true,
              mimeType: 'video/quicktime',
              size: 32 * 1024 * 1024,
              modifiedTime: '2026-03-01T10:00:00Z',
              durationMs: 45000,
              width: 1920,
              height: 1080,
              thumbStatus: 'ok',
              lastOpened: 0,
            ),
            const DriveFile(
              id: 'prob_b',
              name: 'Rough_Cut (1).mov',
              parentId: 'folder_studio',
              relPath: 'Studio Reels/Rough_Cut (1).mov',
              inMyDrive: true,
              mimeType: 'video/quicktime',
              size: 32 * 1024 * 1024,
              modifiedTime: '2026-03-05T10:00:00Z',
              durationMs: 45000,
              width: 1920,
              height: 1080,
              thumbStatus: 'ok',
              lastOpened: 0,
            ),
          ],
        );
    lib.driveQuota = DriveStorageQuota(
      limitBytes: 200 * 1024 * 1024 * 1024,
      usageBytes: 85 * 1024 * 1024 * 1024,
      usageInDriveBytes: 80 * 1024 * 1024 * 1024,
      usageInDriveTrashBytes: 5 * 1024 * 1024 * 1024,
      fetchedAt: DateTime.utc(2026, 11, 26, 18, 30),
    );
    lib.snapshots
      ..clear()
      ..addAll(<StorageSnapshot>[
        StorageSnapshot(
          id: 1,
          createdAt: DateTime.utc(2026, 11, 24),
          label: '2026-11-24',
          totalBytes: 76 * 1024 * 1024 * 1024,
          totalFiles: 10,
        ),
        StorageSnapshot(
          id: 2,
          createdAt: DateTime.utc(2026, 11, 25),
          label: '2026-11-25',
          totalBytes: 78 * 1024 * 1024 * 1024,
          totalFiles: 11,
        ),
        StorageSnapshot(
          id: 3,
          createdAt: DateTime.utc(2026, 11, 26),
          label: '2026-11-26',
          totalBytes: 80 * 1024 * 1024 * 1024,
          totalFiles: 12,
        ),
      ]);

    final host = FakeHostPlatformBridge();
    final mountCtrl = mount ?? FakeMountController();
    final centre = TaskCentre(runners: const []);
    final ops = FakeFileOps();
    final uploads = FakeUploads();
    final drive = FakeShareDrive();
    final controller = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: mountCtrl,
      taskCentre: centre,
      createFileServices: () => (ops: ops, uploads: uploads, drive: drive),
      chooseCustomThumbnailImage: () async => '/tmp/custom_thumb.png',
    );

    addTearDown(() async {
      controller.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });

    unawaited(controller.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: MotionScope(
          child: DriveGlassShell(controller: controller, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();

    return (
      library: lib,
      host: host,
      mount: mountCtrl,
      ops: ops,
      controller: controller,
    );
  }

  testWidgets('the sidebar storage meter folds away and stays folded', (
    tester,
  ) async {
    final env = await pumpPhase7Shell(tester, size: const Size(960, 640));
    expect(find.byKey(const Key('sidebar_storage_meter')), findsOneWidget);

    await tester.tap(find.byKey(const Key('sidebar_storage_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('sidebar_storage_meter')), findsNothing);
    expect(find.byKey(const Key('sidebar_mount_status_pill')), findsOneWidget);
    expect(env.controller.storageCollapsed, isTrue);
    expect(env.library.savedUiPreferencesCalls.last.storageCollapsed, isTrue);

    await tester.tap(find.byKey(const Key('sidebar_storage_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('sidebar_storage_meter')), findsOneWidget);
  });

  testWidgets(
    'sidebar footer quota meter & Phase 7 views render with zero overflow at 960x640',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final env = await pumpPhase7Shell(tester, size: const Size(960, 640));

        // Sidebar storage meter displays live quota & freshness.
        expect(find.byKey(const Key('sidebar_storage_meter')), findsOneWidget);
        expect(find.textContaining('85.0 GB / 200 GB'), findsOneWidget);
        expect(
          find.byKey(const Key('sidebar_storage_freshness')),
          findsOneWidget,
        );

        // Tapping storage meter opens Storage Analytics (<200ms, 0 Drive syncs).
        await tester.tap(find.byKey(const Key('sidebar_storage_meter')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('workspace_analytics_view')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('analytics_category_chart')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('analytics_monthly_chart')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('analytics_snapshot_chart')),
          findsOneWidget,
        );
        expect(env.library.startSyncCalls, 0);

        final sidebarScrollable = find.descendant(
          of: find.byKey(const Key('sidebar_folder_tree')),
          matching: find.byType(Scrollable),
        );

        // Navigate to Duplicates view.
        await tester.scrollUntilVisible(
          find.byKey(const Key('nav_duplicates')),
          80,
          scrollable: sidebarScrollable,
        );
        await tester.tap(find.byKey(const Key('nav_duplicates')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('workspace_duplicates_view')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('duplicates_reclaimable_banner')),
          findsOneWidget,
        );

        // Navigate to Cleanup view.
        await tester.scrollUntilVisible(
          find.byKey(const Key('nav_cleanup')),
          80,
          scrollable: sidebarScrollable,
        );
        await tester.tap(find.byKey(const Key('nav_cleanup')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('workspace_cleanup_view')), findsOneWidget);
        expect(
          find.byKey(const Key('cleanup_local_caches_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('cleanup_drive_trash_card')),
          findsOneWidget,
        );

        // Returning to Home restores browser grid.
        await tester.scrollUntilVisible(
          find.byKey(const Key('scope_myDrive')),
          -80,
          scrollable: sidebarScrollable,
        );
        await tester.tap(find.byKey(const Key('scope_myDrive')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('gallery_scroll_view')), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Duplicates view queues hash check and trashes via FileOperationsService after explicit confirmation',
    (tester) async {
      final env = await pumpPhase7Shell(tester);

      await tester.tap(find.byKey(const Key('nav_duplicates')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('workspace_duplicates_view')),
        findsOneWidget,
      );

      // Queue opt-in content hash check on Probable group.
      await tester.tap(find.byKey(const Key('dup_filter_probable')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('dup_verify_hash_fake_dup_prob_a')),
      );
      await tester.pumpAndSettle();
      expect(env.library.queuedHashVerifications, hasLength(1));
      expect(
        env.library.queuedHashVerifications.single,
        containsAll(<String>['prob_a', 'prob_b']),
      );

      // Switch to Confirmed Identical group and test Select All Redundant + Trash confirmation.
      await tester.tap(find.byKey(const Key('dup_filter_confirmedIdentical')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dup_select_all_redundant')), findsOneWidget);
      await tester.tap(find.byKey(const Key('dup_select_all_redundant')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('duplicates_trash_selected')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('duplicates_trash_selected')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('trash_confirm_dialog')), findsOneWidget);
      expect(find.text('Demo_Reel_copy.mp4'), findsWidgets);
      expect(env.ops.calls, isEmpty);

      await tester.tap(find.byKey(const Key('trash_confirm_submit')));
      await tester.pumpAndSettle();
      expect(env.ops.calls, contains('trash dup_copy'));
      expect(env.ops.calls.any((c) => c.contains('dup_keep')), isFalse);
    },
  );

  testWidgets(
    'Cleanup view clears VFS cache and local thumbnail cache without calling Drive sync',
    (tester) async {
      final env = await pumpPhase7Shell(tester);

      await tester.tap(find.byKey(const Key('nav_cleanup')));
      await tester.pumpAndSettle();
      expect(env.library.startSyncCalls, 0);

      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('cleanup_clear_vfs_cache'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cleanup_clear_vfs_cache')));
      await tester.pumpAndSettle();
      expect(env.mount.clearVfsCalls, 1);

      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('cleanup_clear_thumb_cache'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cleanup_clear_thumb_cache')));
      await tester.pumpAndSettle();
      expect(env.library.clearThumbnailCacheCalls, 0);
      await tester.tap(
        find.byKey(const Key('cleanup_confirm_clear_thumb_cache')),
      );
      await tester.pumpAndSettle();
      expect(env.library.clearThumbnailCacheCalls, 1);
    },
  );

  testWidgets(
    'Cleanup trash confirmation dims the whole window, blocks global shortcuts, and Cancel restores focus',
    (tester) async {
      final library = FakeDriveLibraryService();
      library.cleanupOverride = const CleanupReport(
        suggestions: <CleanupSuggestion>[],
        duplicates: DuplicateScanResult(
          groups: <DuplicateGroup>[],
          totalReclaimableBytes: 0,
          scannedFiles: 0,
          elapsedMs: 0,
        ),
        emptyFolders: <DriveFolder>[
          DriveFolder(
            id: 'folder_empty',
            name: 'Old_Empty_Folder',
            parentId: 'root',
            relPath: 'Old_Empty_Folder',
            directCount: 0,
            totalCount: 0,
          ),
        ],
        driveTrashBytes: 0,
        driveTrashCount: 0,
        vfsCacheBytes: 0,
        thumbnailCacheBytes: 0,
        thumbnailCacheFiles: 0,
        orphanedThumbnailBytes: 0,
        orphanedThumbnailFiles: 0,
        largestFiles: <DriveFile>[],
        oldestFiles: <DriveFile>[],
        totalReclaimableBytes: 0,
      );
      final env = await pumpPhase7Shell(tester, library: library);

      await tester.tap(find.byKey(const Key('nav_cleanup')));
      await tester.pumpAndSettle();
      final trashButton = find.byKey(const Key('cleanup_trash_empty_folders'));
      await Scrollable.ensureVisible(
        tester.element(trashButton),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();

      // Focus the trash button the way a keyboard user would reach it.
      final buttonNode = Focus.of(
        tester.element(
          find.descendant(of: trashButton, matching: find.byType(Text)).first,
        ),
      );
      buttonNode.requestFocus();
      await tester.pump();
      expect(buttonNode.hasPrimaryFocus, isTrue);

      await tester.tap(trashButton);
      await tester.pumpAndSettle();

      // One window-wide scrim, hoisted into the shell (not the view's own).
      expect(find.byKey(const Key('trash_confirm_dialog')), findsOneWidget);
      final scrim = find.byKey(const Key('modal_scrim'));
      expect(scrim, findsOneWidget);
      expect(tester.getRect(scrim), Offset.zero & const Size(1280, 800));
      expect(
        find.byKey(const ValueKey<String>('cleanup_trash_confirm_modal')),
        findsNothing,
      );
      // Focus is trapped in the dialog.
      expect(buttonNode.hasFocus, isFalse);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<GlassModalScrim>(),
        isNotNull,
      );

      // Global shortcuts do nothing behind the modal.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(env.controller.searchPopoverOpen, isFalse);
      expect(find.byKey(const Key('command_palette_surface')), findsNothing);
      expect(find.byKey(const Key('trash_confirm_dialog')), findsOneWidget);

      await tester.tap(find.byKey(const Key('trash_confirm_cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('trash_confirm_dialog')), findsNothing);
      expect(env.ops.calls, isEmpty);
      expect(buttonNode.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'CustomThumbnailSheet opens from FileDetailsPanel and VideoGridCard context menu and applies thumbnail',
    (tester) async {
      final env = await pumpPhase7Shell(tester);

      // Select a video and invoke FileDetailsPanel, then tap Choose Thumbnail….
      await tester.tap(find.byKey(const Key('video_card_vid_root_4k')));
      env.controller.showDetails();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('details_choose_thumbnail')), findsOneWidget);

      await tester.tap(find.byKey(const Key('details_choose_thumbnail')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('custom_thumbnail_sheet')), findsOneWidget);

      // Sample 5 frames and apply best candidate.
      await tester.tap(find.byKey(const Key('thumb_sample_frames')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('thumb_apply')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('custom_thumbnail_sheet')), findsNothing);
      expect(env.library.customThumbnailCalls, hasLength(1));
      expect(env.library.customThumbnailCalls.single.fileId, 'vid_root_4k');

      // Right-click VideoGridCard -> Choose Thumbnail… also opens the sheet.
      final cardCenter = tester.getCenter(
        find.byKey(const Key('video_card_vid_root_4k')),
      );
      env.host.nextContextMenuResult = 'choose_thumbnail';
      await tester.tapAt(cardCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(
        env.host.contextMenuCalls.last.items.map((e) => e.title),
        contains('Choose Thumbnail…'),
      );
      expect(find.byKey(const Key('custom_thumbnail_sheet')), findsOneWidget);
    },
  );

  for (final width in <double>[760, 1280]) {
    testWidgets(
      'search popover stays inside the window and under the capsule at $width wide',
      (tester) async {
        await pumpPhase7Shell(tester, size: Size(width, 720));
        final field = find.byKey(const Key('toolbar_search_field'));
        await tester.tap(field);
        await tester.pumpAndSettle();
        final popover = tester.getRect(
          find.byKey(const Key('search_popover_surface')),
        );
        final fieldRect = tester.getRect(field);
        expect(
          popover.right,
          lessThanOrEqualTo(width - GlassSpace.windowInset + 0.5),
        );
        expect(popover.left, greaterThanOrEqualTo(0));
        expect(popover.top, greaterThanOrEqualTo(fieldRect.bottom - 2));
        // Left-aligned with the capsule whenever it fits: shifted only by
        // what the window edge forces.
        final forced = math.max(
          0.0,
          fieldRect.left + popover.width - (width - GlassSpace.windowInset),
        );
        expect(fieldRect.left - popover.left, lessThan(forced + 48));
      },
    );
  }

  testWidgets('leaving the app mid-rename sends nothing to Drive; Esc '
      'cancels; a click elsewhere in the app still commits', (tester) async {
    final names = <String>[];
    final elsewhere = FocusNode();
    addTearDown(elsewhere.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: Column(
            children: <Widget>[
              Focus(
                focusNode: elsewhere,
                child: const SizedBox(width: 10, height: 10),
              ),
              Expanded(
                child: FileDetailsPanel(
                  hostBridge: (() {
                    final h = FakeHostPlatformBridge();
                    addTearDown(h.dispose);
                    return h;
                  })(),
                  preview: const SizedBox(),
                  item: const FileDetailsData(
                    id: 'a',
                    name: 'Beach.mov',
                    location: 'My Drive',
                    modified: 'Nov 26, 2026',
                    sizeBytes: 2048,
                  ),
                  totalBytes: 2048,
                  onRename: names.add,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final field = find.byKey(const Key('details_name_field'));
    await tester.tap(find.byKey(const Key('details_rename')));
    await tester.pump();
    await tester.enterText(field, 'Bea');

    // Cmd-Tab away. On macOS FocusManager takes focus off the field (to the
    // root scope) when the app goes inactive and gives it back on resume;
    // the test platform (Android) skips that, so move it here.
    final suspended = FocusManager.instance.primaryFocus!;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    suspended.unfocus();
    await tester.pump();
    expect(suspended.hasFocus, isFalse);
    expect(names, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    suspended.requestFocus();
    await tester.pump();
    expect(names, isEmpty);
    expect(field, findsOneWidget);

    // Esc cancels without renaming.
    await tester.tap(field);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(field, findsNothing);
    expect(names, isEmpty);

    // Focus moving to another control in the app commits, as in Finder.
    await tester.tap(find.byKey(const Key('details_rename')));
    await tester.pump();
    await tester.enterText(field, 'Beach 2.mov');
    elsewhere.requestFocus();
    await tester.pump();
    expect(names, <String>['Beach 2.mov']);
  });
}
