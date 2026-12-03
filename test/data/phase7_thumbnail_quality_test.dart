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

    final row = db.select(
      'SELECT thumb_score, phash, last_opened FROM file_local WHERE file_id = ?',
      ['v1'],
    ).single;
    expect(row['thumb_score'], closeTo(0.78, 0.001));
    expect(row['phash'], 0x00AABBCCDDEEFF11);
    expect(row['last_opened'], 1700000123);
  });

  test('a new score version re-scores stored scores once', () async {
    upsertFiles(db, [
      {
        'id': 'v_old',
        'name': 'Old.mp4',
        'rel_path': 'Old.mp4',
        'mime_type': 'video/mp4',
        'duration_ms': 20000,
      },
    ]);
    upsertThumbStates(db, [('v_old', 'ok', '2026-11-01')]);
    File(p.join(thumbsDir, 'v_old.jpg')).writeAsBytesSync([1, 2, 3, 4]);
    // Scored by an older formula, before any version was recorded.
    db.execute(
      "UPDATE file_local SET thumb_score = 1.0 WHERE file_id = 'v_old'",
    );
    bridge.onScoreThumbnail = (_) => const ThumbnailScoreResult(
      score: 0.61,
      isBad: false,
      phash: 7,
      reason: 'ok',
    );

    final tasks = await svc.queueThumbnailQualityScan();
    expect(tasks, hasLength(1));
    await waitForTasks(tasks);
    final row = db
        .select("SELECT thumb_score FROM file_local WHERE file_id = 'v_old'")
        .single;
    expect(row['thumb_score'], closeTo(0.61, 0.001));

    // Version is now current: nothing is cleared or queued again.
    expect(await svc.queueThumbnailQualityScan(), isEmpty);
  });

  test(
    'replaces bad thumbnail (<0.35) via sampleVideoFrames and evicts cache',
    () async {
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
      bridge.onSampleVideoFrames = (videoPath, destPath, positions) {
        expect(positions, defaultSamplePositions);
        File(destPath).writeAsStringSync('better_sampled_frame');
        return const VideoFrameSampleResult(
          success: true,
          bestScore: 0.89,
          phash: 999999,
          timestampMs: 30000,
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
    },
  );

  test(
    'a forced fix on a video with no thumbnail yet makes one from it',
    () async {
      upsertFiles(db, [
        {
          'id': 'v_new',
          'name': 'New.mp4',
          'rel_path': 'New.mp4',
          'mime_type': 'video/mp4',
          'duration_ms': 20000,
        },
      ]);
      File(p.join(mountDir, 'New.mp4')).writeAsStringSync('video');
      bridge.onSampleVideoFrames = (videoPath, destPath, positions) {
        File(destPath).writeAsStringSync('frame');
        return const VideoFrameSampleResult(
          success: true,
          bestScore: 0.2, // even a dull frame beats a blank card
          phash: 3,
          timestampMs: 5000,
        );
      };

      // Background scoring never touches a video without a thumbnail.
      await waitForTasks(
        await svc.queueThumbnailQualityScan(fileIds: ['v_new']),
      );
      expect(bridge.sampledVideoFrameCalls, isEmpty);

      final forced = await svc.queueThumbnailQualityScan(
        fileIds: ['v_new'],
        force: true,
      );
      await waitForTasks(forced);
      expect(File(p.join(thumbsDir, 'v_new.jpg')).readAsStringSync(), 'frame');
      expect(forced.single.resume['outcome'], thumbFixReplaced);
      expect(bridge.scoredThumbnailPaths, isEmpty);
      expect(updatedThumbs, contains('v_new'));
      expect(
        db
            .select(
              "SELECT thumb_status FROM file_local WHERE file_id = 'v_new'",
            )
            .single['thumb_status'],
        'ok',
      );
    },
  );

  test('a forced fix replaces a thumbnail that cannot be scored', () async {
    upsertFiles(db, [
      {
        'id': 'v_corrupt',
        'name': 'Corrupt.mp4',
        'rel_path': 'Corrupt.mp4',
        'mime_type': 'video/mp4',
        'duration_ms': 20000,
      },
    ]);
    upsertThumbStates(db, [('v_corrupt', 'ok', '2026-11-01')]);
    final thumb = File(p.join(thumbsDir, 'v_corrupt.jpg'))
      ..writeAsStringSync('');
    File(p.join(mountDir, 'Corrupt.mp4')).writeAsStringSync('video');
    bridge.onScoreThumbnail = (_) => null;
    bridge.onSampleVideoFrames = (videoPath, destPath, positions) {
      File(destPath).writeAsStringSync('sampled_frame');
      return const VideoFrameSampleResult(
        success: true,
        bestScore: 0.2,
        phash: 2,
        timestampMs: 10000,
      );
    };

    // Unforced, an unreadable JPEG is left alone.
    await waitForTasks(
      await svc.queueThumbnailQualityScan(fileIds: ['v_corrupt']),
    );
    expect(thumb.readAsStringSync(), '');

    final forced = await svc.queueThumbnailQualityScan(
      fileIds: ['v_corrupt'],
      force: true,
    );
    await waitForTasks(forced);
    expect(thumb.readAsStringSync(), 'sampled_frame');
    expect(forced.single.resume['outcome'], thumbFixReplaced);
  });

  test('a forced fix replaces a thumbnail whose score passes', () async {
    upsertFiles(db, [
      {
        'id': 'v_intro',
        'name': 'Intro.mp4',
        'rel_path': 'Intro.mp4',
        'mime_type': 'video/mp4',
        'duration_ms': 20000,
      },
    ]);
    upsertThumbStates(db, [('v_intro', 'ok', '2026-11-01')]);
    final thumb = File(p.join(thumbsDir, 'v_intro.jpg'))
      ..writeAsStringSync('studio_intro');
    File(p.join(mountDir, 'Intro.mp4')).writeAsStringSync('video');
    bridge.onScoreThumbnail = (_) => const ThumbnailScoreResult(
      score: 0.9,
      isBad: false,
      phash: 1,
      reason: 'ok',
    );
    bridge.onSampleVideoFrames = (videoPath, destPath, positions) {
      File(destPath).writeAsStringSync('mid_video_frame');
      return const VideoFrameSampleResult(
        success: true,
        bestScore: 0.7,
        phash: 2,
        timestampMs: 10000,
      );
    };

    // Unforced, a passing score leaves the thumbnail alone.
    await waitForTasks(
      await svc.queueThumbnailQualityScan(fileIds: ['v_intro']),
    );
    expect(thumb.readAsStringSync(), 'studio_intro');

    final forced = await svc.queueThumbnailQualityScan(
      fileIds: ['v_intro'],
      force: true,
    );
    await waitForTasks(forced);
    expect(thumb.readAsStringSync(), 'mid_video_frame');
    // The outcome is what the UI reports once the fix ends.
    expect(forced.single.resume['outcome'], thumbFixReplaced);

    bridge.onSampleVideoFrames = (_, _, _) =>
        const VideoFrameSampleResult(success: false, unsupported: true);
    final unreadable = await svc.queueThumbnailQualityScan(
      fileIds: ['v_intro'],
      force: true,
    );
    await waitForTasks(unreadable);
    expect(unreadable.single.resume['outcome'], thumbFixUnreadable);
  });

  test(
    'falls back to existing Drive thumbnail when container is unsupported',
    () async {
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
      bridge.onSampleVideoFrames = (_, _, _) =>
          const VideoFrameSampleResult(success: false, unsupported: true);

      final tasks = await svc.queueThumbnailQualityScan(fileIds: ['v_mkv']);
      await waitForTasks(tasks);

      expect(thumbFile.readAsStringSync(), 'drive_fallback_thumb');
      expect(updatedThumbs, isEmpty);
    },
  );

  test(
    'cancelled candidate sampling stops after the in-flight frame',
    () async {
      upsertFiles(db, [
        {
          'id': 'cancel',
          'name': 'cancel.mp4',
          'rel_path': 'cancel.mp4',
          'mime_type': 'video/mp4',
          'duration_ms': 10000,
        },
      ]);
      File(p.join(mountDir, 'cancel.mp4')).writeAsStringSync('video');
      var cancelled = false;
      bridge.onExtractFrameAt = (videoPath, timestampMs, destPath) {
        File(destPath).writeAsStringSync('frame');
        cancelled = true;
        return true;
      };
      final result = await svc.extractThumbnailCandidates(
        'cancel',
        isCancelled: () => cancelled,
      );
      expect(result, isEmpty);
      expect(bridge.extractedFrameCalls, hasLength(1));
      expect(bridge.scoredThumbnailPaths, isEmpty);
      expect(
        File(bridge.extractedFrameCalls.single.destPath).existsSync(),
        isFalse,
      );
    },
  );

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
      final content = String.fromCharCodes(File(path).readAsBytesSync());
      return ThumbnailScoreResult(
        score: content == 'frame_5000' ? 0.95 : 0.72,
        isBad: false,
        phash: 777,
        reason: 'ok',
      );
    };

    final candidates = await svc.extractThumbnailCandidates('v_custom');
    expect(candidates, hasLength(5));
    expect(candidates.map((c) => c.timestampMs), [
      1000,
      2500,
      5000,
      7500,
      9000,
    ]);

    final picked = await svc.setCustomThumbnail('v_custom', timestampMs: 5000);
    expect(picked, isNotNull);
    expect(picked!.score, closeTo(0.95, 0.001));
    expect(
      File(p.join(thumbsDir, 'v_custom.jpg')).readAsStringSync(),
      'frame_5000',
    );
    expect(updatedThumbs, ['v_custom']);

    // Custom image picker path
    final coverBytes = <int>[0xFF, 0xD8, 0xFF, ...'custom_cover'.codeUnits];
    final customImg = File(p.join(tmp.path, 'custom_cover.jpg'))
      ..writeAsBytesSync(coverBytes);
    final fromFile = await svc.setCustomThumbnail(
      'v_custom',
      sourceImagePath: customImg.path,
    );
    expect(
      File(p.join(thumbsDir, 'v_custom.jpg')).readAsBytesSync(),
      coverBytes,
    );
    expect(fromFile?.thumbStatus, 'ok');
    expect(updatedThumbs, ['v_custom', 'v_custom']);
  });
}
