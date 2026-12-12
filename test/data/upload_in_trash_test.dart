import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/upload_fixtures.dart';

void main() {
  test('inTrash walks the parent chain, ending on a cycle', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    runLibraryMigrations(db);
    seedUploadFolders(db);
    final tasks = TaskCentre(runners: const []);
    addTearDown(tasks.dispose);
    final svc = UploadService(
      db: db,
      tasks: tasks,
      settings: () => throw UnimplementedError(),
      trashExisting: (_) async {},
      restoreExisting: (_) async {},
      kickSync: () async => true,
      onMessage: (_) {},
    );
    addTearDown(svc.dispose);

    expect(svc.inTrash('DEEP'), isTrue);
    expect(svc.inTrash('TR'), isTrue);
    expect(svc.inTrash('F1'), isFalse);
    expect(svc.inTrash('CA'), isFalse);
  });
}
