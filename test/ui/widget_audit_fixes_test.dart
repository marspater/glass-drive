import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/conflict_dialog.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/move_to_sheet.dart';
import 'package:drive_glass/ui/widgets/rubber_band.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

const _mp4Mime = 'video/mp4';
const _rootId = 'root';
const _moveToConfirmKey = 'move_to_confirm';
const _fixThumbnail = 'Fix Thumbnail';

ThemeData _theme() => DriveGlassTheme.build(
  brightness: Brightness.dark,
  accentColor: const Color(0xFF007AFF),
);

Widget _host(Widget child) => MaterialApp(
  theme: _theme(),
  home: Scaffold(body: child),
);

DriveFile _file(String id, String mime, {String parent = _rootId}) => DriveFile(
  id: id,
  name: '$id.${mime.split('/').last}',
  parentId: parent,
  relPath: id,
  inMyDrive: true,
  mimeType: mime,
  size: 2048,
  modifiedTime: '2026-11-03T10:00:00Z',
  durationMs: 0,
  width: 0,
  height: 0,
  thumbStatus: 'none',
  lastOpened: 0,
);

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late FakeFileOps ops;
  late GalleryController c;

  Future<void> pumpShell(
    WidgetTester tester, {
    List<DriveFile>? files,
    bool fileServices = true,
    Size size = const Size(1440, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    lib = FakeDriveLibraryService(videos: files);
    host = FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    ops = FakeFileOps();
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: fileServices
          ? () => (ops: ops, uploads: FakeUploads(), drive: FakeShareDrive())
          : null,
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    unawaited(c.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme(),
        home: ListenableBuilder(
          listenable: c,
          builder: (context, _) =>
              DriveGlassShell(controller: c, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('rubber band ignores cards outside the pane bounds', (
    tester,
  ) async {
    final hits = <Set<String>>[];
    Widget item(String id, double top) => Positioned(
      left: 10,
      top: top,
      width: 50,
      height: 50,
      child: RubberBandItem(id: id, child: const SizedBox.expand()),
    );
    await tester.pumpWidget(
      _host(
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 200,
            height: 200,
            child: RubberBandArea(
              onHits: (h, {required additive}) => hits.add(h),
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  item('visible', 160),
                  item('offscreen', 250),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final g = await tester.startGesture(
      const Offset(150, 150),
      kind: PointerDeviceKind.mouse,
    );
    await g.moveTo(const Offset(5, 400));
    await g.up();
    expect(hits.last, <String>{'visible'});
  });

  testWidgets('a debounce catching up to a typed prefix keeps the keystroke', (
    tester,
  ) async {
    await pumpShell(tester);
    final field = find.byKey(const Key('toolbar_search_field'));
    await tester.enterText(field, 'abc');
    // The tab's query lands on an older prefix while the field has focus.
    c.setSearchQueryImmediate('ab');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, 'abc');
  });

  testWidgets('Move to disables the folder the moved item sits in', (
    tester,
  ) async {
    await pumpShell(tester);
    // Browsing My Drive, but the folder inspected sits inside Trips.
    c.openFolderInspector(
      const SubfolderCard(
        id: 'folder_kyoto',
        name: 'Kyoto 2026',
        relPath: 'Trips/Kyoto 2026',
        videoCount: 1,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('details_move')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('move_to_node_folder_trips')));
    await tester.pump();
    await tester.tap(find.byKey(const Key(_moveToConfirmKey)));
    await tester.pumpAndSettle();
    expect(ops.calls.where((e) => e.startsWith('move')), isEmpty);

    await tester.tap(find.byKey(const Key('move_to_node_root')));
    await tester.pump();
    await tester.tap(find.byKey(const Key(_moveToConfirmKey)));
    await tester.pumpAndSettle();
    expect(ops.calls.last, 'move folder_kyoto root');
  });

  testWidgets('Move to allows a parent only some moved items sit in', (
    tester,
  ) async {
    final moved = <String>[];
    final h = FakeHostPlatformBridge();
    addTearDown(h.dispose);
    await tester.pumpWidget(
      _host(
        MoveToSheet(
          hostBridge: h,
          root: const FolderNode(
            id: _rootId,
            name: 'My Drive',
            children: <FolderNode>[FolderNode(id: 'a', name: 'A')],
          ),
          parentFolderIds: const <String?>{'a', _rootId},
          onMove: moved.add,
          onCancel: () {},
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('move_to_node_a')));
    await tester.pump();
    await tester.tap(find.byKey(const Key(_moveToConfirmKey)));
    expect(moved, <String>['a']);
  });

  testWidgets('Settings fixes the remote and config path once files attach', (
    tester,
  ) async {
    Finder confField() => find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          w.controller?.text == c.backendSettings.rcloneConfigPath,
    );
    Future<void> open(WidgetTester tester) async {
      c.openSettings();
      await tester.pumpAndSettle();
    }

    await pumpShell(tester);
    expect(c.app.backendIdentityLocked, isTrue);
    await open(tester);
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.descendant(
              of: find.byKey(const Key('settings_remote_dropdown')),
              matching: find.byType(DropdownButton<String>),
            ),
          )
          .onChanged,
      isNull,
    );
    expect(tester.widget<TextField>(confField()).enabled, isFalse);
  });

  testWidgets('Settings keeps the remote and config path editable before', (
    tester,
  ) async {
    await pumpShell(tester, fileServices: false);
    expect(c.app.backendIdentityLocked, isFalse);
    c.openSettings();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.descendant(
              of: find.byKey(const Key('settings_remote_dropdown')),
              matching: find.byType(DropdownButton<String>),
            ),
          )
          .onChanged,
      isNotNull,
    );
  });

  group('conflict rename validation', () {
    Future<List<String>> pumpRename(WidgetTester tester) async {
      final renamed = <String>[];
      final h = FakeHostPlatformBridge();
      addTearDown(h.dispose);
      await tester.pumpWidget(
        _host(
          SingleChildScrollView(
            child: ConflictDialog(
              hostBridge: h,
              name: 'report.pdf',
              remaining: 1,
              onChoose: (_, _) {},
              onCancel: () {},
              onRename: (name, _) => renamed.add(name),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('conflict_rename_toggle')));
      await tester.pumpAndSettle();
      return renamed;
    }

    testWidgets('rejects slashes, "." and ".." inline', (tester) async {
      final renamed = await pumpRename(tester);
      for (final bad in <String>['a/b.pdf', '.', '..']) {
        await tester.enterText(
          find.byKey(const Key('conflict_rename_field')),
          bad,
        );
        await tester.tap(find.byKey(const Key('conflict_rename_submit')));
        await tester.pump();
        expect(find.byKey(const Key('conflict_rename_error')), findsOneWidget);
      }
      expect(renamed, isEmpty);

      await tester.enterText(
        find.byKey(const Key('conflict_rename_field')),
        'Report.pdf',
      );
      await tester.pump();
      expect(find.byKey(const Key('conflict_rename_error')), findsNothing);
      await tester.tap(find.byKey(const Key('conflict_rename_submit')));
      await tester.pump();
      expect(renamed, <String>['Report.pdf']);
    });
  });

  group('resize handles', () {
    Future<double> dragTwiceBeforeRebuild(
      WidgetTester tester,
      Key handle,
      Key panel,
      double dir,
    ) async {
      final start = tester.getSize(find.byKey(panel)).width;
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(handle)),
        kind: PointerDeviceKind.mouse,
      );
      await g.moveBy(Offset(30 * dir, 0));
      // Two updates land before the next frame rebuilds the panel.
      await g.moveBy(Offset(30 * dir, 0));
      await g.moveBy(Offset(30 * dir, 0));
      await g.up();
      await tester.pumpAndSettle();
      return tester.getSize(find.byKey(panel)).width - start;
    }

    testWidgets('the sidebar follows the whole drag, not the last update', (
      tester,
    ) async {
      await pumpShell(tester);
      final grown = await dragTwiceBeforeRebuild(
        tester,
        const Key('sidebar_resize_handle'),
        const Key('glass_sidebar_container'),
        1,
      );
      expect(grown, greaterThanOrEqualTo(60));
    });

    testWidgets('the preview panel follows the whole drag', (tester) async {
      await pumpShell(tester);
      c.setPreviewPanelOpen(true);
      await tester.pumpAndSettle();
      final grown = await dragTwiceBeforeRebuild(
        tester,
        const Key('preview_panel_resize_handle'),
        const Key('preview_panel_container'),
        -1,
      );
      expect(grown, greaterThanOrEqualTo(60));
    });

    /// Drags the handle [outward] points, then back one: the panel must give
    /// that point up, even when a window cap holds it below its own maximum.
    Future<double> reversalAtCap(
      WidgetTester tester,
      Key handle,
      Key panel,
      double outward,
    ) async {
      final shown = tester.getSize(find.byKey(panel)).width;
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(handle)),
        kind: PointerDeviceKind.mouse,
      );
      await g.moveBy(Offset(30 * outward, 0));
      await g.moveBy(Offset(-1 * outward, 0));
      await g.up();
      await tester.pumpAndSettle();
      return shown - tester.getSize(find.byKey(panel)).width;
    }

    testWidgets('a capped preview panel reverses from its visible width', (
      tester,
    ) async {
      // Just above the auto-collapse width: the sidebar still docks and the
      // window is narrow enough to cap the preview.
      await pumpShell(tester, size: const Size(1040, 800));
      c.setPreviewPanelOpen(true);
      c.setPreviewPanelWidth(GalleryController.maxPreviewPanelWidth);
      await tester.pumpAndSettle();
      final shown = tester
          .getSize(find.byKey(const Key('preview_panel_container')))
          .width;
      expect(
        shown,
        lessThan(GalleryController.maxPreviewPanelWidth),
        reason: 'the window caps the panel below its own maximum',
      );
      expect(
        await reversalAtCap(
          tester,
          const Key('preview_panel_resize_handle'),
          const Key('preview_panel_container'),
          -1,
        ),
        1,
      );
    });

    testWidgets('a capped sidebar reverses from its visible width', (
      tester,
    ) async {
      // The window no longer caps the sidebar anywhere it is docked: the band
      // where that happened (below ~950) is now the auto-collapse zone, so the
      // cap under test is the sidebar's own maximum.
      await pumpShell(tester, size: const Size(1440, 800));
      c.setSidebarWidth(GalleryController.maxSidebarWidth);
      await tester.pumpAndSettle();
      final shown = tester
          .getSize(find.byKey(const Key('glass_sidebar_container')))
          .width;
      expect(shown, GalleryController.maxSidebarWidth);
      expect(
        await reversalAtCap(
          tester,
          const Key('sidebar_resize_handle'),
          const Key('glass_sidebar_container'),
          1,
        ),
        1,
      );
    });
  });

  group('Fix Thumbnail menu entry counts videos', () {
    Future<List<String>> menuTitles(
      WidgetTester tester, {
      required DriveFile file,
      required int selectedVideoCount,
    }) async {
      final h = FakeHostPlatformBridge();
      addTearDown(h.dispose);
      await tester.pumpWidget(
        _host(
          Center(
            child: SizedBox(
              width: 220,
              height: 260,
              child: VideoGridCard(
                video: file,
                thumbsDirPath: '/tmp',
                targetCardWidth: 220,
                selected: true,
                selectedCount: 3,
                selectedVideoCount: selectedVideoCount,
                showFolderPath: false,
                hostBridge: h,
                onPlay: () {},
                onDownload: () {},
                onQuickLook: () {},
                onRevealInFinder: () {},
                onCopyPath: () {},
                onOpenInDriveWeb: () {},
                onSelect: () {},
                onFixThumbnail: () {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(
        find.byType(VideoGridCard),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      return <String>[for (final e in h.contextMenuCalls.last.items) e.title];
    }

    testWidgets('labels the videos, not every selected file', (tester) async {
      final titles = await menuTitles(
        tester,
        file: _file('v', _mp4Mime),
        selectedVideoCount: 1,
      );
      expect(titles, contains(_fixThumbnail));
      expect(titles.any((t) => t.startsWith('Fix Thumbnails')), isFalse);
    });

    testWidgets('is hidden when no selected file is a video', (tester) async {
      final titles = await menuTitles(
        tester,
        file: _file('d', 'application/pdf'),
        selectedVideoCount: 0,
      );
      expect(titles.any((t) => t.startsWith(_fixThumbnail)), isFalse);
    });
  });

  testWidgets('the first right-click on an unselected list row offers Fix '
      'Thumbnail', (tester) async {
    await pumpShell(tester);
    c.setViewMode(GalleryViewMode.list);
    await tester.pumpAndSettle();
    expect(c.selection.ids, isEmpty);
    await tester.tap(
      find.byKey(const Key('list_row_vid_root_4k')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    final titles = <String>[
      for (final e in host.contextMenuCalls.last.items) e.title,
    ];
    expect(titles, contains(_fixThumbnail));
  });

  testWidgets('Cleanup counts only confirmed duplicate groups', (tester) async {
    final a = _file('a', _mp4Mime);
    final b = _file('b', _mp4Mime);
    final p = _file('p', _mp4Mime);
    final q = _file('q', _mp4Mime);
    final dups = DuplicateScanResult(
      groups: <DuplicateGroup>[
        DuplicateGroup(
          id: 'g1',
          confidence: DuplicateConfidence.confirmedIdentical,
          files: <DriveFile>[a, b],
          recommendedKeeperId: 'a',
          keeperReason: 'Oldest copy',
          reclaimableBytes: 2048,
          matchReason: 'Matching MD5 checksum',
          checksumVerified: true,
        ),
        DuplicateGroup(
          id: 'g2',
          confidence: DuplicateConfidence.probable,
          files: <DriveFile>[p, q],
          recommendedKeeperId: 'p',
          keeperReason: 'Oldest copy',
          reclaimableBytes: 2048,
          matchReason: 'Same size',
        ),
      ],
      totalReclaimableBytes: 4096,
      scannedFiles: 4,
      elapsedMs: 1,
    );
    await pumpShell(tester, files: <DriveFile>[a, b, p, q]);
    lib.cleanupOverride = CleanupReport(
      suggestions: const <CleanupSuggestion>[],
      duplicates: dups,
      emptyFolders: const <DriveFolder>[],
      driveTrashBytes: 0,
      driveTrashCount: 0,
      vfsCacheBytes: 0,
      thumbnailCacheBytes: 0,
      thumbnailCacheFiles: 0,
      orphanedThumbnailBytes: 0,
      orphanedThumbnailFiles: 0,
      largestFiles: const <DriveFile>[],
      oldestFiles: const <DriveFile>[],
      totalReclaimableBytes: 4096,
    );
    await tester.tap(find.byKey(const Key('nav_cleanup')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Found 1 duplicate group (1 redundant copy)'),
      findsOneWidget,
    );
  });
}
