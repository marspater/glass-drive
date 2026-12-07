import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../tasks/fakes.dart';

/// A RIFF/WebP header whose chunk [tag] is followed by its size and [body],
/// padded to the 32 bytes the probe reads.
List<int> _webp(String tag, List<int> body) {
  final head = <int>[
    ...ascii.encode('RIFF'),
    0, 0, 0, 0, //
    ...ascii.encode('WEBP$tag'),
    0, 0, 0, 0, //
    ...body,
  ];
  return <int>[...head, ...List.filled(32 - head.length, 0)];
}

void main() {
  late Directory dir;
  late Database db;
  late TaskCentre tasks;
  late UploadService svc;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('image_dims_');
    db = sqlite3.openInMemory();
    runLibraryMigrations(db);
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'ROOT')");
    tasks = TaskCentre(runners: [FakeRunner(TransferRunner.uploadKind)]);
    final settings = RcloneBackendSettings.defaults(homeDir: dir.path);
    svc = UploadService(
      db: db,
      tasks: tasks,
      settings: () => settings,
      trashExisting: (_) async => fail('nothing may be trashed'),
      kickSync: () async => true,
    );
  });

  tearDown(() {
    svc.dispose();
    tasks.dispose();
    db.close();
    dir.deleteSync(recursive: true);
  });

  /// The size the conflict prompt shows for an incoming image of [bytes].
  Future<(int?, int?)> probe(String name, List<int> bytes) async {
    final path = p.join(dir.path, name);
    File(path).writeAsBytesSync(bytes);
    db.execute(
      'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed) '
      "VALUES (?, ?, 'ROOT', ?, 1, 0)",
      [name, name, name],
    );
    late UploadConflict seen;
    await svc.plan([path], 'ROOT', (c) async {
      seen = c;
      return null;
    });
    return (seen.incomingWidth, seen.incomingHeight);
  }

  test('reads 640x480 from each image header', () async {
    final images = <String, List<int>>{
      'a.png': [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
        0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, //
        0, 0, 2, 0x80, 0, 0, 1, 0xE0,
      ],
      'a.gif': [...ascii.encode('GIF89a'), 0x80, 2, 0xE0, 1],
      'lossy.webp': _webp('VP8 ', [
        0, 0, 0, 0x9D, 0x01, 0x2A, 0x80, 2, 0xE0, 1, //
      ]),
      // 14 bits of width - 1, then 14 bits of height - 1.
      'lossless.webp': _webp('VP8L', [0x2F, 0x7F, 0xC2, 0x77, 0x00]),
      'extended.webp': _webp('VP8X', [
        0, 0, 0, 0, 0x7F, 2, 0, 0xDF, 1, 0, //
      ]),
      // An APP0 segment to skip, then a fill byte and the frame header.
      'a.jpg': [
        0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 0, 0, //
        0xFF, 0xFF, 0xC0, 0, 17, 8, 1, 0xE0, 2, 0x80,
      ],
    };
    for (final MapEntry(key: name, value: bytes) in images.entries) {
      expect(await probe(name, bytes), (640, 480), reason: name);
    }
  });

  test('a damaged or truncated image has no size', () async {
    final images = <String, List<int>>{
      'empty.png': [],
      'unknown.webp': _webp('JUNK', []),
      'badchunk.webp': _webp('VP8?', []),
      'cut.jpg': [0xFF, 0xD8, 0xFF],
      'cutlength.jpg': [0xFF, 0xD8, 0xFF, 0xE0, 0],
      'shortsegment.jpg': [0xFF, 0xD8, 0xFF, 0xE0, 0, 1],
      'shortframe.jpg': [0xFF, 0xD8, 0xFF, 0xC0, 0, 3, 8],
      'cutframe.jpg': [0xFF, 0xD8, 0xFF, 0xC0, 0, 17, 8],
      'noframe.jpg': [0xFF, 0xD8, 0xFF, 0x01, 0xFF, 0xD9],
      'garbage.jpg': [0xFF, 0xD8, 0x00],
    };
    for (final MapEntry(key: name, value: bytes) in images.entries) {
      expect(await probe(name, bytes), (null, null), reason: name);
    }
  });
}
