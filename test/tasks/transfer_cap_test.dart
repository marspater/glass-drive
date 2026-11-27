import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  test('setTransferCap sets transfer slots, clamped 1-4, others untouched', () async {
    final runner = FakeRunner();
    final centre = TaskCentre(runners: [runner]);
    addTearDown(centre.dispose);
    for (var i = 0; i < 6; i++) {
      centre.enqueue('fake', key: 't$i', cls: TaskClass.transfer);
    }
    for (var i = 0; i < 3; i++) {
      centre.enqueue('fake', key: 'm$i', cls: TaskClass.metadata);
    }
    await pumpEventQueue();
    expect(runner.runningIn(TaskClass.transfer), 2); // default
    expect(runner.runningIn(TaskClass.metadata), 1);

    centre.setTransferCap(3);
    await pumpEventQueue();
    expect(runner.runningIn(TaskClass.transfer), 3);

    centre.setTransferCap(99);
    await pumpEventQueue();
    expect(runner.runningIn(TaskClass.transfer), 4);

    // Lowering never stops a running transfer; finished slots are not refilled.
    centre.setTransferCap(0);
    await pumpEventQueue();
    expect(runner.runningIn(TaskClass.transfer), 4);
    for (final id in runner.pending.keys.toList()) {
      runner.complete(id);
    }
    await pumpEventQueue();
    expect(runner.runningIn(TaskClass.transfer), 1);
    expect(runner.maxRunning[TaskClass.metadata], 1);
  });
}
