import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../tasks/fakes.dart';
import 'fake_drive.dart';

const _folderMime = 'application/vnd.google-apps.folder';

class _NoopGate extends DriveRateGate {
  @override
  Future<void> acquire({bool write = false}) async {}
}

void main() {
  group('smart freeName numbering', () {
    test('increments cleanly before extension and skips existing copies', () {
      final taken = <String>{'report.pdf', 'report (2).pdf', 'report (3).pdf'};
      expect(
        freeName('report.pdf', (c) => taken.contains(c.toLowerCase())),
        'report (4).pdf',
      );
      expect(
        freeName('report (2).pdf', (c) => taken.contains(c.toLowerCase())),
        'report (4).pdf',
      );
      expect(
        freeName('notes.txt', (c) => taken.contains(c.toLowerCase())),
        'notes.txt',
      );
    });
  });

  group('atomicWriteBytes', () {
    test(
      'writes via temp file + flush + rename without leaving tmp files',
      () async {
        final dir = Directory.systemTemp.createTempSync('atomic_write_test');
        addTearDown(() => dir.deleteSync(recursive: true));

        final target = p.join(dir.path, 'data.bin');
        File(target).writeAsBytesSync(<int>[1, 2, 3]);

        await atomicWriteBytes(target, <int>[10, 20, 30, 40]);

        expect(File(target).readAsBytesSync(), <int>[10, 20, 30, 40]);
        final leftovers = dir
            .listSync()
            .where((e) => p.basename(e.path).endsWith('.tmp'))
            .toList();
        expect(leftovers, isEmpty);
      },
    );
  });

  group('FileOperationsService conflict engine', () {
    late Directory tmp;
    late FakeDrive drive;
    late DriveApiClient api;
    late Database db;
    late OperationJournal journal;
    late TaskCentre centre;
    late FileOperationsService svc;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('conflict_fops_');
      drive = FakeDrive()
        ..items['dest'] = FakeItem(name: 'Projects', mimeType: _folderMime)
        ..items['src'] = FakeItem(name: 'Inbox', mimeType: _folderMime);

      api = DriveApiClient(
        tokens: drive.tokens(tmp),
        gate: _NoopGate(),
        client: drive.client,
      );
      db = openLibraryDatabase(p.join(tmp.path, 'lib.db'));
      ensureLibrarySchema(db);
      upsertMeta(db, {'root_id': 'root'});
      upsertFolders(db, [
        {
          'id': 'dest',
          'name': 'Projects',
          'parent_id': 'root',
          'rel_path': 'Projects',
          'in_my_drive': 1,
        },
        {
          'id': 'src',
          'name': 'Inbox',
          'parent_id': 'root',
          'rel_path': 'Inbox',
          'in_my_drive': 1,
        },
      ]);
      journal = OperationJournal(db);
      final runner = FileOpRunner();
      centre = TaskCentre(runners: [runner]);
      svc = FileOperationsService(
        db: db,
        journal: journal,
        drive: api,
        tasks: centre,
        runner: runner,
        onIndexChanged: () {},
        kickSync: () async => true,
      );
    });

    tearDown(() {
      svc.dispose();
      centre.dispose();
      api.close();
      db.close();
      tmp.deleteSync(recursive: true);
    });

    void addFile(
      String id,
      String name,
      String parentId, {
      int size = 100,
      String modifiedTime = '2026-01-01T00:00:00Z',
      String md5 = 'abc',
      int width = 0,
      int height = 0,
      int durationMs = 0,
      String mimeType = 'application/octet-stream',
    }) {
      drive.items[id] = FakeItem(
        name: name,
        mimeType: mimeType,
        parents: [parentId],
      );
      db.execute(
        'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, '
        'trashed, size, modified_time, md5, width, height, duration_ms, mime_type) '
        'VALUES (?, ?, ?, ?, 1, 0, ?, ?, ?, ?, ?, ?, ?)',
        [
          id,
          name,
          parentId,
          name,
          size,
          modifiedTime,
          md5,
          width,
          height,
          durationMs,
          mimeType,
        ],
      );
    }

    void addFolder(String id, String name, String parentId) {
      drive.items[id] = FakeItem(
        name: name,
        mimeType: _folderMime,
        parents: [parentId],
      );
      db.execute(
        'INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) '
        'VALUES (?, ?, ?, ?, 1, 0)',
        [id, name, parentId, name],
      );
    }

    test(
      'populates rich NameConflict metadata & exact-duplicate detection',
      () async {
        addFile(
          'ext1',
          'Clip.mp4',
          'dest',
          size: 2048,
          modifiedTime: '2026-01-01T10:00:00Z',
          md5: 'deadbeef',
          width: 1920,
          height: 1080,
          durationMs: 12000,
          mimeType: 'video/mp4',
        );
        addFile(
          'inc1',
          'clip.mp4',
          'src',
          size: 2048,
          modifiedTime: '2026-01-02T10:00:00Z',
          md5: 'deadbeef',
          width: 1920,
          height: 1080,
          durationMs: 12000,
          mimeType: 'video/mp4',
        );

        NameConflict? captured;
        await svc.moveBatch(
          ['inc1'],
          'dest',
          remainingQuotaBytes: 500000,
          onConflict: (c) async {
            captured = c;
            return const ConflictResolution(action: ConflictAction.skip);
          },
        );

        expect(captured, isNotNull);
        expect(captured!.name, 'clip.mp4');
        expect(captured!.existingName, 'Clip.mp4');
        expect(captured!.isCaseOnlyCollision, isTrue);
        expect(captured!.isIdentical, isTrue);
        expect(captured!.incomingSize, 2048);
        expect(captured!.existingSize, 2048);
        expect(captured!.incomingWidth, 1920);
        expect(captured!.existingHeight, 1080);
        expect(captured!.incomingDurationMs, 12000);
        expect(captured!.destPathBreadcrumb, ['My Drive', 'Projects']);
        expect(captured!.remainingQuotaBytes, 500000);
      },
    );

    test('separates file and folder applyToAll so file replace never wipes a folder', () async {
      addFile('ef1', 'a.txt', 'dest');
      addFile('if1', 'a.txt', 'src');
      addFolder('ed1', 'Sub', 'dest');
      addFile('ed1_child', 'important.txt', 'ed1');
      addFolder('id1', 'Sub', 'src');
      addFile('ef2', 'b.txt', 'dest');
      addFile('if2', 'b.txt', 'src');

      final asked = <String>[];
      final r = await svc.moveBatch(
        ['if1', 'id1', 'if2'],
        'dest',
        onConflict: (c) async {
          asked.add('${c.name}:${c.isDirectory}');
          if (!c.isDirectory) {
            return const ConflictResolution(
              action: ConflictAction.replace,
              applyToAll: true,
            );
          }
          return const ConflictResolution(action: ConflictAction.skip);
        },
      );
      expect(await r.settled, isTrue);

      // Asked once for file a.txt (applied to b.txt), and STILL asked for folder Sub!
      expect(asked, ['a.txt:false', 'Sub:true']);
      expect(drive.items['ed1']!.trashed, isFalse);
      expect(drive.items['ef1']!.trashed, isTrue);
      expect(drive.items['ef2']!.trashed, isTrue);
    });

    test('recursive folder merge combines unique files and resolves clashes inside', () async {
      addFolder('dest_f', 'Album', 'dest');
      addFile('dest_unique', 'old.jpg', 'dest_f');
      addFile('dest_clash', 'cover.jpg', 'dest_f');
      addFolder('dest_sub', 'Raw', 'dest_f');
      addFile('dest_sub_file', 'raw1.dng', 'dest_sub');

      addFolder('src_f', 'Album', 'src');
      addFile('src_unique', 'new.jpg', 'src_f');
      addFile('src_clash', 'cover.jpg', 'src_f', size: 200);
      addFolder('src_sub', 'Raw', 'src_f');
      addFile('src_sub_file', 'raw2.dng', 'src_sub');

      final r = await svc.moveBatch(
        ['src_f'],
        'dest',
        onConflict: (c) async {
          if (c.isDirectory) {
            return const ConflictResolution(action: ConflictAction.merge);
          }
          expect(c.name, 'cover.jpg');
          return const ConflictResolution(action: ConflictAction.keepBoth);
        },
      );
      expect(await r.settled, isTrue);

      expect(drive.items['src_unique']!.parents, ['dest_f']);
      expect(drive.items['src_sub_file']!.parents, ['dest_sub']);
      expect(drive.items['src_clash']!.parents, ['dest_f']);
      expect(drive.items['src_clash']!.name, 'cover (2).jpg');
      // Empty source folder and subfolder are trashed after merge.
      expect(drive.items['src_f']!.trashed, isTrue);
      expect(drive.items['src_sub']!.trashed, isTrue);
    });

    test('merge keeps the source folder when a child cannot move', () async {
      addFolder('dest_f', 'Album', 'dest');
      addFolder('src_f', 'Album', 'src');
      addFile('stuck', 'stuck.jpg', 'src_f');
      addFile('free', 'free.jpg', 'src_f');
      drive.failNext(403, reason: 'insufficientFilePermissions');

      final r = await svc.moveBatch(
        ['src_f'],
        'dest',
        onConflict: (_) async =>
            const ConflictResolution(action: ConflictAction.merge),
      );
      expect(await r.settled, isFalse);

      expect(drive.items['stuck']!.parents, ['src_f']);
      expect(drive.items['free']!.parents, ['dest_f']);
      expect(drive.items['src_f']!.trashed, isFalse);
      expect(
        db
            .select("SELECT trashed FROM folders WHERE id = 'src_f'")
            .single['trashed'],
        0,
      );
    });

    test('merge keeps a source folder holding an unindexed file', () async {
      addFolder('dest_f', 'Album', 'dest');
      addFolder('src_f', 'Album', 'src');
      addFile('known', 'known.jpg', 'src_f');
      drive.items['unsynced'] = FakeItem(name: 'new.jpg', parents: ['src_f']);

      final r = await svc.moveBatch(
        ['src_f'],
        'dest',
        onConflict: (_) async =>
            const ConflictResolution(action: ConflictAction.merge),
      );
      await r.settled;

      expect(drive.items['known']!.parents, ['dest_f']);
      expect(drive.items['src_f']!.trashed, isFalse);
    });

    test('inline rename uses customName', () async {
      addFile('ef', 'doc.pdf', 'dest');
      addFile('if1', 'doc.pdf', 'src');

      final r = await svc.moveBatch(
        ['if1'],
        'dest',
        onConflict: (c) async => const ConflictResolution(
          action: ConflictAction.rename,
          customName: 'doc-final.pdf',
        ),
      );
      expect(await r.settled, isTrue);
      expect(drive.items['if1']!.name, 'doc-final.pdf');
      expect(drive.items['if1']!.parents, ['dest']);
    });

    test('nonBlocking commits non-conflicting moves before conflict prompt resolves', () async {
      addFile('ef', 'clash.txt', 'dest');
      addFile('if_clash', 'clash.txt', 'src');
      addFile('if_free', 'free.txt', 'src');

      final gate = Completer<ConflictResolution?>();
      final moveFuture = svc.moveBatch(
        ['if_clash', 'if_free'],
        'dest',
        onConflict: (_) => gate.future,
      );

      await pumpEventQueue();
      // Non-conflicting file is already moved in the index before conflict resolves!
      final freeRow = db
          .select("SELECT parent_id FROM files WHERE id = 'if_free'")
          .single;
      expect(freeRow['parent_id'], 'dest');

      gate.complete(const ConflictResolution(action: ConflictAction.stop));
      final res = await moveFuture;
      expect(res.applied, 1);
      expect(res.skipped, 1);
      expect(res.batchId, isNotNull);
      expect(await res.settled, isTrue);
    });

    test(
      'nonBlocking copy counts the conflict it skipped after the first batch',
      () async {
        addFile('ef', 'clash.txt', 'dest');
        addFile('if_clash', 'clash.txt', 'src');
        addFile('if_free', 'free.txt', 'src');

        final res = await svc.copyBatch(
          ['if_clash', 'if_free'],
          destFolderId: 'dest',
          onConflict: (_) async =>
              const ConflictResolution(action: ConflictAction.skip),
        );

        expect(res.applied, 1);
        expect(res.skipped, 1);
        expect(res.batchId, isNotNull);
        expect(res.newIds, hasLength(1));
        expect(await res.settled, isTrue);
      },
    );

    test(
      'bulk rules keepNewer, keepLarger, skipIdentical via onBatchConflict',
      () async {
        addFile('e_old', 'newer.txt', 'dest', size: 50, md5: 'm1');
        addFile(
          'i_new',
          'newer.txt',
          'src',
          size: 50,
          modifiedTime: '2026-01-05T00:00:00Z',
          md5: 'm2',
        );
        addFile('e_same', 'same.txt', 'dest', md5: 'same_hash');
        addFile('i_same', 'same.txt', 'src', md5: 'same_hash');

        final r = await svc.moveBatch(
          ['i_new', 'i_same'],
          'dest',
          onBatchConflict: (conflicts) async => ConflictBatchResolution(
            perConflict: {
              for (final c in conflicts)
                if (c.isIdentical)
                  c.id: const ConflictResolution(action: ConflictAction.skip),
            },
            bulkRule: ConflictBulkRule.keepNewer,
          ),
        );
        expect(await r.settled, isTrue);
        expect(drive.items['e_old']!.trashed, isTrue);
        expect(drive.items['i_new']!.parents, ['dest']);
        expect(drive.items['i_same']!.parents, ['src']);
      },
    );
  });

  group('UploadService conflict engine', () {
    late Directory dir;
    late Database db;
    late FakeRunner runner;
    late TaskCentre tasks;
    late UploadService svc;
    late List<String> trashed;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('up_conflict_');
      db = sqlite3.openInMemory();
      runLibraryMigrations(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'ROOT')");
      db.execute('''
        INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
          ('F1', 'Work', 'ROOT', 'Work', 1, 0),
          ('F_SUB', 'Photos', 'F1', 'Work/Photos', 1, 0)
      ''');
      runner = FakeRunner(TransferRunner.uploadKind);
      tasks = TaskCentre(
        runners: [runner, FakeRunner(TransferRunner.kindName)],
      );
      trashed = [];
      final settings = RcloneBackendSettings.defaults(homeDir: dir.path)
          .copyWith(downloadsDir: dir.path);
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (id) async => trashed.add(id),
        kickSync: () async => true,
      );
    });

    tearDown(() {
      svc.dispose();
      tasks.dispose();
      db.close();
      dir.deleteSync(recursive: true);
    });

    String localFile(String rel, List<int> bytes) {
      final path = p.join(dir.path, 'src', rel);
      File(path)
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      return path;
    }

    test(
      'detects exact duplicate via off-isolate MD5 and detects partial resume',
      () async {
        final payload = <int>[1, 2, 3, 4, 5, 6, 7, 8];
        const expectedMd5 = '0ee0646c1c77d8131cc8f4ee65c7673b';
        db.execute(
          'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size, md5) '
          'VALUES (?, ?, ?, ?, 1, 0, ?, ?)',
          [
            'E_DUP',
            'dup.bin',
            'F1',
            'Work/dup.bin',
            payload.length,
            expectedMd5,
          ],
        );
        final src = localFile('dup.bin', payload);

        // Seed an interrupted partial upload task for the same file.
        final paused = tasks.enqueue(
          TransferRunner.uploadKind,
          key: 'upload:F1/dup.bin',
          cls: TaskClass.transfer,
          args: {'destFolderId': 'F1', 'src': src, 'name': 'dup.bin'},
        );
        paused.state = TaskState.paused;

        UploadConflict? captured;
        final out = await svc.planBatch(
          [src],
          'F1',
          remainingQuotaBytes: 1024,
          resolver: (c) async {
            captured = c;
            return const UploadConflictResolution(
              action: UploadConflictAction.resume,
            );
          },
        );

        expect(captured, isNotNull);
        expect(captured!.isIdentical, isTrue);
        expect(captured!.canResumePartial, isTrue);
        expect(captured!.remainingQuotaBytes, 1024);
        expect(captured!.destPathBreadcrumb, ['My Drive', 'Work']);
        expect(trashed, isEmpty);
        expect(out.single.args['resumeUpload'], isTrue);
      },
    );

    test('nonBlocking enqueues non-conflicting uploads immediately before resolver completes', () async {
      db.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size) "
        "VALUES ('E1', 'clash.txt', 'F1', 'Work/clash.txt', 1, 0, 10)",
      );
      final clashPath = localFile('clash.txt', [1, 2, 3]);
      final freePath = localFile('free.txt', [4, 5, 6]);

      final enqueuedEarly = <TaskRecord>[];
      final gate = Completer<UploadConflictResolution?>();

      final planFuture = svc.planBatch(
        [clashPath, freePath],
        'F1',
        onNonConflictingEnqueued: enqueuedEarly.addAll,
        resolver: (_) => gate.future,
      );

      await pumpEventQueue();
      expect(enqueuedEarly.map((t) => t.args['name']), ['free.txt']);
      expect(tasks.live.map((t) => t.args['name']), ['free.txt']);

      gate.complete(
        const UploadConflictResolution(action: UploadConflictAction.stop),
      );
      final out = await planFuture;
      expect(out.map((t) => t.args['name']), ['free.txt']);
    });

    test('recursive folder merge upload resolves inner clashes and uploads unique files', () async {
      db.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size) "
        "VALUES ('E_PIC', 'a.jpg', 'F_SUB', 'Work/Photos/a.jpg', 1, 0, 10)",
      );
      localFile('Photos/a.jpg', [1, 2, 3]);
      localFile('Photos/b.jpg', [4, 5, 6]);
      final folderPath = p.join(dir.path, 'src', 'Photos');

      final out = await svc.planBatch(
        [folderPath],
        'F1',
        resolver: (c) async {
          if (c.isDirectory) {
            return const UploadConflictResolution(
              action: UploadConflictAction.merge,
            );
          }
          expect(c.name, 'a.jpg');
          return const UploadConflictResolution(
            action: UploadConflictAction.replace,
          );
        },
      );

      expect(trashed, ['E_PIC']);
      expect(out.map((t) => (t.args['destFolderId'], t.args['name'])).toSet(), {
        ('F_SUB', 'a.jpg'),
        ('F_SUB', 'b.jpg'),
      });
    });

    Future<UploadConflictResolution?> mergeFolders(UploadConflict c) async {
      expect(c.isDirectory, isTrue, reason: c.name);
      return const UploadConflictResolution(action: UploadConflictAction.merge);
    }

    test(
      'folder merge never follows a link out of the dropped folder',
      () async {
        db.execute(
          'INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) '
          "VALUES ('F_EXT', 'ext', 'F_SUB', 'Work/Photos/ext', 1, 0)",
        );
        final kept = localFile('Photos/b.jpg', [4, 5, 6]);
        final outside = Directory(p.join(dir.path, 'outside'))..createSync();
        final secret = File(p.join(outside.path, 'secret.txt'))
          ..writeAsBytesSync([1]);
        final folderPath = p.join(dir.path, 'src', 'Photos');
        // Drive has a folder named like the first link, so a followed link
        // would be merged file by file.
        Link(p.join(folderPath, 'ext')).createSync(outside.path);
        Link(p.join(folderPath, 'secret.lnk')).createSync(secret.path);
        final alias = Link(p.join(dir.path, 'src', 'Alias'))
          ..createSync(outside.path);

        final out = await svc.planBatch(
          [folderPath, alias.path],
          'F1',
          resolver: mergeFolders,
          moveSources: true,
        );

        expect(out.map((t) => t.args['src']), [kept]);
      },
    );

    test('folder merge does not walk a link back to an ancestor', () async {
      db.execute('''
        INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
          ('F_L1', 'loop', 'F_SUB', 'Work/Photos/loop', 1, 0),
          ('F_L2', 'loop', 'F_L1', 'Work/Photos/loop/loop', 1, 0)
      ''');
      final kept = localFile('Photos/b.jpg', [4, 5, 6]);
      final folderPath = p.join(dir.path, 'src', 'Photos');
      Link(p.join(folderPath, 'loop')).createSync(folderPath);

      final out = await svc
          .planBatch([folderPath], 'F1', resolver: mergeFolders)
          .timeout(const Duration(seconds: 10));

      expect(out.map((t) => t.args['src']), [kept]);
    });

    test('batchResolver applies keepLarger bulk rule', () async {
      db.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size) "
        "VALUES ('E_BIG', 'big.bin', 'F1', 'Work/big.bin', 1, 0, 1000),"
        "('E_SMALL', 'small.bin', 'F1', 'Work/small.bin', 1, 0, 5)",
      );
      final smallerIncoming = localFile('big.bin', [1, 2]);
      final largerIncoming = localFile('small.bin', List.filled(20, 7));

      final out = await svc.planBatch(
        [smallerIncoming, largerIncoming],
        'F1',
        batchResolver: (_) async => const UploadConflictBatchResolution(
          bulkRule: ConflictBulkRule.keepLarger,
        ),
      );

      expect(trashed, ['E_SMALL']);
      expect(out.map((t) => t.args['name']), ['small.bin']);
    });
  });
}
