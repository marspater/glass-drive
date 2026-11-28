import 'dart:async';

import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/conflict_dialog.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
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
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
      ),
      child: child!,
    ),
    home: home,
  );

  testWidgets('DriveGlassShell handles narrow 480x360 and 1.5x text scale', (
    tester,
  ) async {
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
      scaledApp(DriveGlassShell(controller: c, hostBridge: host)),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('ShareSheet handles 360x260 and 1.5x text scale', (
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
          body: ShareSheet(
            hostBridge: FakeHostPlatformBridge(),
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
                      hostBridge: FakeHostPlatformBridge(),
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
            hostBridge: FakeHostPlatformBridge(),
            root: const FolderNode(id: '', name: 'My Drive'),
            currentFolderId: '',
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
        Scaffold(body: SettingsSheet(controller: c, hostBridge: host)),
      ),
    );
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Toolbar GlassPills keep compact height and header PopupMenuButtons are pill-rounded',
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

      final typeButton = tester.widget<PopupMenuButton<dynamic>>(
        find.byKey(const Key('chip_type')),
      );
      expect(typeButton.borderRadius, BorderRadius.circular(GlassRadii.pill));

      final sortButton = tester.widget<PopupMenuButton<Object>>(
        find.byKey(const Key('toolbar_sort_button')),
      );
      expect(sortButton.borderRadius, BorderRadius.circular(GlassRadii.pill));
    },
  );
}
