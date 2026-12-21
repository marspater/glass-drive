import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/task_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../tasks/fakes.dart';
import 'fakes.dart';

void main() {
  testWidgets('a failed task offers Retry only while Retry can do work', (
    tester,
  ) async {
    final runner = FakeRunner('op');
    final centre = TaskCentre(runners: [runner]);
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    final controller = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    addTearDown(() async {
      controller.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    TaskRecord op(String key) => centre.enqueue(
      'op',
      key: key,
      cls: TaskClass.interactive,
      persistent: false,
      args: {'name': key},
    );
    final dead = op('dead');
    final live = op('live');
    await tester.pump();
    runner.fail(dead.id, const TaskError('undone', canRetry: false));
    runner.fail(live.id, const TaskError('refused'));
    await tester.pump();

    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: TaskPanel(
            controller: controller,
            hostBridge: host,
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(Key('task_row_${dead.id}')), findsOneWidget);
    expect(find.text('undone'), findsOneWidget);
    expect(find.byKey(Key('task_primary_action_${dead.id}')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(Key('task_row_${dead.id}')),
        matching: find.text('Retry'),
      ),
      findsNothing,
    );
    expect(find.byKey(Key('task_cancel_${dead.id}')), findsOneWidget);

    await tester.tap(find.byKey(Key('task_primary_action_${live.id}')));
    await tester.pump();
    expect(live.state, isNot(TaskState.failed));
    expect(live.canRetry, isTrue);
  });
}
