import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/thumbnail_quality_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../ui/fakes.dart';

const _v1 = 'v1.mp4';

final _jpeg = <int>[0xFF, 0xD8, ...List<int>.filled(300, 7), 0xFF, 0xD9];

class _Ctx implements TaskContext {
  final Map<String, Object?> resume = <String, Object?>{};
  @override
  bool isCancelled = false;
  @override
  void progress(double f) {}
  @override
  void saveResume(Map<String, Object?> r) => resume.addAll(r);
}

void main() {
  test('a forced fix whose thumbnail changed while scoring still samples '
      'and ends with an outcome', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_rabbit_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final dbPath = p.join(tmp.path, 'library.db');
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    addTearDown(db.close);
    final thumbs = Directory(p.join(tmp.path, 'thumbs'))..createSync();
    upsertFiles(db, [
      {
        'id': 'v1',
        'name': _v1,
        'mime_type': 'video/mp4',
        'rel_path': _v1,
        'modified_time': '2020-01-01T00:00:00Z',
      },
    ]);
    final thumb = File(p.join(thumbs.path, 'v1.jpg'))..writeAsBytesSync(_jpeg);
    final video = File(p.join(tmp.path, _v1))..writeAsBytesSync([1]);
    final bridge = FakeHostPlatformBridge()
      ..onScoreThumbnail = (_) {
        thumb.writeAsBytesSync([..._jpeg, 9]); // replaced while scoring
        return const ThumbnailScoreResult(
          score: 0.1,
          isBad: true,
          phash: 7,
          reason: 'dark',
        );
      }
      ..onSampleVideoFrames = (_, dest, _) {
        File(dest).writeAsBytesSync(_jpeg);
        return const VideoFrameSampleResult(
          success: true,
          bestScore: 0.9,
          phash: 5,
          timestampMs: 1,
        );
      };
    final runner = ThumbnailQualityRunner(
      dbPath: dbPath,
      thumbsDirPath: thumbs.path,
      mountDir: () => tmp.path,
      hostBridge: bridge,
      resolveLocalPath: (_, _) async => video.path,
    );
    addTearDown(runner.close);
    final ctx = _Ctx();
    await runner.run(
      TaskRecord(
        kind: thumbQualityKind,
        key: 'q',
        cls: TaskClass.maintenance,
        createdAt: DateTime(2026),
        persistent: false,
        args: {'fileId': 'v1', 'force': true},
      ),
      ctx,
    );
    expect(bridge.sampledVideoFrameCalls, hasLength(1));
    expect(ctx.resume['outcome'], thumbFixReplaced);
  });
}
