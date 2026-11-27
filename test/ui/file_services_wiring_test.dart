import 'dart:io';

import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../data/fake_drive.dart';
import 'fakes.dart';

/// The real stack from [buildFileServices] on a scratch library and an
/// in-memory Drive: nothing touches the user's data or Google Drive.
void main() {
  late Directory tmp;
  late Database db;
  late FakeDrive drive;
  late TaskCentre centre;
  late GalleryController c;
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  var kicks = 0;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dg_wiring_');
    db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': 'root'});
    upsertFiles(db, [
      {
        'id': 'a',
        'name': 'a.mp4',
        'parent_id': 'root',
        'rel_path': 'a.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
      },
    ]);
    drive = FakeDrive()..items['a'] = FakeItem(name: 'a.mp4');
    final api = DriveApiClient(
      tokens: drive.tokens(tmp),
      gate: SpyGate(),
      client: drive.client,
    );
    final runner = FileOpRunner();
    centre = TaskCentre(runners: [runner]);
    lib = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () => buildFileServices(
        db: db,
        drive: api,
        tasks: centre,
        runner: runner,
        controller: c,
        kickSync: () async {
          kicks++;
          return true;
        },
      ),
    );
    await c.initialize();
  });

  tearDown(() async {
    c.dispose();
    centre.dispose();
    db.close();
    await lib.dispose();
    await host.dispose();
    tmp.deleteSync(recursive: true);
  });

  test('a rename lands in the index and on Drive; undo puts it back', () async {
    expect(c.fileOps, isNotNull);
    expect(c.uploadRefusal, isNull); // the root of My Drive
    final r = await c.renameItem('a', 'b.mp4');
    expect(
      db.select("SELECT name FROM files WHERE id = 'a'").single['name'],
      'b.mp4',
    );
    expect(await r!.settled, isTrue);
    expect(drive.items['a']!.name, 'b.mp4');
    expect(c.canUndo, isTrue);
    expect(kicks, greaterThan(0));

    await c.undo();
    await pumpEventQueue();
    for (var i = 0; i < 50 && c.pendingIds.isNotEmpty; i++) {
      await pumpEventQueue();
    }
    expect(drive.items['a']!.name, 'a.mp4');
    expect(drive.log.where((r) => r.method == 'DELETE'), isEmpty);
  });
}
