import 'dart:async';
import 'dart:math' as math;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/analytics_view.dart';
import 'package:drive_glass/ui/widgets/cleanup_view.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/file_details_panel.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart'
    show GlassFocusRingPainter;
import 'package:drive_glass/ui/widgets/main_pane_header.dart';
import 'package:drive_glass/ui/widgets/subfolder_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      theme: DriveGlassTheme.build(
        brightness: Brightness.dark,
        accentColor: const Color(0xFF007AFF),
      ),
      home: Scaffold(body: child),
    );
  }

  group('Per-folder generic artwork & UI polish', () {
    test('UiPreferences round-trips genericArtFolderIds in JSON', () {
      const prefs = UiPreferences(
        genericArtFolderIds: <String>{'folder_b', 'folder_a'},
      );
      final encoded = prefs.toJson();
      expect(encoded['genericArtFolderIds'], <String>['folder_a', 'folder_b']);

      final decoded = UiPreferences.fromJson(encoded);
      expect(decoded, equals(prefs));
      expect(decoded.hashCode, equals(prefs.hashCode));
      expect(decoded.useGenericFolderArt, isFalse);
      expect(
        decoded.genericArtFolderIds,
        containsAll(<String>['folder_a', 'folder_b']),
      );
    });

    test('GalleryToast resolves explicit and fallback severities', () {
      const ok = GalleryToast(id: 1, message: 'Done');
      const err = GalleryToast(id: 2, message: 'Boom', isError: true);
      const warn = GalleryToast(
        id: 3,
        message: 'Partial',
        severity: ToastSeverity.warning,
      );
      const info = GalleryToast(
        id: 4,
        message: 'Switched',
        severity: ToastSeverity.info,
      );

      expect(ok.resolvedSeverity, ToastSeverity.success);
      expect(err.resolvedSeverity, ToastSeverity.error);
      expect(warn.resolvedSeverity, ToastSeverity.warning);
      expect(info.resolvedSeverity, ToastSeverity.info);
    });

    testWidgets(
      'SubfolderMosaicCard renders generic art only for chosen folders',
      (tester) async {
        const folderA = SubfolderCard(
          id: 'fa',
          name: 'Private',
          relPath: 'Private',
          videoCount: 4,
        );
        const folderB = SubfolderCard(
          id: 'fb',
          name: 'Trips',
          relPath: 'Trips',
          videoCount: 2,
        );

        await tester.pumpWidget(
          wrap(
            Row(
              children: <Widget>[
                SizedBox(
                  width: 240,
                  height: 180,
                  child: SubfolderMosaicCard(
                    folder: folderA,
                    thumbsDirPath: '/tmp',
                    targetCardWidth: 240,
                    useGenericArt: true,
                    onTap: () {},
                  ),
                ),
                SizedBox(
                  width: 240,
                  height: 180,
                  child: SubfolderMosaicCard(
                    folder: folderB,
                    thumbsDirPath: '/tmp',
                    targetCardWidth: 240,
                    onTap: () {},
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('folder_generic_art_fa')), findsOneWidget);
        expect(find.byKey(const Key('folder_generic_art_fb')), findsNothing);
      },
    );

    testWidgets('FileDetailsPanel exposes per-folder generic artwork toggle', (
      tester,
    ) async {
      var toggled = 0;
      await tester.pumpWidget(
        wrap(
          FileDetailsPanel(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            preview: const SizedBox.expand(),
            item: const FileDetailsData(
              id: 'f1',
              name: 'Archive',
              location: 'My Drive',
              modified: 'Nov 27, 2026',
              isFolder: true,
            ),
            onToggleGenericFolderArt: () => toggled++,
          ),
        ),
      );
      await tester.pump();

      final button = find.byKey(const Key('details_toggle_generic_art'));
      expect(button, findsOneWidget);
      expect(find.text('Use Generic Artwork'), findsOneWidget);
      await tester.tap(button);
      await tester.pump();
      expect(toggled, 1);
    });

    testWidgets(
      'AnalyticsView and CleanupView show progress strips while refreshing',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const AnalyticsView(
              data: StorageAnalyticsData(
                totalIndexedBytes: 1024,
                totalFiles: 1,
                totalFolders: 1,
                categories: <StorageCategorySlice>[],
              ),
              isRefreshing: true,
              onRefresh: _noop,
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('analytics_refresh_strip')),
          findsOneWidget,
        );
        expect(find.text('Refreshing…'), findsOneWidget);

        await tester.pumpWidget(
          wrap(
            CleanupView(
              hostBridge: (() {
                final h = FakeHostPlatformBridge();
                addTearDown(h.dispose);
                return h;
              })(),
              data: const CleanupAssistantData(
                duplicateGroupCount: 0,
                duplicateRedundantCount: 0,
                duplicateReclaimableBytes: 0,
                emptyFolders: <EmptyFolderEntry>[],
                vfsCacheBytes: 0,
                thumbCacheBytes: 0,
                driveTrashBytes: 0,
              ),
              isRefreshing: true,
              onRefresh: _noop,
              onMoveToTrash: (_) async {},
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('cleanup_progress_strip')), findsOneWidget);
        expect(find.text('Refreshing…'), findsOneWidget);
      },
    );
  });
  testWidgets('a filter chip shows an opaque ring under keyboard focus', (
    tester,
  ) async {
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    await tester.pumpWidget(
      wrap(
        MainPaneHeader(
          hostBridge: host,
          breadcrumb: const <BreadcrumbSegment>[BreadcrumbSegment('Films')],
          title: 'Films',
          itemCount: 3,
          onTypeChanged: (_) {},
          onModifiedChanged: (_) {},
        ),
      ),
    );
    GlassFocusRingPainter? ring() {
      // The ring lives inside the chip's own trigger, which wraps the pill.
      final paint = tester.widget<CustomPaint>(
        find
            .descendant(
              of: find.byKey(const Key('chip_type')),
              matching: find.byKey(const Key('menu_chip_focus_ring')),
            )
            .first,
      );
      return paint.foregroundPainter as GlassFocusRingPainter?;
    }

    expect(ring(), isNull);
    for (var i = 0; i < 6 && ring() == null; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    final palette = DriveGlassPalette.of(
      tester.element(find.byKey(const Key('chip_type'))),
    );
    expect(ring(), isNotNull);
    expect(ring()!.accent, palette.accent);
    expect(ring()!.accent.a, 1.0);
    expect(ring()!.contrastHalo, palette.focusHalo());
    expect(ring()!.borderRadius, GlassRadii.pill);
  });

  for (final scale in <double>[1.5, 2.0]) {
    testWidgets('sidebar folder list keeps a usable height at 480x360, '
        '${scale}x text', (tester) async {
      tester.view.physicalSize = const Size(480, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final lib = FakeDriveLibraryService();
      final host = FakeHostPlatformBridge();
      final centre = TaskCentre(runners: const []);
      final c = GalleryController(
        libraryService: lib,
        hostBridge: host,
        mountController: FakeMountController(),
        taskCentre: centre,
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
          theme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: const Color(0xFF007AFF),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: DriveGlassShell(controller: c, hostBridge: host),
        ),
      );
      await tester.pumpAndSettle();
      final list = tester.getSize(
        find.byKey(const Key('sidebar_overlay_scrollbar')),
      );
      final footer = tester.getSize(
        find.byKey(const Key('sidebar_footer_scroll')),
      );
      // Before the fix the footer took everything and the list got 0.
      final space = list.height + footer.height;
      expect(list.height, greaterThan(0));
      expect(
        list.height,
        greaterThanOrEqualTo(
          math.min(GlassControl.sidebarListMinHeight, space / 2) - 0.5,
        ),
      );
    });
  }
}

void _noop() {}
