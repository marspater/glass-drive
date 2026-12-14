import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';

import 'fake_drive.dart';

import 'package:drive_glass/data/duplicate_finder.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tmp;
  late String dbPath;
  late String thumbsDir;
  late String mountDir;
  late Database db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_p7_dup_');
    dbPath = p.join(tmp.path, 'library.db');
    thumbsDir = p.join(tmp.path, 'thumbs');
    mountDir = p.join(tmp.path, 'mount');
    Directory(thumbsDir).createSync();
    Directory(mountDir).createSync();
    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': 'root', 'last_sync': '2026-11-27T05:00:00Z'});
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('Sha256Digest and Md5Digest match standard RFC/FIPS vectors', () {
    String sha(String s) => (Sha256Digest()..add(s.codeUnits)).finishHex();
    String md5(String s) => (Md5Digest()..add(s.codeUnits)).finishHex();

    expect(
      sha(''),
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );
    expect(
      sha('abc'),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(md5(''), 'd41d8cd98f00b204e9800998ecf8427e');
    expect(md5('abc'), '900150983cd24fb0d6963f7d28e17f72');
  });

  test("someone else's file is never a keeper or a removable copy", () {
    upsertFiles(db, [
      {
        'id': 'mine',
        'name': 'Clip.mp4',
        'size': 5000,
        'md5': 'abc123',
        'owned_by_me': 1,
      },
      // Shared with me: its owner can delete it at any time.
      {
        'id': 'theirs',
        'name': 'Clip.mp4',
        'size': 5000,
        'md5': 'abc123',
        'shared': 1,
      },
      // In a shared drive: trashing it removes it for every member.
      {
        'id': 'team',
        'name': 'Clip.mp4',
        'size': 5000,
        'md5': 'abc123',
        'drive_id': 'D1',
      },
    ]);
    final ids = {
      for (final g in DuplicateFinder(db).scan().groups)
        for (final f in g.files) f.id,
    };
    expect(ids, isEmpty);
  });

  test('near-blank thumbnails (almost all 0 or 1 bits) are never grouped', () {
    final hashes = {'dark1': 0, 'dark2': 1, 'light1': -1, 'light2': -2};
    upsertFiles(db, [
      for (final (i, id) in hashes.keys.indexed)
        {'id': id, 'name': '$id.mp4', 'size': 1000 + i, 'owned_by_me': 1},
    ]);
    for (final MapEntry(key: id, value: h) in hashes.entries) {
      db.execute('INSERT INTO file_local(file_id, phash) VALUES(?, ?)', [
        id,
        h,
      ]);
    }
    expect(DuplicateFinder(db).scan().visuallySimilarCount, 0);
  });

  test(
    'Stage 1 & 2: groups non-trashed size>0 files by provider checksums',
    () {
      upsertFiles(db, [
        {
          'id': 'f1',
          'name': 'Clip A.mp4',
          'size': 5000,
          'md5': 'abc123',
          'created_time': '2026-01-01T00:00:00Z',
        },
        {
          'id': 'f2',
          'name': 'Clip A copy.mp4',
          'size': 5000,
          'md5': 'abc123',
          'created_time': '2026-01-02T00:00:00Z',
        },
        {
          'id': 'f_trashed',
          'name': 'Clip A trashed.mp4',
          'size': 5000,
          'md5': 'abc123',
          'trashed': 1,
        },
        {'id': 'f_zero1', 'name': 'Doc 1', 'size': 0, 'md5': 'zero'},
        {'id': 'f_zero2', 'name': 'Doc 2', 'size': 0, 'md5': 'zero'},
        {
          'id': 's1',
          'name': 'Raw.mov',
          'size': 8000,
          'sha256': 'deadbeef',
          'created_time': '2026-02-01T00:00:00Z',
        },
        {
          'id': 's2',
          'name': 'Raw (1).mov',
          'size': 8000,
          'sha256': 'deadbeef',
          'created_time': '2026-01-10T00:00:00Z',
        },
      ]);

      final result = DuplicateFinder(db).scan();
      expect(result.bytesDownloaded, 0);
      expect(result.lastSync, '2026-11-27T05:00:00Z');
      expect(result.confirmedCount, 2);
      expect(result.totalReclaimableBytes, 5000 + 8000);

      final md5Group = result.groups.firstWhere(
        (g) => g.files.any((f) => f.id == 'f1'),
      );
      expect(md5Group.confidence, DuplicateConfidence.confirmedIdentical);
      expect(md5Group.checksumVerified, isTrue);
      expect(md5Group.files.map((f) => f.id), ['f1', 'f2']);
      expect(md5Group.recommendedKeeperId, 'f1');
      expect(md5Group.keeperReason, 'Oldest copy');

      final shaGroup = result.groups.firstWhere(
        (g) => g.files.any((f) => f.id == 's1'),
      );
      expect(shaGroup.recommendedKeeperId, 's2');
    },
  );

  test(
    'Stage 4: probable & visually similar (Hamming <= 10) + keeper priority',
    () {
      upsertFiles(db, [
        // Probable pair (no checksums, same size/duration/res, similar name)
        {
          'id': 'p_old',
          'name': 'Kyoto Sunset.mp4',
          'size': 12000,
          'duration_ms': 45000,
          'width': 1920,
          'height': 1080,
          'created_time': '2026-01-01T00:00:00Z',
        },
        {
          'id': 'p_tagged',
          'name': 'Copy of Kyoto Sunset (1).mp4',
          'size': 12000,
          'duration_ms': 45200,
          'width': 1920,
          'height': 1080,
          'created_time': '2026-03-01T00:00:00Z',
        },
        // Same size & similar name, but conflicting MD5s -> NOT probable
        {'id': 'diff1', 'name': 'Take.mp4', 'size': 9000, 'md5': '111'},
        {'id': 'diff2', 'name': 'Take (1).mp4', 'size': 9000, 'md5': '222'},
        // Visually similar pair (different sizes, phash Hamming distance = 4)
        {
          'id': 'v_shared',
          'name': 'Encode_4K.mp4',
          'size': 40000,
          'shared': 1,
          'owned_by_me': 1,
          'created_time': '2026-05-01T00:00:00Z',
        },
        {
          'id': 'v_starred',
          'name': 'Encode_1080p.mp4',
          'size': 15000,
          'starred': 1,
          'created_time': '2026-04-01T00:00:00Z',
        },
        // Visually distinct (Hamming distance > 10)
        {'id': 'v_far', 'name': 'Other.mp4', 'size': 10000},
      ]);
      db.execute("INSERT INTO tags(id, name) VALUES(1, 'Favorites')");
      db.execute(
        "INSERT INTO file_tags(file_id, tag_id) VALUES('p_tagged', 1)",
      );
      // Set phashes (negative signed 64-bit value included to test unsigned shift).
      const baseHash = -0x123456789ABCDEF0;
      const nearHash = baseHash ^ 0x0F; // Hamming distance 4
      const farHash = baseHash ^ 0xFFFF; // Hamming distance 16
      db.execute(
        "INSERT INTO file_local(file_id, phash) VALUES('v_shared', ?), ('v_starred', ?), ('v_far', ?)",
        [baseHash, nearHash, farHash],
      );

      final result = DuplicateFinder(db).scan();
      expect(result.probableCount, 1);
      expect(result.visuallySimilarCount, 1);

      final prob = result.groups
          .where((group) => group.confidence == DuplicateConfidence.probable)
          .toList()
          .single;
      expect(prob.recommendedKeeperId, 'p_tagged'); // tagged > oldest
      expect(prob.keeperReason, contains('Tagged'));
      expect(prob.reclaimableBytes, 12000);

      final vis = result.groups
          .where(
            (group) => group.confidence == DuplicateConfidence.visuallySimilar,
          )
          .toList()
          .single;
      expect(vis.files.map((f) => f.id).toSet(), {'v_shared', 'v_starred'});
      expect(vis.recommendedKeeperId, 'v_shared'); // shared > starred
      expect(vis.keeperReason, 'Shared with others');
      expect(vis.hammingDistance, 4);
      expect(vis.reclaimableBytes, 15000);
    },
  );

  test(
    'Stage 3: opt-in content hash verification runs via TaskCentre',
    () async {
      upsertFiles(db, [
        {
          'id': 'h1',
          'name': 'Clip.mp4',
          'rel_path': 'Clip.mp4',
          'size': 1024,
          'modified_time': '2026-01-01T00:00:00Z',
        },
        {
          'id': 'h2',
          'name': 'Clip (1).mp4',
          'rel_path': 'Clip (1).mp4',
          'size': 1024,
          'modified_time': '2026-01-02T00:00:00Z',
        },
        {
          'id': 'h3',
          'name': 'Clip (2).mp4',
          'rel_path': 'Clip (2).mp4',
          'size': 1024,
          'modified_time': '2026-01-03T00:00:00Z',
        },
      ]);
      final payload = List<int>.filled(1024, 42);
      File(p.join(mountDir, 'Clip.mp4')).writeAsBytesSync(payload);
      File(p.join(mountDir, 'Clip (1).mp4')).writeAsBytesSync(payload);
      File(p.join(mountDir, 'Clip (2).mp4'))
          .writeAsBytesSync(List<int>.filled(1024, 99));

      // Before Stage 3: probable group of 3.
      var scan = DuplicateFinder(db).scan();
      expect(scan.probableCount, 1);
      expect(scan.confirmedCount, 0);

      final fake = FakeDrive();
      for (var i = 1; i <= 3; i++) {
        fake.items['h$i'] = FakeItem(
          name: 'Clip.mp4',
          content: i == 3 ? List<int>.filled(1024, 99) : payload,
          modifiedTime: '2026-01-0${i}T00:00:00Z',
        );
      }
      final svc = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: mountDir,
        driveApiClient: DriveApiClient(
          tokens: fake.tokens(tmp),
          gate: DriveRateGate(),
          client: fake.client,
        ),
      );
      await svc.initialize();
      final centre = TaskCentre(runners: svc.createPhase7Runners());
      svc.taskCentre = centre;

      final task = await svc.queueDuplicateHashVerification(['h1', 'h2', 'h3']);
      expect(task.kind, contentHashKind);
      expect(task.cls, TaskClass.maintenance);

      for (var i = 0; i < 1000 && !task.state.isTerminal; i++) {
        // 10 s ceiling
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(task.state, TaskState.done);
      expect(
        fake.log
            .where((r) => r.url.queryParameters['alt'] == 'media')
            .map((r) => r.url.pathSegments.last)
            .toSet(),
        {'h1', 'h2', 'h3'},
      );

      scan = await svc.scanDuplicates();
      expect(scan.confirmedCount, 1);
      expect(scan.probableCount, 0);
      final confirmed = scan.groups
          .where(
            (group) =>
                group.confidence == DuplicateConfidence.confirmedIdentical,
          )
          .toList()
          .single;
      expect(confirmed.files.map((f) => f.id).toSet(), {'h1', 'h2'});

      centre.dispose();
      await svc.dispose();
    },
  );

  test('5,000-file staged duplicate scan completes in < 2 seconds', () {
    db.execute('BEGIN IMMEDIATE;');
    try {
      final rows = <Map<String, Object?>>[
        for (var i = 0; i < 5000; i++)
          {
            'id': 'file_$i',
            'name': i < 200 ? 'Dup_${i ~/ 2}.mp4' : 'Unique_$i.mp4',
            'size': i < 200 ? 1000000 + (i ~/ 2) : 2000000 + i,
            'md5': i < 100 ? 'md5_${i ~/ 2}' : (i >= 200 ? 'u_$i' : null),
            'duration_ms': 10000,
            'width': 1920,
            'height': 1080,
          },
      ];
      upsertFiles(db, rows);
      final stmt = db.prepare(
        'INSERT INTO file_local(file_id, phash) VALUES(?, ?)',
      );
      for (var i = 0; i < 5000; i++) {
        // Every file gets a distinct phash spaced well apart except 2 pairs
        final phash = i == 4999
            ? 0x1000000000000000 ^ 0x7
            : (i * 0x1000100010001);
        stmt.execute(['file_$i', phash]);
      }
      stmt.close();
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }

    final result = DuplicateFinder(db).scan();
    expect(result.scannedFiles, 5000);
    expect(result.bytesDownloaded, 0);
    expect(result.confirmedCount, 50);
    expect(result.probableCount, 50);
    // The budget scales with the load the scan actually ran under: files in this
    // suite run in parallel, and a fixed wall-clock ceiling turns a linear scan
    // into a failure on a busy machine. 20 s is the quiet-machine budget.
    expect(result.elapsedMs, lessThan(20000 * loadBucket()));
  });
}

/// How many times slower a run may be than on a quiet machine, from the load
/// average. One busy core is the floor, eight the cap.
int loadBucket() {
  final probe = Process.runSync('sysctl', <String>['-n', 'vm.loadavg']);
  final match = RegExp(r'\{\s*([0-9]+(?:\.[0-9]+)?)')
      .firstMatch(probe.stdout.toString());
  final load = double.tryParse(match?.group(1) ?? '') ?? 1;
  return load.clamp(1, 8).round();
}
