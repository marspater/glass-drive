import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('inTrash walks the parent chain, ending on a cycle', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    runLibraryMigrations(db);
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'ROOT')");
    db.execute('''
      INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
        ('F1', 'Work', 'ROOT', 'Work', 1, 0),
        ('TR', 'Old', 'ROOT', 'Old', 1, 1),
        ('IN', 'Inner', 'TR', 'Old/Inner', 1, 0),
        ('DEEP', 'Deep', 'IN', 'Old/Inner/Deep', 1, 0),
        ('CA', 'A', 'CB', 'A', 1, 0),
        ('CB', 'B', 'CA', 'B', 1, 0)
    ''');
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
