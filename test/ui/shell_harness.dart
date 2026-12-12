import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// The fakes behind a pumped shell, and the controller driving it.
typedef ShellRig = ({
  FakeDriveLibraryService lib,
  FakeHostPlatformBridge host,
  TaskCentre centre,
  FakeFileOps ops,
  FakeUploads uploads,
  FakeShareDrive drive,
  GalleryController c,
});

/// Pumps a [DriveGlassShell] on a [GalleryController] built over the fakes,
/// at [size], and disposes everything when the test ends.
Future<ShellRig> pumpGalleryShell(
  WidgetTester tester, {
  Size size = const Size(1440, 900),
  List<DriveFile>? files,
  Future<List<String>> Function()? chooseUploadItems,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final lib = FakeDriveLibraryService(videos: files);
  final host = FakeHostPlatformBridge();
  final centre = TaskCentre(runners: const []);
  final ops = FakeFileOps();
  final uploads = FakeUploads();
  final drive = FakeShareDrive();
  final c = GalleryController(
    libraryService: lib,
    hostBridge: host,
    mountController: FakeMountController(),
    taskCentre: centre,
    createFileServices: () => (ops: ops, uploads: uploads, drive: drive),
    chooseUploadItems: chooseUploadItems,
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
      home: ListenableBuilder(
        listenable: c,
        builder: (context, _) =>
            DriveGlassShell(controller: c, hostBridge: host),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (
    lib: lib,
    host: host,
    centre: centre,
    ops: ops,
    uploads: uploads,
    drive: drive,
    c: c,
  );
}
