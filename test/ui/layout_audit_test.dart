import 'dart:async';

import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/conflict_dialog.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/glass_toolbar.dart';
import 'package:drive_glass/ui/widgets/move_to_sheet.dart';
import 'package:drive_glass/ui/widgets/settings_sheet.dart';
import 'package:drive_glass/ui/widgets/share_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  Widget scaledApp(Widget home, {double scale = 1.5}) => MaterialApp(
    theme: DriveGlassTheme.build(
      brightness: Brightness.dark,
      accentColor: const Color(0xFF007AFF),
    ),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: home,
  );

  for (final scale in <double>[1.5, 2.0]) {
    testWidgets(
      'DriveGlassShell handles narrow 480x360 and ${scale}x text scale',
      (tester) async {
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
          scaledApp(
            DriveGlassShell(controller: c, hostBridge: host),
            scale: scale,
          ),
        );
        await tester.pumpAndSettle();
        // The sidebar footer stays laid out inside the sidebar.
        expect(
          find.byKey(const Key('sidebar_settings_button')),
          findsOneWidget,
        );
      },
    );
  }

  for (final scale in <double>[1.0, 1.5, 2.0]) {
    testWidgets('DriveGlassShell with a typed search query fits a 480pt '
        'window at ${scale}x text', (tester) async {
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
        scaledApp(
          DriveGlassShell(controller: c, hostBridge: host),
          scale: scale,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('toolbar_search_field')),
        'alpine',
      );
      await tester.pumpAndSettle();
      // Typing opens the popover and filters the grid: nothing overflows
      // (an overflow fails the test through the framework's error report).
      final error = tester.takeException();
      expect(
        error,
        isNull,
        reason: error is FlutterError ? error.toStringDeep() : '$error',
      );
      final window = Offset.zero & const Size(480, 360);
      for (final key in const <Key>[
        Key('toolbar_search_field'),
        Key('search_popover_surface'),
      ]) {
        final f = find.byKey(key);
        if (f.evaluate().isEmpty) continue;
        final r = tester.getRect(f);
        expect(
          window.inflate(0.5).contains(r.topLeft),
          isTrue,
          reason: '$key $r',
        );
        expect(
          window.inflate(0.5).contains(r.bottomRight),
          isTrue,
          reason: '$key $r',
        );
      }
    });
  }

  // 238 is the toolbar at the 960pt minimum window with the widest
  // sidebar and the preview panel open.
  for (final scale in <double>[1.0, 1.5, 2.0]) {
    for (final contentWidth in <double>[200, 209, 210, 238, 279]) {
      testWidgets(
        'toolbar search with a query fits at ${contentWidth}pt of toolbar width '
        'and ${scale}x text',
        (tester) async {
          final lib = FakeDriveLibraryService();
          final host = FakeHostPlatformBridge();
          final centre = TaskCentre(runners: const []);
          final c = GalleryController(
            libraryService: lib,
            hostBridge: host,
            mountController: FakeMountController(),
            taskCentre: centre,
          );
          final text = TextEditingController();
          final focus = FocusNode();
          addTearDown(() async {
            text.dispose();
            focus.dispose();
            c.dispose();
            centre.dispose();
            await lib.dispose();
            await host.dispose();
          });

          await tester.pumpWidget(
            scaledApp(
              Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    // The toolbar pads its content by GlassSpace.md each side.
                    width: contentWidth + 2 * GlassSpace.md,
                    child: GlassToolbar(
                      controller: c,
                      hostBridge: host,
                      searchController: text,
                      searchFocusNode: focus,
                      onClearSearch: text.clear,
                      onSubmitSearch: (_) {},
                    ),
                  ),
                ),
              ),
              scale: scale,
            ),
          );
          await tester.pumpAndSettle();

          final field = find.byKey(const Key('toolbar_search_field'));
          await tester.enterText(field, 'alpine');
          await tester.pumpAndSettle();
          expect(focus.hasFocus, isTrue);

          void expectFits(String state) {
            final clear = find.byKey(const Key('toolbar_search_clear'));
            expect(clear, findsOneWidget, reason: state);
            final clearRect = tester.getRect(clear);
            expect(
              clearRect.width,
              greaterThanOrEqualTo(GlassControl.minHitTarget),
              reason: state,
            );
            final capsule = tester.getRect(
              find
                  .ancestor(of: field, matching: find.byType(AnimatedContainer))
                  .first,
            );
            expect(
              clearRect.right,
              lessThanOrEqualTo(capsule.right),
              reason: state,
            );
            expect(tester.getSize(field).width, greaterThan(0), reason: state);
          }

          expectFits('focused');
          focus.unfocus();
          await tester.pumpAndSettle();
          expectFits('unfocused');
        },
      );
    }
  }

  testWidgets('ShareSheet handles 360x260 and 1.5x text scale', (tester) async {
    tester.view.physicalSize = const Size(360, 260);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      scaledApp(
        Scaffold(
          body: ShareSheet(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            itemName: 'VeryLongVideoFileNameThatShouldEllipsize.mov',
            linkUrl: 'https://example.com',
            onCopyLink: () {},
            people: const <SharePerson>[
              SharePerson(id: 'o', name: 'Me', isOwner: true),
              SharePerson(id: 'p', name: 'Pat', email: 'pat@example.com'),
            ],
            onAddPerson: (_, _, _) {},
            onRemove: (_) {},
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('ConflictDialog handles 360x260 and 1.5x text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 260);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      scaledApp(
        Scaffold(
          body: Stack(
            children: <Widget>[
              Positioned.fill(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: ConflictDialog(
                      hostBridge: (() {
                        final h = FakeHostPlatformBridge();
                        addTearDown(h.dispose);
                        return h;
                      })(),
                      name: 'very_long_conflict_filename.mov',
                      remaining: 3,
                      onChoose: (_, _) {},
                      onCancel: () {},
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('conflict_keep_both')));
    await tester.tap(find.byKey(const Key('conflict_keep_both')));
    await tester.pump();
  });

  testWidgets('MoveToSheet handles 360x260 and 1.5x text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 260);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      scaledApp(
        Scaffold(
          body: MoveToSheet(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            root: const FolderNode(id: '', name: 'My Drive'),
            parentFolderIds: const <String?>{''},
            onMove: (_) {},
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('SettingsSheet handles 640x480 and 1.5x text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(640, 480);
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
      scaledApp(
        Scaffold(
          body: SettingsSheet(controller: c, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Toolbar GlassPills keep compact height and menu triggers stay pill-sized',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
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
        scaledApp(DriveGlassShell(controller: c, hostBridge: host), scale: 1.0),
      );
      await tester.pumpAndSettle();

      final uploadSize = tester.getSize(
        find.byKey(const Key('toolbar_upload_button')),
      );
      expect(uploadSize.height, GlassControl.height);

      final recursiveSize = tester.getSize(
        find.byKey(const Key('toolbar_recursive_toggle')),
      );
      expect(recursiveSize.height, GlassControl.height);

      // The filter and sort triggers open the host's native menu now; their
      // pills keep the toolbar height and the keyboard focus ring.
      for (final key in <String>['chip_type', 'toolbar_sort_button']) {
        final trigger = find.byKey(Key(key));
        expect(
          tester.getSize(trigger).height,
          lessThanOrEqualTo(GlassControl.height + 0.5),
        );
        expect(
          find.descendant(
            of: trigger,
            matching: find.byKey(const Key('menu_chip_focus_ring')),
          ),
          findsOneWidget,
        );
      }
    },
  );
}
