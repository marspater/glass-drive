import 'dart:io';

import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/thumbnail_quality_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tasks/fakes.dart';
import '../ui/fakes.dart';

void main() {
  test('a forced fix reaches a scan already queued for the file', () {
    final centre = TaskCentre(runners: [FakeRunner(thumbQualityKind)]);
    addTearDown(centre.dispose);
    final scan = enqueueThumbnailQuality(centre, 'v1');
    final fix = enqueueThumbnailQuality(centre, 'v1', force: true);
    expect(fix, same(scan));
    expect(scan.args['force'], isTrue);
  });

  test('stale candidate frames are pruned; a cancelled sheet discards its '
      'own', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_tq_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final thumbs = p.join(tmp.path, 'thumbs');
    final cands = Directory(p.join(thumbs, '.candidates'))
      ..createSync(recursive: true);
    File frame(String name) =>
        File(p.join(cands.path, name))..writeAsBytesSync([1]);
    final stale = frame('old_100.jpg')
      ..setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));
    final open = frame('v1_100_123_0.jpg');
    final prefixed = frame('v10_100_123_0.jpg');
    final other = frame('v2_100_123_0.jpg');
    final db = LibraryDatabase(
      dbPath: p.join(tmp.path, 'library.db'),
      thumbsDirPath: thumbs,
    );
    addTearDown(db.close);
    final svc = ThumbnailQualityService(
      db: db,
      thumbsDirPath: thumbs,
      mountDir: () => tmp.path,
      hostBridge: FakeHostPlatformBridge(),
    );

    await svc.extractThumbnailCandidates('missing');
    expect(stale.existsSync(), isFalse);
    expect(open.existsSync(), isTrue);

    svc.discardCandidates('v1');
    expect(open.existsSync(), isFalse);
    expect(prefixed.existsSync(), isTrue);
    expect(other.existsSync(), isTrue);
  });
}
