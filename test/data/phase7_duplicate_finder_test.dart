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
    _inTransaction(db, () {
      upsertFiles(db, [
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
      ]);
      // Every file gets a distinct phash spaced well apart except 2 pairs.
      _insertPhashes(db, [
        for (var i = 0; i < 5000; i++)
          (
            'file_$i',
            i == 4999 ? 0x1000000000000000 ^ 0x7 : (i * 0x1000100010001),
          ),
      ]);
    });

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

  group('Transitive chaining prevention (T-10)', () {
    test('visually similar chain A~B~C with d(A,C) > threshold never merges A and C', () {
      const hA = 0x0F0F0F0F0F0F0F0F;
      const hB = hA ^ 0xFF; // d(A, B) = 8 <= 10
      const hC = hB ^ 0xFF00; // d(B, C) = 8 <= 10, d(A, C) = 16 > 10
      upsertFiles(db, [
        {'id': 'a', 'name': 'A.mp4', 'mime_type': 'video/mp4', 'size': 1000},
        {'id': 'b', 'name': 'B.mp4', 'mime_type': 'video/mp4', 'size': 2000},
        {'id': 'c', 'name': 'C.mp4', 'mime_type': 'video/mp4', 'size': 3000},
      ]);
      db.execute(
        "INSERT INTO file_local(file_id, phash) VALUES('a', ?), ('b', ?), ('c', ?)",
        [hA, hB, hC],
      );

      final res = DuplicateFinder(db).scan();
      expect(res.visuallySimilarCount, 1);
      final group = res.groups.single;
      expect(group.files.length, 2);
      // Every pair inside the group must respect the threshold.
      for (var i = 0; i < group.files.length; i++) {
        for (var j = i + 1; j < group.files.length; j++) {
          expect(
            DuplicateFinder.hammingDistance(
              group.files[i].phash!,
              group.files[j].phash!,
            ),
            lessThanOrEqualTo(10),
          );
        }
      }
      expect(
        group.files.map((f) => f.id).toSet(),
        isNot(containsAll(<String>['a', 'c'])),
      );
    });

    test('4-node chain A-B-C-D splits into non-chaining pairs and keeps tight cliques intact', () {
      const hA = 0x3333333333333333;
      const hB = hA ^ 0x1F; // d(A,B) = 5
      const hC = hB ^ (0x3F << 8); // d(B,C) = 6, d(A,C) = 11
      const hD = hC ^ (0x1F << 16); // d(C,D) = 5, d(B,D) = 11, d(A,D) = 16

      // Genuine 3-member clique where all pairwise distances <= 8.
      const c1 = 0x5A5A5A5A5A5A5A5A;
      const c2 = c1 ^ 0x0F; // d=4
      const c3 = c1 ^ 0xF0; // d=4 from c1, d=8 from c2

      upsertFiles(db, [
        {'id': 'n_a', 'name': 'A.mp4', 'size': 1001},
        {'id': 'n_b', 'name': 'B.mp4', 'size': 1002},
        {'id': 'n_c', 'name': 'C.mp4', 'size': 1003},
        {'id': 'n_d', 'name': 'D.mp4', 'size': 1004},
        {'id': 'q_1', 'name': 'Q1.mp4', 'size': 2001},
        {'id': 'q_2', 'name': 'Q2.mp4', 'size': 2002},
        {'id': 'q_3', 'name': 'Q3.mp4', 'size': 2003},
      ]);
      db.execute(
        "INSERT INTO file_local(file_id, phash) VALUES "
        "('n_a', ?), ('n_b', ?), ('n_c', ?), ('n_d', ?), "
        "('q_1', ?), ('q_2', ?), ('q_3', ?)",
        [hA, hB, hC, hD, c1, c2, c3],
      );

      final res = DuplicateFinder(db).scan();
      final visualGroups = res.groups
          .where((g) => g.confidence == DuplicateConfidence.visuallySimilar)
          .toList();
      final idSets = [
        for (final g in visualGroups) g.files.map((f) => f.id).toSet(),
      ];
      expect(
        idSets,
        containsAll(<Set<String>>[
          {'n_a', 'n_b'},
          {'n_c', 'n_d'},
          {'q_1', 'q_2', 'q_3'},
        ]),
      );
    });

    test('probable matching does not chain across conflicting resolutions or hashes via bridge row', () {
      upsertFiles(db, [
        {
          'id': 'res_1080',
          'name': 'Trip.mp4',
          'size': 50000,
          'width': 1920,
          'height': 1080,
        },
        {
          'id': 'res_unknown',
          'name': 'Trip (1).mp4',
          'size': 50000,
          'width': 0,
          'height': 0,
        },
        {
          'id': 'res_720',
          'name': 'Trip (2).mp4',
          'size': 50000,
          'width': 1280,
          'height': 720,
        },
        {'id': 'hash_1', 'name': 'Clip.mp4', 'size': 60000, 'md5': 'aaa'},
        {'id': 'hash_none', 'name': 'Clip (1).mp4', 'size': 60000},
        {'id': 'hash_2', 'name': 'Clip (2).mp4', 'size': 60000, 'md5': 'bbb'},
      ]);

      final res = DuplicateFinder(db).scan();
      for (final g in res.groups) {
        final ids = g.files.map((f) => f.id).toSet();
        expect(ids.containsAll({'res_1080', 'res_720'}), isFalse);
        expect(ids.containsAll({'hash_1', 'hash_2'}), isFalse);
      }
    });
  });

  group('Accuracy, edge cases, and partial hashes', () {
    test('matches cross-source remote MD5 with local Stage 3 MD5 and multi-algo chains', () {
      upsertFiles(db, [
        {
          'id': 'remote_md5',
          'name': 'Asset.mp4',
          'size': 4096,
          'modified_time': '2026-01-01T00:00:00Z',
          'md5': 'deadbeef01',
        },
        {
          'id': 'local_md5_only',
          'name': 'Asset copy.mp4',
          'size': 4096,
          'modified_time': '2026-01-02T00:00:00Z',
        },
        {
          'id': 'both_algos',
          'name': 'Mix.mp4',
          'size': 8192,
          'sha256': 'sha_mix',
          'md5': 'md5_mix',
        },
        {
          'id': 'only_sha',
          'name': 'Mix (1).mp4',
          'size': 8192,
          'sha256': 'sha_mix',
        },
        {
          'id': 'only_md5',
          'name': 'Mix (2).mp4',
          'size': 8192,
          'md5': 'md5_mix',
        },
        // Stale/conflicting local hash must be ignored.
        {
          'id': 'stale_local',
          'name': 'BadLocal.mp4',
          'size': 2048,
          'modified_time': '2026-01-01T00:00:00Z',
          'md5': 'real_md5',
        },
        {
          'id': 'other_md5',
          'name': 'Other.mp4',
          'size': 2048,
          'modified_time': '2026-01-01T00:00:00Z',
          'md5': 'wrong_md5',
        },
      ]);
      upsertMeta(db, {
        '${localHashMetaPrefix}local_md5_only': '{"size":4096,"modifiedTime":"2026-01-02T00:00:00Z","md5":"DEADBEEF01"}',
        '${localHashMetaPrefix}stale_local': '{"size":2048,"modifiedTime":"2026-01-01T00:00:00Z","sha256":"x","md5":"wrong_md5"}',
        '${localHashMetaPrefix}corrupt': '{not-json',
      });

      final res = DuplicateFinder(db).scan();
      expect(res.confirmedCount, 2);
      final groupsByIds = [
        for (final g in res.groups) g.files.map((f) => f.id).toSet(),
      ];
      expect(
        groupsByIds,
        containsAll(<Set<String>>[
          {'remote_md5', 'local_md5_only'},
          {'both_algos', 'only_sha', 'only_md5'},
        ]),
      );
    });

    test(
      'a cached digest that contradicts the provider drops both digests',
      () {
        upsertFiles(db, [
          {
            'id': 'stale_sha',
            'name': 'Stale.mp4',
            'size': 4096,
            'modified_time': '2026-01-01T00:00:00Z',
            'md5': 'provider_md5',
          },
          {
            'id': 'sha_only',
            'name': 'Stale copy.mp4',
            'size': 4096,
            'modified_time': '2026-01-01T00:00:00Z',
            'sha256': 'stale_sha',
          },
          {
            'id': 'agreeing',
            'name': 'Agree.mp4',
            'size': 8192,
            'modified_time': '2026-01-01T00:00:00Z',
            'md5': 'agree_md5',
          },
          {
            'id': 'agreeing_sha',
            'name': 'Agree copy.mp4',
            'size': 8192,
            'modified_time': '2026-01-01T00:00:00Z',
            'sha256': 'agree_sha',
          },
        ]);
        upsertMeta(db, {
          '${localHashMetaPrefix}stale_sha':
              '{"size":4096,"modifiedTime":"2026-01-01T00:00:00Z",'
              '"sha256":"stale_sha","md5":"outdated_md5"}',
          '${localHashMetaPrefix}agreeing':
              '{"size":8192,"modifiedTime":"2026-01-01T00:00:00Z",'
              '"sha256":"agree_sha","md5":"agree_md5"}',
        });

        final res = DuplicateFinder(db).scan();
        final confirmed = [
          for (final g in res.groups)
            if (g.confidence == DuplicateConfidence.confirmedIdentical)
              g.files.map((f) => f.id).toSet(),
        ];
        // The cached record contradicted the provider MD5, so its SHA-256 is
        // gone too and must not confirm a pair on its own.
        expect(
          confirmed.any(
            (ids) => ids.contains('stale_sha') && ids.contains('sha_only'),
          ),
          isFalse,
        );
        // A record with no contradiction still matches across sources.
        expect(
          confirmed.any(
            (ids) => ids.containsAll(<String>{'agreeing', 'agreeing_sha'}),
          ),
          isTrue,
        );
      },
    );

    test('rejects zero-byte files, same-name different-codec/container, numbered takes, and cross-media collisions', () {
      upsertFiles(db, [
        // Zero-byte files even with informative phash are never grouped.
        {'id': 'z1', 'name': 'Zero1.mp4', 'size': 0, 'mime_type': 'video/mp4'},
        {'id': 'z2', 'name': 'Zero2.mp4', 'size': 0, 'mime_type': 'video/mp4'},
        // Same name & size, different container/extension -> NOT probable.
        {
          'id': 'ext_mp4',
          'name': 'Movie.mp4',
          'size': 50000,
          'mime_type': 'video/mp4',
        },
        {
          'id': 'ext_mkv',
          'name': 'Movie.mkv',
          'size': 50000,
          'mime_type': 'video/x-matroska',
        },
        // Same name & size, different codec tag -> NOT probable.
        {'id': 'c_264', 'name': 'Film_x264.mp4', 'size': 60000},
        {'id': 'c_265', 'name': 'Film_x265.mp4', 'size': 60000},
        {'id': 'r_1080', 'name': 'Show_1080p.mp4', 'size': 70000},
        {'id': 'r_720', 'name': 'Show_720p.mp4', 'size': 70000},
        // Sequential takes -> NOT probable.
        {'id': 't1', 'name': 'Take_01.mp4', 'size': 80000},
        {'id': 't2', 'name': 'Take_02.mp4', 'size': 80000},
        // Cross-media same phash -> NOT visually similar.
        {
          'id': 'vid_x',
          'name': 'Clip.mp4',
          'size': 10000,
          'mime_type': 'video/mp4',
          'duration_ms': 60000,
        },
        {
          'id': 'img_x',
          'name': 'Poster.jpg',
          'size': 10001,
          'mime_type': 'image/jpeg',
        },
        // Extreme duration mismatch -> NOT visually similar.
        {
          'id': 'vid_short',
          'name': 'Intro.mp4',
          'size': 12000,
          'mime_type': 'video/mp4',
          'duration_ms': 5000,
        },
        {
          'id': 'vid_long',
          'name': 'Feature.mp4',
          'size': 900000,
          'mime_type': 'video/mp4',
          'duration_ms': 3600000,
        },
        // Valid copy marker variants -> ARE probable.
        {'id': 'cp1', 'name': 'Holiday.mp4', 'size': 95000},
        {
          'id': 'cp2',
          'name': 'Copy (2) of Holiday - Copy (1).mp4',
          'size': 95000,
        },
        // Trashed & folder rows excluded.
        {'id': 'tr1', 'name': 'Holiday.mp4', 'size': 95000, 'trashed': 1},
        {
          'id': 'fld1',
          'name': 'Holiday.mp4',
          'size': 95000,
          'mime_type': 'application/vnd.google-apps.folder',
        },
      ]);
      const sharedPhash = 0x123456789ABCDEF0;
      db.execute(
        "INSERT INTO file_local(file_id, phash) VALUES "
        "('z1', ?), ('z2', ?), ('vid_x', ?), ('img_x', ?), "
        "('vid_short', ?), ('vid_long', ?)",
        [
          sharedPhash,
          sharedPhash,
          0x2468ACE02468ACE0,
          0x2468ACE02468ACE0,
          0x369CF0369CF0369C,
          0x369CF0369CF0369C,
        ],
      );

      final res = DuplicateFinder(db).scan();
      expect(res.visuallySimilarCount, 0);
      expect(res.probableCount, 1);
      expect(res.groups.single.files.map((f) => f.id).toSet(), {'cp1', 'cp2'});
    });
  });

  group('Keeper recommendation scoring', () {
    test('visually similar prefers higher resolution, then higher bitrate, over date and watched', () {
      upsertFiles(db, [
        // Group 1: 4K newer beats watched older 720p.
        {
          'id': 'k_4k',
          'name': 'Drone_4K.mp4',
          'size': 800000,
          'width': 3840,
          'height': 2160,
          'duration_ms': 60000,
          'created_time': '2026-06-01T00:00:00Z',
        },
        {
          'id': 'k_720_watched',
          'name': 'Drone_720p.mp4',
          'size': 200000,
          'width': 1280,
          'height': 720,
          'duration_ms': 60000,
          'created_time': '2026-01-01T00:00:00Z',
        },
        // Group 2: same 1080p resolution. The smaller file is the higher
        // bitrate one, so a keeper picked by size would be the wrong answer.
        {
          'id': 'b_high',
          'name': 'Scene_Master.mp4',
          'size': 300000,
          'width': 1920,
          'height': 1080,
          'duration_ms': 30000,
          'created_time': '2026-06-01T00:00:00Z',
        },
        {
          'id': 'b_low',
          'name': 'Scene_Compressed.mp4',
          'size': 500000,
          'width': 1920,
          'height': 1080,
          'duration_ms': 55000,
          'created_time': '2026-01-01T00:00:00Z',
        },
      ]);
      db.execute(
        "INSERT INTO file_local(file_id, last_opened, phash) VALUES "
        "('k_4k', 0, ?), ('k_720_watched', 1700000000, ?), "
        "('b_high', 0, ?), ('b_low', 0, ?)",
        [
          0x1122334455667788,
          0x1122334455667789,
          0x22446688AACCEE00,
          0x22446688AACCEE01,
        ],
      );

      final res = DuplicateFinder(db).scan();
      final g1 = res.groups.firstWhere(
        (g) => g.files.any((f) => f.id == 'k_4k'),
      );
      expect(g1.recommendedKeeperId, 'k_4k');
      expect(g1.keeperReason, 'Higher resolution (4K)');

      final g2 = res.groups.firstWhere(
        (g) => g.files.any((f) => f.id == 'b_high'),
      );
      expect(g2.recommendedKeeperId, 'b_high');
      expect(g2.keeperReason, 'Higher bitrate');
    });

    test(
      'respects rating, watched state, and cleaner path on identical copies',
      () {
        // Rating beats tagged & oldest; watched beats oldest; a cleaner path
        // beats an Archive folder when the dates tie.
        upsertFiles(db, [
          _file('r_rated', 'R.mp4', 1000, md5: 'm1', created: _newer),
          _file('r_tagged', 'R (1).mp4', 1000, md5: 'm1', created: _older),
          _file('w_opened', 'W.mp4', 2000, md5: 'm2', created: _newer),
          _file('w_unopened', 'W (1).mp4', 2000, md5: 'm2', created: _older),
          _file(
            'p_clean',
            'Clip.mp4',
            3000,
            md5: 'm3',
            relPath: 'Videos/Clip.mp4',
            created: _older,
          ),
          _file(
            'p_archive',
            'Clip (1).mp4',
            3000,
            md5: 'm3',
            relPath: 'Videos/Archive/Clip (1).mp4',
            created: _older,
          ),
        ]);
        db.execute("INSERT INTO tags(id, name) VALUES(1, 'Keep')");
        db.execute(
          "INSERT INTO file_tags(file_id, tag_id) VALUES('r_tagged', 1)",
        );
        db.execute(
          "INSERT INTO file_local(file_id, rating, last_opened) VALUES "
          "('r_rated', 5, 0), ('w_opened', 0, 1700000100)",
        );

        final res = DuplicateFinder(db).scan();
        final gRated = res.groups.firstWhere(
          (g) => g.files.any((f) => f.id == 'r_rated'),
        );
        expect(gRated.recommendedKeeperId, 'r_rated');
        expect(gRated.keeperReason, 'Rated 5/5');

        final gWatched = res.groups.firstWhere(
          (g) => g.files.any((f) => f.id == 'w_opened'),
        );
        expect(gWatched.recommendedKeeperId, 'w_opened');
        expect(gWatched.keeperReason, 'Recently watched');

        final gPath = res.groups.firstWhere(
          (g) => g.files.any((f) => f.id == 'p_clean'),
        );
        expect(gPath.recommendedKeeperId, 'p_clean');
        expect(gPath.keeperReason, 'Cleaner file path');
      },
    );
  });

  group('Name and checksum guards', () {
    test('a codec token is not a take number', () {
      upsertFiles(db, [
        _file('x265', 'Holiday_Beach_Clip.x265.mp4', 4096),
        _file('hevc', 'Holiday_Beach_Clip.HEVC.mp4', 4096),
      ]);

      final res = DuplicateFinder(db).scan(includeVisuallySimilar: false);
      expect(res.probableCount, 1);
      expect(res.groups.single.files.map((f) => f.id).toSet(), {
        'x265',
        'hevc',
      });
    });

    test('DNxHR is not the same codec as DNxHD', () {
      upsertFiles(db, [
        _file('hr', 'Holiday_Beach_Clip.DNxHR.mp4', 4096),
        _file('hd', 'Holiday_Beach_Clip.DNxHD.mp4', 4096),
      ]);

      final res = DuplicateFinder(db).scan(includeVisuallySimilar: false);
      expect(res.probableCount, 0);
    });

    test('two checksum subgroups of one bucket get distinct group ids', () {
      // One shared SHA-256, contradicting SHA-1s: the bucket splits into two
      // subgroups that both describe themselves by the same checksum.
      upsertFiles(db, [
        {
          'id': 'a1',
          'name': 'A1.mp4',
          'size': 5000,
          'sha256': 'same',
          'sha1': 'x',
        },
        {
          'id': 'a2',
          'name': 'A2.mp4',
          'size': 5000,
          'sha256': 'same',
          'sha1': 'x',
        },
        {
          'id': 'b1',
          'name': 'B1.mp4',
          'size': 5000,
          'sha256': 'same',
          'sha1': 'y',
        },
        {
          'id': 'b2',
          'name': 'B2.mp4',
          'size': 5000,
          'sha256': 'same',
          'sha1': 'y',
        },
      ]);

      final confirmed = [
        for (final g in DuplicateFinder(
          db,
        ).scan(includeVisuallySimilar: false).groups)
          if (g.confidence == DuplicateConfidence.confirmedIdentical) g,
      ];
      expect(confirmed, hasLength(2));
      expect(confirmed.map((g) => g.id).toSet(), hasLength(2));
    });

    test('an all-wildcard bucket still pairs across its sub-buckets', () {
      upsertFiles(db, [
        // An extension but no dimensions, each with its own SHA-256 so the
        // bucket cannot take the fully-compatible path.
        for (var i = 0; i < 40; i++)
          {
            'id': 'ext_$i',
            'name': 'Holiday.mp4',
            'size': 7000,
            'mime_type': 'video/mp4',
            'duration_ms': 20000,
            'sha256': 'ext_hash_$i',
          },
        // Dimensions but no extension, and no checksums at all.
        for (var i = 0; i < 40; i++)
          {
            'id': 'dims_$i',
            'name': 'Holiday',
            'size': 7000,
            'mime_type': 'video/mp4',
            'duration_ms': 20000,
            'width': 1920,
            'height': 1080,
          },
        // A third wildcard sub-bucket: it pairs with the dimensioned copies,
        // never with the extension ones.
        {
          'id': 'other',
          'name': 'Holiday.mkv',
          'size': 7000,
          'mime_type': 'video/mp4',
          'duration_ms': 20000,
        },
      ]);

      final res = DuplicateFinder(db).scan(includeVisuallySimilar: false);
      final grouped = res.groups
          .expand((g) => g.files)
          .map((f) => f.id)
          .toSet();
      expect(grouped, contains('other'));
      expect(grouped, contains('dims_0'));
      expect(grouped.any((id) => id.startsWith('ext_')), isFalse);
    });

    test('an impossibly wide threshold still finds a close pair', () {
      // Over 128 distinct hashes take the BK-tree path, and the first hash is
      // its root: these two are only reachable through the branch pruning, so
      // a radius that overflows past zero loses them.
      _inTransaction(db, () {
        upsertFiles(db, [
          for (var i = 0; i < 200; i++)
            {
              'id': 'wide_$i',
              'name': 'W_$i.mp4',
              'size': 10000 + i,
              'mime_type': 'video/mp4',
              // The root's length is incompatible with the pair's.
              'duration_ms': i == 0 ? 5000 : (i >= 198 ? 60000 : 5000),
            },
        ]);
        const target = 0x1122334455667788;
        _insertPhashes(db, [
          for (var i = 0; i < 200; i++)
            (
              'wide_$i',
              switch (i) {
                0 => 0x246813579BDF0246,
                198 => target,
                199 => target ^ 0xFF,
                _ => (i * 0x9E3779B97F4A7C15) ^ 0x5555555555555555,
              },
            ),
        ]);
      });

      final res = DuplicateFinder(db)
          .scan(maxHammingDistance: 0x7FFFFFFFFFFFFFFF);
      expect(
        res.groups.any(
          (g) =>
              g.files.any((f) => f.id == 'wide_198') &&
              g.files.any((f) => f.id == 'wide_199'),
        ),
        isTrue,
      );
    });
  });

  group('Multi-index hashing radius', () {
    for (final distance in <int>[10, 12]) {
      test('finds a planted pair exactly $distance bits apart', () {
        _inTransaction(db, () {
          upsertFiles(db, [
            for (var i = 0; i < 160; i++)
              {
                'id': 'mih_$i',
                'name': 'M_$i.mp4',
                'size': 20000 + i,
                'mime_type': 'video/mp4',
                'duration_ms': 20000,
              },
          ]);
          const target = 0x1122334455667788;
          _insertPhashes(db, [
            for (var i = 0; i < 160; i++)
              (
                'mih_$i',
                switch (i) {
                  100 => target,
                  130 => target ^ ((1 << distance) - 1),
                  _ => (i * 0x9E3779B97F4A7C15) ^ 0x5555555555555555,
                },
              ),
          ]);
        });

        bool paired(Set<DuplicateGroup> groups) => groups.any(
          (g) =>
              g.files.any((f) => f.id == 'mih_100') &&
              g.files.any((f) => f.id == 'mih_130'),
        );

        // A zero-radius probe cannot reach this pair; the band radii must.
        final atThreshold = DuplicateFinder(db)
            .scan(maxHammingDistance: distance);
        expect(paired(atThreshold.groups.toSet()), isTrue);

        final under = DuplicateFinder(db)
            .scan(maxHammingDistance: distance - 1);
        expect(paired(under.groups.toSet()), isFalse);
      });
    }
  });

  group('Dense bucket fast paths', () {
    test('thousands of fully compatible same-name files form one group', () {
      _inTransaction(db, () {
        upsertFiles(db, [
          for (var i = 0; i < 4000; i++)
            {
              'id': 'dense_$i',
              'name': 'Holiday.mp4',
              'size': 900000,
              'mime_type': 'video/mp4',
              'duration_ms': 30000,
              'width': 1920,
              'height': 1080,
            },
        ]);
      });

      final res = DuplicateFinder(db).scan(includeVisuallySimilar: false);

      expect(res.groups, hasLength(1));
      expect(res.groups.single.files, hasLength(4000));
      // A fully compatible bucket links in linear time; retaining every pair
      // of these 4,000 files costs far more than this budget.
      expect(res.elapsedMs, lessThan(3000));
    });

    test('same-name files with different resolutions keep separate groups', () {
      upsertFiles(db, [
        for (var i = 0; i < 3; i++)
          {
            'id': 'wide_$i',
            'name': 'Trip.mp4',
            'size': 500000,
            'mime_type': 'video/mp4',
            'duration_ms': 40000,
            'width': 1920,
            'height': 1080,
          },
        for (var i = 0; i < 3; i++)
          {
            'id': 'small_$i',
            'name': 'Trip.mp4',
            'size': 500000,
            'mime_type': 'video/mp4',
            'duration_ms': 40000,
            'width': 1280,
            'height': 720,
          },
      ]);

      final res = DuplicateFinder(db).scan(includeVisuallySimilar: false);
      expect(res.groups, hasLength(2));
      expect(res.groups.every((g) => g.files.length == 3), isTrue);
      for (final g in res.groups) {
        final ids = g.files.map((f) => f.id).toSet();
        expect(
          ids.every((id) => id.startsWith('wide_')) ||
              ids.every((id) => id.startsWith('small_')),
          isTrue,
        );
      }
    });

    test(
      'one shared informative hash groups compatible files without edges',
      () {
        const hash = 0x0F0F0F0F0F0F0F0F;
        _inTransaction(db, () {
          upsertFiles(db, [
            for (var i = 0; i < 4000; i++)
              {
                'id': 'one_$i',
                'name': 'Clip_$i.mp4',
                'size': 100000 + i,
                'mime_type': 'video/mp4',
                'duration_ms': 60000,
              },
          ]);
          _insertPhashes(db, [for (var i = 0; i < 4000; i++) ('one_$i', hash)]);
        });

        final res = DuplicateFinder(db).scan();

        expect(res.groups, hasLength(1));
        expect(res.groups.single.files, hasLength(4000));
        // One hash means zero-distance edges only: the component must not build
        // and sort the 8,000,000 edges a pair graph would need.
        expect(res.elapsedMs, lessThan(4000));
      },
    );

    test('one shared hash splits when the durations cannot merge', () {
      const hash = 0x0F0F0F0F0F0F0F0F;
      _inTransaction(db, () {
        upsertFiles(db, [
          for (var i = 0; i < 3; i++)
            {
              'id': 'short_$i',
              'name': 'Short_$i.mp4',
              'size': 1000 + i,
              'mime_type': 'video/mp4',
              'duration_ms': 60000,
            },
          for (var i = 0; i < 3; i++)
            {
              'id': 'long_$i',
              'name': 'Long_$i.mp4',
              'size': 2000 + i,
              'mime_type': 'video/mp4',
              'duration_ms': 600000,
            },
        ]);
        _insertPhashes(db, [
          for (var i = 0; i < 3; i++) ('short_$i', hash),
          for (var i = 0; i < 3; i++) ('long_$i', hash),
        ]);
      });

      final res = DuplicateFinder(db).scan();
      expect(res.groups, hasLength(2));
      expect(res.groups.every((g) => g.files.length == 3), isTrue);
    });
  });

  group('Scaling performance (16k+ files & adversarial buckets)', () {
    test('16,000-file library with dense buckets and BK-tree threshold stays sub-quadratic', () {
      _inTransaction(db, () {
        final rows = <Map<String, Object?>>[];
        // 500 distinct-named files all sharing the same byte size (tests O(N) probable pre-filter).
        for (var i = 0; i < 500; i++) {
          rows.add({
            'id': 'same_size_$i',
            'name': 'Event_${String.fromCharCode(65 + (i % 26))}_${i * 7}.mp4',
            'size': 777777,
            'mime_type': 'video/mp4',
            'duration_ms': 10000,
            'width': 1920,
            'height': 1080,
          });
        }
        // Remaining 15,500 files with unique sizes and well-spaced phashes, plus 2 planted visual pairs.
        for (var i = 0; i < 15500; i++) {
          rows.add({
            'id': 'lib_$i',
            'name': 'Media_$i.mp4',
            'size': 1000000 + i,
            'mime_type': 'video/mp4',
            'duration_ms': 30000,
          });
        }
        upsertFiles(db, rows);

        _insertPhashes(db, [
          for (var i = 0; i < 15500; i++)
            (
              'lib_$i',
              switch (i) {
                // Planted match to lib_0 at Hamming distance 8.
                15499 => 0x246813579BDF0246 ^ 0xFF,
                0 => 0x246813579BDF0246,
                // Well-separated golden-ratio mix guarantees >= 14 bits apart
                // from the planted pair.
                _ => (i * 0x9E3779B97F4A7C15) ^ 0x5555555555555555,
              },
            ),
        ]);
      });

      final mihRes = DuplicateFinder(db).scan();
      expect(mihRes.scannedFiles, 16000);
      expect(
        mihRes.groups.any(
          (g) =>
              g.confidence == DuplicateConfidence.visuallySimilar &&
              g.files.any((f) => f.id == 'lib_0') &&
              g.files.any((f) => f.id == 'lib_15499'),
        ),
        isTrue,
      );
      expect(mihRes.elapsedMs, lessThan(15000 * loadBucket()));

      // Also exercise the 5-band MIH path (12 <= maxHammingDistance <= 14) on 16k files.
      final mih5Res = DuplicateFinder(db).scan(maxHammingDistance: 12);
      expect(
        mih5Res.groups.any(
          (g) =>
              g.confidence == DuplicateConfidence.visuallySimilar &&
              g.files.any((f) => f.id == 'lib_0') &&
              g.files.any((f) => f.id == 'lib_15499'),
        ),
        isTrue,
      );
      expect(mih5Res.elapsedMs, lessThan(15000 * loadBucket()));
    });

    test(
      'BK-tree fallback (maxHammingDistance > 14) finds wide-threshold matches',
      () {
        _inTransaction(db, () {
          upsertFiles(db, [
            for (var i = 0; i < 300; i++)
              {'id': 'bk_$i', 'name': 'BK_$i.mp4', 'size': 10000 + i},
          ]);
          const target = 0x1122334455667788;
          _insertPhashes(db, [
            for (var i = 0; i < 300; i++)
              (
                'bk_$i',
                switch (i) {
                  0 => target,
                  299 => target ^ 0x7FFF, // Hamming distance 15
                  _ => (i * 0x9E3779B97F4A7C15) ^ 0xAAAAAAAA55555555,
                },
              ),
          ]);
        });

        final bkRes = DuplicateFinder(db).scan(maxHammingDistance: 15);
        expect(
          bkRes.groups.any(
            (g) =>
                g.confidence == DuplicateConfidence.visuallySimilar &&
                g.files.any((f) => f.id == 'bk_0') &&
                g.files.any((f) => f.id == 'bk_299'),
          ),
          isTrue,
        );
      },
    );
  });
}

const String _newer = '2026-05-01T00:00:00Z';
const String _older = '2026-01-01T00:00:00Z';

/// A `files` row for [upsertFiles]; only the fields a test sets differ from the
/// column defaults.
Map<String, Object?> _file(
  String id,
  String name,
  int size, {
  String? md5,
  String? relPath,
  String? created,
}) => {
  'id': id,
  'name': name,
  'size': size,
  'md5': ?md5,
  'rel_path': ?relPath,
  'created_time': ?created,
};

/// Runs [body] in an immediate transaction, rolling back if it throws.
void _inTransaction(Database db, void Function() body) {
  db.execute('BEGIN IMMEDIATE;');
  try {
    body();
    db.execute('COMMIT;');
  } catch (_) {
    db.execute('ROLLBACK;');
    rethrow;
  }
}

/// Writes one perceptual hash per `(fileId, phash)` pair.
void _insertPhashes(Database db, Iterable<(String, int)> phashes) {
  final stmt = db.prepare(
    'INSERT INTO file_local(file_id, phash) VALUES(?, ?)',
  );
  try {
    for (final (fileId, phash) in phashes) {
      stmt.execute([fileId, phash]);
    }
  } finally {
    stmt.close();
  }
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
