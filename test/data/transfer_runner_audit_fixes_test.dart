import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:flutter_test/flutter_test.dart';

import 'transfer_runner_test.dart' show FakeRc, waitFor;

void main() {
  late Directory dir;
  late FakeRc rc;
  late TaskCentre c;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('dlnfc');
    rc = FakeRc();
    c = TaskCentre(
      runners: [
        TransferRunner(rc: rc, pollInterval: const Duration(milliseconds: 1)),
      ],
    );
  });
  tearDown(() {
    c.dispose();
    rc.close();
    dir.deleteSync(recursive: true);
  });

  void enqueue(String id, String name) => c.enqueue(
    TransferRunner.kindName,
    key: 'download:$id',
    cls: TaskClass.transfer,
    args: downloadArgs(
      DriveFile(
        id: id,
        name: name,
        parentId: null,
        relPath: name,
        inMyDrive: true,
        mimeType: 'video/mp4',
        size: 100,
        modifiedTime: '',
        durationMs: 0,
        width: 0,
        height: 0,
        thumbStatus: 'ok',
        lastOpened: 0,
      ),
      RcloneBackendSettings.defaults(homeDir: dir.path)
          .copyWith(downloadsDir: dir.path),
    ),
  );

  test('names that differ only by Unicode form never share a file', () async {
    enqueue('nfc', 'Caf\u00e9.mp4'); // composed e-acute
    enqueue('nfd', 'CAFE\u0301.mp4'); // E + combining acute
    await waitFor(() => rc.copies == 2);
    final names = rc.calls
        .where((c) => c.$1 == 'operations/copyfile')
        .map((c) => c.$2['dstRemote'])
        .toList();
    expect(names, ['Caf\u00e9.mp4', 'CAFE\u0301 (2).mp4']);
  });
}
