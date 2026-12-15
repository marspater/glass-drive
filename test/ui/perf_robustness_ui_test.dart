import 'dart:async';
import 'dart:math' as math;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

class _BoundedConcurrencyDrive extends FakeShareDrive {
  int inFlight = 0;
  int maxObservedInFlight = 0;
  final Set<String> notEmpty = <String>{};
  final List<Completer<void>> _gates = <Completer<void>>[];

  @override
  Future<bool> isFolderEmpty(String folderId) async {
    inFlight++;
    maxObservedInFlight = math.max(maxObservedInFlight, inFlight);
    final gate = Completer<void>();
    _gates.add(gate);
    try {
      await gate.future;
      return !notEmpty.contains(folderId);
    } finally {
      inFlight--;
    }
  }

  void releaseBatch() {
    final pending = List<Completer<void>>.of(_gates);
    _gates.clear();
    for (final g in pending) {
      if (!g.isCompleted) g.complete();
    }
  }
}

void main() {
  group('AppState trash robustness & concurrency', () {
    late FakeDriveLibraryService lib;
    late FakeHostPlatformBridge host;
    late TaskCentre centre;
    late FakeFileOps ops;
    late FakeUploads uploads;
    late _BoundedConcurrencyDrive drive;
    late FakeMountController mount;
    late GalleryController c;

    Future<void> start(WidgetTester tester) async {
      lib = FakeDriveLibraryService();
      host = FakeHostPlatformBridge();
      mount = FakeMountController();
      centre = TaskCentre(runners: const <TaskRunner>[]);
      ops = FakeFileOps();
      uploads = FakeUploads();
      drive = _BoundedConcurrencyDrive();
      c = GalleryController(
        libraryService: lib,
        hostBridge: host,
        mountController: mount,
        taskCentre: centre,
        createFileServices: () => (ops: ops, uploads: uploads, drive: drive),
      );
      addTearDown(() async {
        c.dispose();
        centre.dispose();
        await lib.dispose();
        await host.dispose();
      });
      await c.initialize();
      await tester.pump();
    }

    testWidgets(
      'trashItems preserves LibraryScope.allFiles when leaving a trashed folder',
      (tester) async {
        await start(tester);
        c.selectScope(LibraryScope.allFiles);
        await tester.pump();
        c.navigateToFolder('folder_kyoto');
        await tester.pump();
        expect(c.query.scope, LibraryScope.allFiles);
        expect(c.query.folderId, 'folder_kyoto');

        await c.app.trashItems(<String>['folder_trips']);
        await tester.pump();

        expect(c.query.folderId, isEmpty);
        expect(c.query.scope, LibraryScope.allFiles);
      },
    );

    testWidgets(
      'trashEmptyFolders checks folders with bounded concurrency (<=4) and preserves order',
      (tester) async {
        await start(tester);
        drive.notEmpty.addAll(<String>['e2', 'e7']);
        final ids = <String>[for (var i = 0; i < 8; i++) 'e$i'];
        final future = c.app.trashEmptyFolders(ids);

        // Wait until first batch of 4 checks is in flight.
        await tester.pump();
        expect(drive.inFlight, 4);
        expect(drive.maxObservedInFlight, 4);
        drive.releaseBatch();
        await tester.pump();
        // Second batch of 4 checks enters flight.
        expect(drive.inFlight, 4);
        expect(drive.maxObservedInFlight, 4);
        drive.releaseBatch();
        await future;
        await tester.pump();

        expect(drive.maxObservedInFlight, 4);
        expect(ops.calls, contains('trash e0,e1,e3,e4,e5,e6'));
        final toast = c.app.toasts.value.map((t) => t.message).join(' | ');
        expect(toast, contains('“e2”, “e7”'));
      },
    );
  });

  group('UI card & SpringScale optimizations', () {
    testWidgets(
      'SpringScale creates zero active tickers at rest and animates on scale change',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: MotionScope(
              allowAmbientInTests: true,
              child: SpringScale(
                scale: 1.0,
                child: SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        );
        expect(tester.binding.transientCallbackCount, 0);

        // Transition scale: controller allocates and settles back to 0 tickers.
        await tester.pumpWidget(
          const MaterialApp(
            home: MotionScope(
              allowAmbientInTests: true,
              child: SpringScale(
                scale: 1.05,
                child: SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        );
        expect(tester.binding.transientCallbackCount, greaterThan(0));
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);

        await tester.pumpWidget(
          const MaterialApp(
            home: MotionScope(
              allowAmbientInTests: true,
              child: SpringScale(
                scale: 1.0,
                child: SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets(
      'VideoGridCard caches search highlight regex across term updates',
      (tester) async {
        const video = DriveFile(
          id: 'v1',
          name: 'Shibuya_Sunset_2026.mp4',
          parentId: 'root',
          relPath: 'Trips/Tokyo/Shibuya_Sunset_2026.mp4',
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 1024 * 1024,
          modifiedTime: '2026-06-01T12:00:00Z',
          durationMs: 12000,
          width: 1920,
          height: 1080,
          thumbStatus: 'none',
          lastOpened: 0,
        );

        Widget buildCard(List<String> terms) => MaterialApp(
          home: MotionScope(
            child: Scaffold(
              body: SizedBox(
                width: 240,
                height: 240,
                child: VideoGridCard(
                  video: video,
                  thumbsDirPath: '',
                  targetCardWidth: 240,
                  selected: false,
                  matchedTerms: terms,
                  showFolderPath: true,
                  onSelect: () {},
                  onPlay: () {},
                  onDownload: () {},
                  onQuickLook: () {},
                  onRevealInFinder: () {},
                  onCopyPath: () {},
                  onOpenInDriveWeb: () {},
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(buildCard(const <String>['shibuya', '2026']));
        final rich1 = tester.widget<Text>(
          find.byKey(const Key('video_title_v1')),
        );
        final span1 = rich1.textSpan! as TextSpan;
        expect(
          span1.children?.map((s) => (s as TextSpan).text).toList(),
          <String>['Shibuya', '_Sunset_', '2026', '.mp4'],
        );

        await tester.pumpWidget(buildCard(const <String>['sunset']));
        final rich2 = tester.widget<Text>(
          find.byKey(const Key('video_title_v1')),
        );
        final span2 = rich2.textSpan! as TextSpan;
        expect(
          span2.children?.map((s) => (s as TextSpan).text).toList(),
          <String>['Shibuya_', 'Sunset', '_2026.mp4'],
        );
      },
    );
  });
}
