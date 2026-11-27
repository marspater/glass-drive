import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/thumbnail_quality_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../ui/fakes.dart';

void main() {
  late Directory tmp;
  late String dbPath;
  late String thumbsDir;
  late String mountDir;
  late Database db;
  late FakeHostPlatformBridge bridge;
  late DriveLibraryServiceImpl svc;
  late TaskCentre centre;
  late List<String> updatedThumbs;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dg_p7_thumbs_');
    dbPath = p.join(tmp.path, 'library.db');
    thumbsDir = p.join(tmp.path, 'thumbs');
    mountDir = p.join(tmp.path, 'mount');
    Directory(thumbsDir).createSync();
    Directory(mountDir).createSync();

    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    bridge = FakeHostPlatformBridge();
    updatedThumbs = <String>[];
    svc = DriveLibraryServiceImpl(
      dbPath: dbPath,
      thumbsDirPath: thumbsDir,
      mountDirPath: mountDir,
      hostBridge: bridge,
      onThumbnailUpdated: updatedThumbs.add,
    );
    await svc.initialize();
    centre = TaskCentre(
      runners: svc.createPhase7Runners(
        bridge: bridge,
        onUpdated: updatedThumbs.add,
      ),
    );
    svc.taskCentre = centre;
  });

  tearDown(() async {
    centre.dispose();
    await svc.dispose();
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<void> waitForTasks(List<TaskRecord> tasks) async {
    for (var i = 0; i < 100 && tasks.any((t) => !t.state.isTerminal); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    for (final t in tasks) {
      expect(t.state, TaskState.done);
    }
  }

  test('scores cached thumbnail, persists thumb_score & phash, preserves last_opened', () async {
    upsertFiles(db, [
      {
        'id': 'v1',
        'name': 'Good.mp4',
        'rel_path': 'Good.mp4',
        'mime_type': 'video/mp4',
        'duration_ms': 20000,
      },
    ]);
    markFileOpened(db, 'v1', 1700000123);
    upsertThumbStates(db, [('v1', 'ok', '2026-11-01')]);
    File(p.join(thumbsDir, 'v1.jpg')).writeAsBytesSync([1, 2, 3, 4]);

    bridge.onScoreThumbnail = (_) => const ThumbnailScoreResult(
      score: 0.78,
      isBad: false,
      phash: 0x00AABBCCDDEEFF11,
      reason: 'ok',
    );

    final tasks = await svc.queueThumbnailQualityScan();
    expect(tasks, hasLength(1));
    expect(tasks.single.cls, TaskClass.maintenance);
    await waitForTasks(tasks);

    expect(bridge.scoredThumbnailPaths, [p.join(thumbsDir, 'v1.jpg')]);
    expect(bridge.sampledVideoFrameCalls, isEmpty);

    final row = db
        .select('SELECT thumb_score, phash, last_opened FROM file_local WHERE file_id = ?', ['v1'])
        .single;
    expect(row['thumb_score'], closeTo(0.78, 0.001));
    expect(row['phash'], 0x00AABBCCDDEEFF11);
    expect(row['last_opened'], 1700000123);
  });

  test('replaces bad thumbnail (<0.35) via sampleVideoFrames <= 20MB and evicts cache', () async {
    upsertFiles(db, [
      {
        'id': 'v_bad',
        'name': 'BlackStart.mp4',
        'rel_path': 'BlackStart.mp4',
        'mime_type': 'video/mp4',
        'duration_ms': 60000,
      },
    ]);
    upsertThumbStates(db, [('v_bad', 'ok', '2026-11-01')]);
    final thumbFile = File(p.join(thumbsDir, 'v_bad.jpg'))
      ..writeAsStringSync('old_black_thumb');
    File(p.join(mountDir, 'BlackStart.mp4')).writeAsStringSync('fake_mp4');

    bridge.onScoreThumbnail = (_) => const ThumbnailScoreResult(
      score: 0.12,
      isBad: true,
      phash: 100,
      reason: 'dark',
    );
    bridge.onSampleVideoFrames = (videoPath, destPath, positions, maxBytes) {
      expect(positions, defaultSamplePositions);
      expect(maxBytes, lessThanOrEqualTo(20 * 1024 * 1024));
      File(destPath).writeAsStringSync('better_sampled_frame');
      return const VideoFrameSampleResult(
        success: true,
        bestScore: 0.89,
        phash: 999999,
        timestampMs: 30000,
        bytesRead: 4 * 1024 * 1024,
      );
    };

    final tasks = await svc.queueThumbnailQualityScan(fileIds: ['v_bad']);
    await waitForTasks(tasks);

    expect(bridge.sampledVideoFrameCalls, hasLength(1));
    expect(thumbFile.readAsStringSync(), 'better_sampled_frame');
    expect(updatedThumbs, ['v_bad']);

    final info = await svc.getThumbnailScore('v_bad');
    expect(info?.score, closeTo(0.89, 0.001));
    expect(info?.phash, 999999);
    expect(info?.isBad, isFalse);
  });

  test('falls back to existing Drive thumbnail when container is unsupported', () async {
    upsertFiles(db, [
      {
        'id': 'v_mkv',
        'name': 'Movie.mkv',
        'rel_path': 'Movie.mkv',
        'mime_type': 'video/x-matroska',
        'duration_ms': 120000,
      },
    ]);
    upsertThumbStates(db, [('v_mkv', 'ok', '2026-11-01')]);
    final thumbFile = File(p.join(thumbsDir, 'v_mkv.jpg'))
      ..writeAsStringSync('drive_fallback_thumb');
    File(p.join(mountDir, 'Movie.mkv')).writeAsStringSync('fake_mkv');

    bridge.onScoreThumbnail = (_) => const ThumbnailScoreResult(
      score: 0.18,
      isBad: true,
      phash: 42,
      reason: 'dark',
    );
    bridge.onSampleVideoFrames = (_, _, _, _) =>
        const VideoFrameSampleResult(success: false, unsupported: true);

    final tasks = await svc.queueThumbnailQualityScan(fileIds: ['v_mkv']);
    await waitForTasks(tasks);

    expect(thumbFile.readAsStringSync(), 'drive_fallback_thumb');
    expect(updatedThumbs, isEmpty);
  });

  test('extractThumbnailCandidates & setCustomThumbnail update thumb and evict cache', () async {
    upsertFiles(db, [
      {
        'id': 'v_custom',
        'name': 'Reel.mp4',
        'rel_path': 'Reel.mp4',
        'mime_type': 'video/mp4',
        'duration_ms': 10000,
      },
    ]);
    File(p.join(mountDir, 'Reel.mp4')).writeAsStringSync('fake_mp4');

    bridge.onExtractFrameAt = (videoPath, timestampMs, destPath) {
      File(destPath).writeAsStringSync('frame_$timestampMs');
      return true;
    };
    bridge.onScoreThumbnail = (path) {
      final content = File(path).readAsStringSync();
      return ThumbnailScoreResult(
        score: content == 'frame_5000' ? 0.95 : 0.72,
        isBad: false,
        phash: 777,
        reason: 'ok',
      );
    };

    final candidates = await svc.extractThumbnailCandidates('v_custom');
    expect(candidates, hasLength(5));
    expect(candidates.map((c) => c.timestampMs), [1000, 2500, 5000, 7500, 9000]);

    final picked = await svc.setCustomThumbnail('v_custom', timestampMs: 5000);
    expect(picked, isNotNull);
    expect(picked!.score, closeTo(0.95, 0.001));
    expect(
      File(p.join(thumbsDir, 'v_custom.jpg')).readAsStringSync(),
      'frame_5000',
    );
    expect(updatedThumbs, ['v_custom']);

    // Custom image picker path
    final customImg = File(p.join(tmp.path, 'custom_cover.jpg'))
      ..writeAsStringSync('custom_cover_bytes');
    final fromFile = await svc.setCustomThumbnail(
      'v_custom',
      sourceImagePath: customImg.path,
    );
    expect(
      File(p.join(thumbsDir, 'v_custom.jpg')).readAsStringSync(),
      'custom_cover_bytes',
    );
    expect(fromFile?.thumbStatus, 'ok');
    expect(updatedThumbs, ['v_custom', 'v_custom']);
  });
}
