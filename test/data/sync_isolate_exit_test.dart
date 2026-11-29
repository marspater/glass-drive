import 'dart:isolate';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_sync_isolate.dart';
import 'package:flutter_test/flutter_test.dart';

// Reports one running status, then dies with an uncaught error.
void _crashAfterRunning(SendPort port) {
  port.send(<String, dynamic>{'running': true, 'message': 'Listing Drive'});
  throw StateError('boom');
}

// Reports a finished run, then exits normally.
void _finishCleanly(SendPort port) {
  port.send(<String, dynamic>{
    'running': false,
    'phase': SyncPhase.done.index,
    'message': 'Done',
  });
}

Future<List<SyncStatus>> _run(void Function(SendPort) entry) async {
  final seen = <SyncStatus>[];
  await runDriveSyncInIsolate(
    dbPath: '/nonexistent/library.db',
    thumbsDirPath: '/nonexistent/thumbs',
    rcloneConfPath: '/nonexistent/rclone.conf',
    retryFailed: false,
    onStatus: seen.add,
    entryForTest: entry,
  ).timeout(const Duration(seconds: 10));
  return seen;
}

void main() {
  test('a crashed sync isolate still ends the run with an error', () async {
    final seen = await _run(_crashAfterRunning);
    expect(seen.first.running, isTrue);
    expect(seen.last.running, isFalse);
    expect(seen.last.phase, SyncPhase.error);
    expect(seen.last.message, contains('boom'));
    expect(
      seen.last.message,
      startsWith('Sync error: Sync stopped unexpectedly'),
    );
  });

  test('a clean run reports only its own statuses', () async {
    final seen = await _run(_finishCleanly);
    expect(seen.map((s) => s.phase), [SyncPhase.done]);
  });
}
