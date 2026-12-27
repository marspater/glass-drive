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

const aTxtTwo = 'a (2).txt';
const aTxt = 'a.txt';
const bTxt = 'b.txt';
const cTxt = 'c.txt';
const xTxt = 'x.txt';
const zTxt = 'z.txt';
const otherTxt = 'other.txt';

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
      addFile('ef1', aTxt, 'dest');
      addFile('if1', aTxt, 'src');
      addFolder('ed1', 'Sub', 'dest');
      addFile('ed1_child', 'important.txt', 'ed1');
      addFolder('id1', 'Sub', 'src');
      addFile('ef2', bTxt, 'dest');
      addFile('if2', bTxt, 'src');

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
      expect((r.applied, r.skipped), (1, 0), reason: 'one selected folder');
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

    test('merging an empty folder counts as one applied item', () async {
      addFolder('dest_f', 'Album', 'dest');
      addFolder('src_f', 'Album', 'src');
      final r = await svc.move(
        ['src_f'],
        'dest',
        onConflict: (_) async =>
            const ConflictResolution(action: ConflictAction.merge),
      );
      expect(await r.settled, isTrue);
      expect((r.applied, r.skipped), (1, 0));
      expect(drive.items['src_f']!.trashed, isTrue);
    });

    group('the index changes while the conflict prompt is open', () {
      /// Moves 'inc' (and a copy of it) onto 'rival', running [meanwhile]
      /// before the first answer.
      Future<List<String>> run(
        ConflictAction action,
        void Function() meanwhile, {
        required bool copy,
        bool nonBlocking = false,
      }) async {
        addFolder('other', 'Other', 'root');
        addFile('rival', aTxt, 'dest');
        addFile('inc', aTxt, 'src');
        final asked = <String>[];
        Future<ConflictResolution> answer(NameConflict c) async {
          if (asked.isEmpty) meanwhile();
          asked.add(c.existingId);
          return ConflictResolution(action: action);
        }

        final r = copy
            ? await svc.copyBatch(
                ['inc'],
                destFolderId: 'dest',
                onConflict: answer,
                nonBlocking: nonBlocking,
              )
            : await svc.moveBatch(
                ['inc'],
                'dest',
                onConflict: answer,
                nonBlocking: nonBlocking,
              );
        expect(await r.settled, isTrue);
        expect((r.applied, r.skipped), (1, 0));
        return asked;
      }

      void change(String id, String column, Object value) =>
          db.execute('UPDATE files SET $column = ? WHERE id = ?', [value, id]);

      List<String> namesInDest() => [
        for (final r in db.select(
          "SELECT name FROM files WHERE parent_id = 'dest' AND trashed = 0 "
          'ORDER BY name',
        ))
          r['name'] as String,
      ];

      for (final (copy, nonBlocking) in [
        (false, false),
        (false, true),
        (true, false),
        (true, true),
      ]) {
        final how =
            '${copy ? 'copy' : 'move'}, ${nonBlocking ? 'non' : ''}blocking';

        test('a rival moved away is not trashed ($how)', () async {
          final asked = await run(
            ConflictAction.replace,
            () => change('rival', 'parent_id', 'other'),
            copy: copy,
            nonBlocking: nonBlocking,
          );
          expect(asked, ['rival']);
          expect(drive.items['rival']!.trashed, isFalse);
          expect(namesInDest(), [aTxt]);
        });

        test(
          'a name taken by another item is asked about again ($how)',
          () async {
            final asked = await run(
              ConflictAction.replace,
              () {
                change('rival', 'name', 'old.txt');
                addFile('new', aTxt, 'dest');
              },
              copy: copy,
              nonBlocking: nonBlocking,
            );
            expect(asked, ['rival', 'new']);
            expect(drive.items['rival']!.trashed, isFalse);
            expect(drive.items['new']!.trashed, isTrue);
            expect(namesInDest(), [aTxt, 'old.txt']);
          },
        );

        test('a Keep Both name taken meanwhile is not reused ($how)', () async {
          await run(
            ConflictAction.keepBoth,
            () => addFile('new', aTxtTwo, 'dest'),
            copy: copy,
            nonBlocking: nonBlocking,
          );
          expect(namesInDest(), [aTxtTwo, 'a (3).txt', aTxt]);
        });
      }

      test(
        'a moved item renamed meanwhile is planned under its new name',
        () async {
          final asked = await run(ConflictAction.replace, () {
            change('inc', 'name', bTxt);
            addFile('new', bTxt, 'dest');
          }, copy: false);
          expect(asked, ['rival', 'new']);
          expect(drive.items['rival']!.trashed, isFalse);
        },
      );

      for (final (copy, nonBlocking) in [
        (false, false),
        (false, true),
        (true, false),
        (true, true),
      ]) {
        test('an item that reached the destination is not its own rival '
            '(${copy ? 'copy' : 'move'}, '
            '${nonBlocking ? 'non' : ''}blocking)', () async {
          addFile('r1', aTxt, 'dest');
          addFile('r2', bTxt, 'dest');
          addFile('i1', aTxt, 'src');
          addFile('i2', bTxt, 'src');
          final asked = <String>[];
          Future<ConflictResolution> answer(NameConflict c) async {
            if (asked.isEmpty) {
              change('r1', 'name', 'old1.txt');
              change('i1', 'parent_id', 'dest');
              drive.items['i1']!.parents = ['dest'];
              change('r2', 'name', 'old2.txt');
              addFile('n2', bTxt, 'dest');
            }
            asked.add('${c.incomingId}->${c.existingId}');
            return const ConflictResolution(
              action: ConflictAction.replace,
              applyToAll: true,
            );
          }

          final r = copy
              ? await svc.copyBatch(
                  ['i1', 'i2'],
                  destFolderId: 'dest',
                  onConflict: answer,
                  nonBlocking: nonBlocking,
                )
              : await svc.moveBatch(
                  ['i1', 'i2'],
                  'dest',
                  onConflict: answer,
                  nonBlocking: nonBlocking,
                );
          expect(await r.settled, isTrue);
          expect(asked, isNot(contains('i1->i1')));
          expect(drive.items['i1']!.trashed, isFalse);
          expect(drive.items['n2']!.trashed, isTrue);
          if (copy) {
            expect(namesInDest(), contains('Copy of a.txt'));
            expect((r.applied, r.skipped), (2, 0));
          } else {
            expect((r.applied, r.skipped), (1, 1));
          }
        });
      }

      for (final merged in [false, true]) {
        test('a reviewed Rename taken meanwhile is asked for again'
            '${merged ? ' (merged folder)' : ''}', () async {
          var folder = 'dest';
          var from = 'src';
          if (merged) {
            addFolder('dest_f', 'Album', 'dest');
            addFolder('src_f', 'Album', 'src');
            (folder, from) = ('dest_f', 'src_f');
          }
          addFile('rival', aTxt, folder);
          addFile('inc', aTxt, from);
          // Its rival arrives during the review, so it is asked about after
          // the Rename is planned: only then is a merged folder's name claimed.
          if (merged) addFile('late', zTxt, from);
          final reviews = <List<String>>[];
          String renameTo() => reviews.length == 1 ? 'new.txt' : otherTxt;
          ConflictResolution decide(NameConflict c) => c.isDirectory
              ? const ConflictResolution(action: ConflictAction.merge)
              : ConflictResolution(
                  action: ConflictAction.rename,
                  customName: renameTo(),
                );
          ConflictResolution answer(NameConflict c) => c.name == zTxt
              ? const ConflictResolution(action: ConflictAction.skip)
              : decide(c);
          Iterable<NameConflict> flat(Iterable<NameConflict> all) => [
            for (final c in all) ...[c, ...flat(c.children)],
          ];
          final r = await svc.moveBatch(
            [merged ? 'src_f' : 'inc'],
            'dest',
            onBatchConflict: (conflicts) async {
              if (merged && reviews.isEmpty) {
                addFile('late_rival', zTxt, folder);
              } else if (reviews.length == (merged ? 1 : 0)) {
                addFile('claim', 'new.txt', folder);
              }
              reviews.add([for (final c in flat(conflicts)) c.existingId]);
              return ConflictBatchResolution(
                perConflict: {for (final c in flat(conflicts)) c.id: answer(c)},
              );
            },
          );
          expect(await r.settled, isTrue);
          expect(reviews.length, merged ? 3 : 2);
          expect(reviews.last, ['rival']);
          expect(drive.items['inc']!.name, otherTxt);
        });
      }

      test(
        'two arrivals renamed into one name meanwhile are replanned',
        () async {
          addFolder('other', 'Other', 'root');
          addFile('rival', cTxt, 'dest');
          addFile('i1', aTxt, 'src');
          addFile('i2', bTxt, 'other');
          addFile('i3', cTxt, 'src');
          final asked = <String>[];
          final r = await svc.moveBatch(
            ['i1', 'i2', 'i3'],
            'dest',
            nonBlocking: false,
            onConflict: (c) async {
              if (asked.isEmpty) change('i2', 'name', aTxt);
              asked.add('${c.incomingId}->${c.existingId}');
              return const ConflictResolution(action: ConflictAction.keepBoth);
            },
          );
          expect(await r.settled, isTrue);
          expect(asked, ['i3->rival', 'i2->i1']);
          expect(namesInDest(), [aTxtTwo, aTxt, 'c (2).txt', cTxt]);
        },
      );

      test(
        'a typed name another arrival took meanwhile is asked again',
        () async {
          addFolder('other', 'Other', 'root');
          addFile('rival', aTxt, 'dest');
          addFile('i1', bTxt, 'other');
          addFile('i2', aTxt, 'src');
          var asked = 0;
          final r = await svc.moveBatch(
            ['i1', 'i2'],
            'dest',
            nonBlocking: false,
            onConflict: (_) async {
              if (asked++ == 0) change('i1', 'name', xTxt);
              return ConflictResolution(
                action: ConflictAction.rename,
                customName: asked == 1 ? xTxt : 'y.txt',
              );
            },
          );
          expect(await r.settled, isTrue);
          expect(asked, 2);
          expect(namesInDest(), [aTxt, xTxt, 'y.txt']);
        },
      );

      test('an arrival renamed out of a Replace is not trashed', () async {
        addFolder('other', 'Other', 'root');
        addFile('rival', cTxt, 'dest');
        addFile('i1', aTxt, 'src');
        addFile('i2', aTxt, 'other');
        addFile('i3', cTxt, 'src');
        final r = await svc.moveBatch(
          ['i1', 'i2', 'i3'],
          'dest',
          nonBlocking: false,
          onConflict: (c) async {
            if (c.existingId == 'rival') change('i2', 'name', bTxt);
            return const ConflictResolution(action: ConflictAction.replace);
          },
        );
        expect(await r.settled, isTrue);
        expect(drive.items['i1']!.trashed, isFalse);
        expect(namesInDest(), [aTxt, bTxt, cTxt]);
      });

      test('a copied source can also be the file replaced', () async {
        addFile('x', aTxt, 'dest');
        addFile('y', aTxt, 'src');
        final r = await svc.copyBatch(
          ['x', 'y'],
          destFolderId: 'dest',
          nonBlocking: false,
          onConflict: (_) async =>
              const ConflictResolution(action: ConflictAction.replace),
        );
        expect(await r.settled, isTrue);
        expect(drive.items['x']!.trashed, isTrue);
        expect(namesInDest(), ['Copy of a.txt', aTxt]);
      });

      test(
        'a source that reached dest can be replaced by a later copy',
        () async {
          addFolder('other', 'Other', 'root');
          addFile('r1', aTxt, 'dest');
          addFile('i1', aTxt, 'src');
          addFile('i2', aTxt, 'other');
          var asked = 0;
          final r = await svc.copyBatch(
            ['i1', 'i2'],
            destFolderId: 'dest',
            onConflict: (_) async {
              if (asked++ == 0) {
                change('r1', 'name', 'old1.txt');
                change('i1', 'parent_id', 'dest');
                drive.items['i1']!.parents = ['dest'];
              }
              return const ConflictResolution(action: ConflictAction.replace);
            },
          );
          expect(await r.settled, isTrue);
          expect(r.applied, 2);
        },
      );

      test('a Replace of an earlier arrival is not a collision', () async {
        addFolder('other', 'Other', 'root');
        addFile('i1', aTxt, 'src');
        addFile('i2', aTxt, 'other');
        final r = await svc.moveBatch(
          ['i1', 'i2'],
          'dest',
          nonBlocking: false,
          onConflict: (_) async =>
              const ConflictResolution(action: ConflictAction.replace),
        );
        expect(await r.settled, isTrue);
        expect(drive.items['i1']!.trashed, isTrue);
        expect(drive.items['i2']!.parents, ['dest']);
      });

      for (final nonBlocking in [false, true]) {
        test('copy ids follow the order of the sources '
            '(${nonBlocking ? 'non' : ''}blocking)', () async {
          addFile('r', cTxt, 'dest');
          addFile('i1', aTxt, 'src');
          addFile('i2', bTxt, 'dest');
          addFile('i3', cTxt, 'src');
          addFile('i4', 'd.txt', 'src');
          final r = await svc.copyBatch(
            ['i1', 'i2', 'i3', 'i4'],
            destFolderId: 'dest',
            nonBlocking: nonBlocking,
            onConflict: (_) async =>
                const ConflictResolution(action: ConflictAction.keepBoth),
          );
          expect(await r.settled, isTrue);
          expect(
            [
              for (final id in r.newIds)
                db.select('SELECT name FROM files WHERE id = ?', [
                  id,
                ]).single['name'],
            ],
            [aTxt, 'Copy of b.txt', 'c (2).txt', 'd.txt'],
          );
        });
      }

      test('a copy source that is also the rival is not trashed', () async {
        addFolder('other', 'Other', 'root');
        addFile('s', aTxt, 'dest');
        addFile('t', aTxt, 'src');
        final r = await svc.copyBatch(
          ['s', 't'],
          destFolderId: 'dest',
          nonBlocking: false,
          onConflict: (_) async {
            change('s', 'parent_id', 'other');
            return const ConflictResolution(action: ConflictAction.replace);
          },
        );
        expect(await r.settled, isTrue);
        expect(drive.items['s']!.trashed, isFalse);
      });

      test('the batch review asks again about a new rival only', () async {
        addFolder('other', 'Other', 'root');
        addFile('rival', aTxt, 'dest');
        addFile('inc', aTxt, 'src');
        final reviews = <List<String>>[];
        final r = await svc.moveBatch(
          ['inc'],
          'dest',
          onBatchConflict: (conflicts) async {
            if (reviews.isEmpty) {
              change('rival', 'parent_id', 'other');
              addFile('new', aTxt, 'dest');
            }
            reviews.add([for (final c in conflicts) c.existingId]);
            return ConflictBatchResolution(
              perConflict: {
                for (final c in conflicts)
                  c.id: const ConflictResolution(
                    action: ConflictAction.replace,
                  ),
              },
            );
          },
        );
        expect(await r.settled, isTrue);
        expect(reviews, [
          ['rival'],
          ['new'],
        ]);
        expect(drive.items['rival']!.trashed, isFalse);
        expect(drive.items['new']!.trashed, isTrue);
      });

      test('a rival inside a merged folder, moved away, is kept', () async {
        addFolder('other', 'Other', 'root');
        addFolder('dest_f', 'Album', 'dest');
        addFile('rival', 'cover.jpg', 'dest_f');
        addFolder('src_f', 'Album', 'src');
        addFile('inc', 'cover.jpg', 'src_f');
        final r = await svc.moveBatch(
          ['src_f'],
          'dest',
          onConflict: (c) async {
            if (c.isDirectory) {
              return const ConflictResolution(action: ConflictAction.merge);
            }
            change('rival', 'parent_id', 'other');
            return const ConflictResolution(action: ConflictAction.replace);
          },
        );
        expect(await r.settled, isTrue);
        expect(drive.items['rival']!.trashed, isFalse);
        expect(drive.items['inc']!.parents, ['dest_f']);
      });

      test('a trashed rival is left out of the batch and its Undo', () async {
        final asked = await run(ConflictAction.replace, () {
          change('rival', 'trashed', 1);
          drive.items['rival']!.trashed = true;
        }, copy: false);
        expect(asked, ['rival']);
        expect(
          db.select("SELECT 1 FROM operations WHERE file_id = 'rival'"),
          isEmpty,
          reason: 'no trash op',
        );
        await svc.undo();
        while (svc.pendingIds.isNotEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(drive.items['inc']!.parents, ['src']);
        expect(drive.items['rival']!.trashed, isTrue, reason: 'not restored');
      });
    });

    Future<void> settle(Future<void> Function() step) async {
      await step();
      while (svc.pendingIds.isNotEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test('one Undo and one Redo cover a move split by a conflict', () async {
      addFile('ef', 'clash.txt', 'dest');
      addFile('if_clash', 'clash.txt', 'src');
      addFile('if_free', 'free.txt', 'src');
      final r = await svc.moveBatch(
        ['if_clash', 'if_free'],
        'dest',
        onConflict: (_) async =>
            const ConflictResolution(action: ConflictAction.replace),
      );
      expect(await r.settled, isTrue);
      void expectMoved(bool moved) {
        final parents = [moved ? 'dest' : 'src'];
        expect(drive.items['if_clash']!.parents, parents);
        expect(drive.items['if_free']!.parents, parents);
        expect(drive.items['ef']!.trashed, moved);
      }

      expectMoved(true);
      await settle(svc.undo);
      expectMoved(false);
      expect(svc.canUndo, isFalse);
      await settle(svc.redo);
      expectMoved(true);
      expect(svc.canRedo, isFalse);
      await settle(svc.undo);
      expectMoved(false);
    });

    test('one Undo and one Redo cover a copy split by a conflict', () async {
      addFile('ef', 'clash.txt', 'dest');
      addFile('if_clash', 'clash.txt', 'src');
      addFile('if_free', 'free.txt', 'src');
      final r = await svc.copyBatch(
        ['if_clash', 'if_free'],
        destFolderId: 'dest',
        onConflict: (_) async =>
            const ConflictResolution(action: ConflictAction.keepBoth),
      );
      expect(await r.settled, isTrue);
      expect(r.newIds, hasLength(2));
      Iterable<bool> trashed() =>
          r.newIds.map((id) => drive.items[id]!.trashed);

      await settle(svc.undo);
      expect(trashed(), [true, true]);
      expect(svc.canUndo, isFalse);
      await settle(svc.redo);
      expect(trashed(), [false, false]);
    });

    test('one Undo covers a split move despite an unrelated change', () async {
      addFile('ef', 'clash.txt', 'dest');
      addFile('if_clash', 'clash.txt', 'src');
      addFile('if_free', 'free.txt', 'src');
      addFile('other', otherTxt, 'src');
      final r = await svc.moveBatch(
        ['if_clash', 'if_free'],
        'dest',
        onConflict: (_) async {
          await svc.trash(['other']);
          return const ConflictResolution(action: ConflictAction.keepBoth);
        },
      );
      expect(await r.settled, isTrue);
      await settle(svc.undo);
      expect(drive.items['if_clash']!.parents, ['src']);
      expect(drive.items['if_free']!.parents, ['src']);
      expect(drive.items['other']!.trashed, isTrue);
      await settle(svc.undo);
      expect(drive.items['other']!.trashed, isFalse);
      expect(svc.canUndo, isFalse);
    });

    test(
      'a change to a moved item during the prompt is undone in turn',
      () async {
        addFile('ef', 'clash.txt', 'dest');
        addFile('if_clash', 'clash.txt', 'src');
        addFile('if_free', 'free.txt', 'src');
        final r = await svc.moveBatch(
          ['if_clash', 'if_free'],
          'dest',
          onConflict: (_) async {
            await svc.trash(['if_free']);
            return const ConflictResolution(action: ConflictAction.keepBoth);
          },
        );
        expect(await r.settled, isTrue);
        final free = drive.items['if_free']!;
        await settle(svc.undo);
        expect(drive.items['if_clash']!.parents, ['src']);
        expect((free.trashed, free.parents.single), (true, 'dest'));
        await settle(svc.undo);
        expect((free.trashed, free.parents.single), (false, 'dest'));
        await settle(svc.undo);
        expect(free.parents, ['src']);
      },
    );

    test('a source folder trashed during the prompt is undone first', () async {
      addFile('ef', 'clash.txt', 'dest');
      addFolder('s2', 'S2', 'root');
      addFile('if_free', 'free.txt', 's2');
      addFile('if_clash', 'clash.txt', 'src');
      final r = await svc.moveBatch(
        ['if_clash', 'if_free'],
        'dest',
        onConflict: (_) async {
          await svc.trash(['s2']);
          return const ConflictResolution(action: ConflictAction.keepBoth);
        },
      );
      expect(await r.settled, isTrue);
      await settle(svc.undo);
      expect(drive.items['if_clash']!.parents, ['src']);
      expect(drive.items['if_free']!.parents, ['dest']);
      await settle(svc.undo);
      expect(drive.items['s2']!.trashed, isFalse);
      await settle(svc.undo);
      expect(drive.items['if_free']!.parents, ['s2']);
    });

    test('two merges into one folder review the clash between them', () async {
      addFolder('e', 'Photos', 'dest');
      addFolder('s2', 'S2', 'root');
      addFolder('p1', 'Photos', 'src');
      addFolder('p2', 'Photos', 's2');
      addFile('c1', 'clip.mov', 'p1');
      addFile('c2', 'clip.mov', 'p2');
      final nested = <String>[];
      final r = await svc.moveBatch(
        ['p1', 'p2'],
        'dest',
        onBatchConflict: (all) async => ConflictBatchResolution(
          perConflict: {
            for (final c in all) ...{
              c.id: const ConflictResolution(action: ConflictAction.merge),
              for (final n in c.children)
                n.id: () {
                  nested.add('${n.incomingId} vs ${n.existingId}');
                  return const ConflictResolution(
                    action: ConflictAction.keepBoth,
                  );
                }(),
            },
          },
        ),
      );
      expect(await r.settled, isTrue);
      expect(nested, ['c2 vs c1']);
      expect(drive.items['c1']!.parents, ['e']);
      expect(drive.items['c2']!.parents, ['e']);
      expect(drive.items['c2']!.name, isNot('clip.mov'));
    });

    test('a pair that changed is reviewed again, not dropped', () async {
      addFolder('src2', 'src2', 'root');
      addFile('old', 'x', 'dest');
      addFile('a', 'x', 'src');
      addFile('b', 'x', 'src2');
      final asked = <List<String>>[];
      final r = await svc.moveBatch(
        ['a', 'b'],
        'dest',
        onBatchConflict: (all) async {
          asked.add([
            for (final c in all) '${c.incomingId} vs ${c.existingId}',
          ]);
          return ConflictBatchResolution(
            perConflict: {
              for (final c in all)
                c.id: ConflictResolution(
                  action: c.incomingId == 'a'
                      ? ConflictAction.replace
                      : ConflictAction.keepBoth,
                ),
            },
          );
        },
      );
      expect(await r.settled, isTrue);
      expect(asked, [
        ['a vs old', 'b vs old'],
        ['b vs a'],
      ]);
      expect(drive.items['a']!.trashed, isFalse);
      expect(drive.items['b']!.parents, ['dest']);
    });

    for (final explicit in [false, true]) {
      test('an answer never applies to a rival it was not given for '
          '(${explicit ? 'explicit' : 'Keep Newer'})', () async {
        addFolder('src2', 'src2', 'root');
        addFile('old', 'x', 'dest');
        addFile('a', 'x', 'src', modifiedTime: '2026-01-03T00:00:00Z');
        addFile('b', 'x', 'src2', modifiedTime: '2026-01-02T00:00:00Z');
        final asked = <String>[];
        final r = await svc.moveBatch(
          ['a', 'b'],
          'dest',
          onConflict: (c) async {
            asked.add('${c.incomingId} vs ${c.existingId}');
            return const ConflictResolution(action: ConflictAction.skip);
          },
          onBatchConflict: (all) async => explicit
              ? ConflictBatchResolution(
                  perConflict: {
                    for (final c in all)
                      c.id: const ConflictResolution(
                        action: ConflictAction.replace,
                      ),
                  },
                )
              : const ConflictBatchResolution(
                  bulkRule: ConflictBulkRule.keepNewer,
                ),
        );
        expect(await r.settled, isTrue);
        expect(asked, explicit ? ['b vs a'] : isEmpty);
        expect(drive.items['old']!.trashed, isTrue);
        expect(drive.items['a']!.trashed, isFalse);
        expect(drive.items['a']!.parents, ['dest']);
        expect(drive.items['b']!.parents, ['src2']);
      });
    }

    const merge = ConflictResolution(action: ConflictAction.merge);
    for (final (label, batch, replaced) in [
      (
        'Replace default',
        const ConflictBatchResolution(
          folderDefault: merge,
          fileDefault: ConflictResolution(action: ConflictAction.replace),
        ),
        ['e_new', 'e_old'],
      ),
      (
        'Skip default',
        const ConflictBatchResolution(
          folderDefault: merge,
          fileDefault: ConflictResolution(action: ConflictAction.skip),
        ),
        <String>[],
      ),
      (
        'Keep Newer',
        const ConflictBatchResolution(
          folderDefault: merge,
          bulkRule: ConflictBulkRule.keepNewer,
        ),
        ['e_old'],
      ),
      (
        'Keep Larger',
        const ConflictBatchResolution(
          folderDefault: merge,
          bulkRule: ConflictBulkRule.keepLarger,
        ),
        ['e_new'],
      ),
      (
        'Skip Identical, then an apply-to-all Replace default',
        const ConflictBatchResolution(
          folderDefault: merge,
          bulkRule: ConflictBulkRule.skipIdentical,
          fileDefault: ConflictResolution(
            action: ConflictAction.replace,
            applyToAll: true,
          ),
        ),
        ['e_new'],
      ),
      (
        'no answer for files',
        const ConflictBatchResolution(folderDefault: merge),
        <String>[],
      ),
    ]) {
      test('batch decision reaches files in merged folders: $label', () async {
        addFolder('dest_f', 'Album', 'dest');
        addFolder('dest_sub', 'Raw', 'dest_f');
        addFolder('src_f', 'Album', 'src');
        addFolder('src_sub', 'Raw', 'src_f');
        const late = '2026-02-01T00:00:00Z';
        // e_new is newer but smaller than its rival; e_old the reverse.
        addFile('e_new', 'a', 'dest_sub', size: 1, modifiedTime: late);
        addFile('i_a', 'a', 'src_sub', size: 9);
        addFile('e_old', 'b', 'dest_sub');
        addFile('i_b', 'b', 'src_sub', modifiedTime: late);

        final r = await svc.moveBatch(
          ['src_f'],
          'dest',
          onBatchConflict: (_) async => batch,
        );
        expect(await r.settled, isTrue);

        expect([
          for (final id in ['e_new', 'e_old'])
            if (drive.items[id]!.trashed) id,
        ], replaced);
        for (final (src, rival) in [('i_a', 'e_new'), ('i_b', 'e_old')]) {
          expect(drive.items[src]!.parents, [
            replaced.contains(rival) ? 'dest_sub' : 'src_sub',
          ]);
        }
        final changed = replaced.isEmpty ? 0 : 1;
        expect((r.applied, r.skipped), (changed, 1 - changed));
      });
    }

    // Raw clashes inside Album, and a clashes inside Raw.
    void addNested() {
      addFolder('dest_f', 'Album', 'dest');
      addFolder('dest_sub', 'Raw', 'dest_f');
      addFolder('src_f', 'Album', 'src');
      addFolder('src_sub', 'Raw', 'src_f');
      addFile('e_a', 'a', 'dest_sub');
      addFile('i_a', 'a', 'src_sub');
    }

    const replace = ConflictResolution(action: ConflictAction.replace);
    for (final (action, rawParent, oldRawTrashed, oldFileTrashed) in [
      (ConflictAction.skip, 'src_f', false, false),
      (ConflictAction.keepBoth, 'dest_f', false, false),
      (ConflictAction.replace, 'dest_f', true, false),
      (null, 'src_f', false, true),
    ]) {
      test('folder default ${action?.name} governs nested folders', () async {
        addNested();
        final r = await svc.moveBatch(
          ['src_f'],
          'dest',
          onBatchConflict: (conflicts) async => ConflictBatchResolution(
            perConflict: {conflicts.single.id: merge},
            folderDefault: action == null
                ? null
                : ConflictResolution(action: action),
            fileDefault: replace,
          ),
        );
        expect(await r.settled, isTrue);

        expect(drive.items['src_sub']!.parents, [rawParent]);
        expect(drive.items['src_sub']!.trashed, action == null);
        expect(drive.items['dest_sub']!.trashed, oldRawTrashed);
        expect(drive.items['e_a']!.trashed, oldFileTrashed);
        expect(drive.items['i_a']!.parents, [
          action == null ? 'dest_sub' : 'src_sub',
        ]);
        final skipped = action == ConflictAction.skip;
        expect((r.applied, r.skipped), skipped ? (0, 1) : (1, 0));
      });
    }

    test('every nested conflict is listed up front and never asked', () async {
      addNested();
      addFolder('dest_deep', 'Deep', 'dest_sub');
      addFolder('src_deep', 'deep', 'src_sub');
      addFile('e_b', 'b', 'dest_deep');
      addFile('i_b', 'B', 'src_deep');
      final listed = <String>[];
      final r = await svc.moveBatch(
        ['src_f'],
        'dest',
        onConflict: (c) async => fail('asked about ${c.name}'),
        onBatchConflict: (roots) async {
          final answers = <String, ConflictResolution>{};
          void visit(List<NameConflict> conflicts) {
            for (final c in conflicts) {
              listed.add(c.incomingId!);
              answers[c.id] = c.canMerge ? merge : replace;
              visit(c.children);
            }
          }

          visit(roots);
          return ConflictBatchResolution(perConflict: answers);
        },
      );
      expect(await r.settled, isTrue);
      expect(listed, ['src_f', 'src_sub', 'i_a', 'src_deep', 'i_b']);
      expect(drive.items['e_a']!.trashed, isTrue);
      expect(drive.items['e_b']!.trashed, isTrue);
      expect(drive.items['i_b']!.parents, ['dest_deep']);
    });

    test('apply-to-all for folders covers nested folders', () async {
      addNested();
      addFolder('dest_x', 'x', 'dest_f');
      addFile('i_x', 'x', 'src_f');
      final r = await svc.move(
        ['src_f'],
        'dest',
        onConflict: (c) async => c.name == 'Album'
            ? merge
            : c.name == 'x'
            ? const ConflictResolution(
                action: ConflictAction.skip,
                applyToAll: true,
              )
            : replace,
      );
      expect(await r.settled, isTrue);
      expect(drive.items['src_sub']!.parents, ['src_f']);
      expect(drive.items['e_a']!.trashed, isFalse);
    });

    test('a nested folder can be answered by its own id', () async {
      addNested();
      final r = await svc.moveBatch(
        ['src_f'],
        'dest',
        onBatchConflict: (_) async => const ConflictBatchResolution(
          perConflict: {
            'dest_f:src_sub:dest_sub': ConflictResolution(
              action: ConflictAction.skip,
            ),
          },
          folderDefault: merge,
          fileDefault: replace,
        ),
      );
      expect(await r.settled, isTrue);
      expect(drive.items['src_sub']!.parents, ['src_f']);
      expect(drive.items['e_a']!.trashed, isFalse);
    });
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
      final asked = Completer<void>();

      final planFuture = svc.planBatch(
        [clashPath, freePath],
        'F1',
        onNonConflictingEnqueued: enqueuedEarly.addAll,
        resolver: (_) {
          asked.complete();
          return gate.future;
        },
      );

      // Planning does real disk IO first, which no fixed event pump waits for.
      await Future.any<void>([asked.future, planFuture]);
      expect(enqueuedEarly.map((t) => t.args['name']), ['free.txt']);
      expect(tasks.live.map((t) => t.args['name']), ['free.txt']);
      expect(asked.isCompleted, isTrue);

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

    // The walk must end, and end on the one real file. The timeout is a
    // deadlock backstop far above what a healthy walk needs, not a latency
    // budget: a sliver of wall clock here only failed on a loaded runner.
    test('folder merge does not walk a link back to an ancestor', () async {
      db.execute('''
        INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
          ('F_L1', 'loop', 'F_SUB', 'Work/Photos/loop', 1, 0),
          ('F_L2', 'loop', 'F_L1', 'Work/Photos/loop/loop', 1, 0)
      ''');
      final kept = localFile('Photos/b.jpg', [4, 5, 6]);
      final folderPath = p.join(dir.path, 'src', 'Photos');
      Link(p.join(folderPath, 'loop')).createSync(folderPath);

      final out = await svc.planBatch(
        [folderPath],
        'F1',
        resolver: mergeFolders,
      );

      expect(out.map((t) => t.args['src']), [kept]);
    }, timeout: const Timeout(Duration(minutes: 2)));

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

    const merge = UploadConflictResolution(action: UploadConflictAction.merge);
    for (final (label, batch, uploaded) in [
      (
        'Replace default',
        const UploadConflictBatchResolution(
          folderDefault: merge,
          fileDefault: UploadConflictResolution(
            action: UploadConflictAction.replace,
          ),
        ),
        {'a', 'b'},
      ),
      (
        'Skip default',
        const UploadConflictBatchResolution(
          folderDefault: merge,
          fileDefault: UploadConflictResolution(
            action: UploadConflictAction.skip,
          ),
        ),
        <String>{},
      ),
      (
        'Keep Newer',
        const UploadConflictBatchResolution(
          folderDefault: merge,
          bulkRule: ConflictBulkRule.keepNewer,
        ),
        {'b'},
      ),
      (
        'Keep Larger',
        const UploadConflictBatchResolution(
          folderDefault: merge,
          bulkRule: ConflictBulkRule.keepLarger,
        ),
        {'a'},
      ),
      (
        'Skip Identical, then an apply-to-all Replace default',
        const UploadConflictBatchResolution(
          folderDefault: merge,
          bulkRule: ConflictBulkRule.skipIdentical,
          fileDefault: UploadConflictResolution(
            action: UploadConflictAction.replace,
            applyToAll: true,
          ),
        ),
        {'a'},
      ),
      (
        'no answer for files',
        const UploadConflictBatchResolution(folderDefault: merge),
        <String>{},
      ),
    ]) {
      test('batch decision reaches files in merged folders: $label', () async {
        // Drive's a is newer but smaller; its b is older and identical.
        db.execute('''
          INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size, modified_time, md5) VALUES
            ('E_a', 'a', 'F_SUB', 'Work/Photos/a', 1, 0, 1, '2099-01-01T00:00:00Z', 'x'),
            ('E_b', 'b', 'F_SUB', 'Work/Photos/b', 1, 0, 8, '2001-01-01T00:00:00Z', '0ee0646c1c77d8131cc8f4ee65c7673b')
        ''');
        localFile('Photos/a', [1, 2, 3]);
        localFile('Photos/b', [1, 2, 3, 4, 5, 6, 7, 8]);

        final out = await svc.planBatch(
          [p.join(dir.path, 'src', 'Photos')],
          'F1',
          batchResolver: (_) async => batch,
        );

        expect(out.map((t) => t.args['name']).toSet(), uploaded);
        expect(trashed.toSet(), {for (final n in uploaded) 'E_$n'});
      });
    }

    test('every nested conflict is listed up front and never asked', () async {
      db.execute(
        'INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) '
        "VALUES ('F_RAW', 'Raw', 'F_SUB', 'Work/Photos/Raw', 1, 0)",
      );
      db.execute('''
        INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size, md5) VALUES
          ('E_a', 'a', 'F_RAW', 'Work/Photos/Raw/a', 1, 0, 1, 'x'),
          ('E_b', 'b', 'F_RAW', 'Work/Photos/Raw/b', 1, 0, 8, '0ee0646c1c77d8131cc8f4ee65c7673b')
      ''');
      localFile('Photos/Raw/a', [1, 2, 3]);
      localFile('Photos/Raw/b', [1, 2, 3, 4, 5, 6, 7, 8]);
      final identical = <String, bool>{};

      final out = await svc.planBatch(
        [p.join(dir.path, 'src', 'Photos')],
        'F1',
        resolver: (c) async => fail('asked about ${c.name}'),
        batchResolver: (roots) async {
          final answers = <String, UploadConflictResolution>{};
          void visit(List<UploadConflict> conflicts) {
            for (final c in conflicts) {
              identical[c.name] = c.isIdentical;
              answers[c.id] = c.isDirectory
                  ? merge
                  : UploadConflictResolution(
                      action: c.isIdentical
                          ? UploadConflictAction.skip
                          : UploadConflictAction.replace,
                    );
              visit(c.children);
            }
          }

          visit(roots);
          return UploadConflictBatchResolution(perConflict: answers);
        },
      );

      expect(identical, {'Photos': false, 'Raw': false, 'a': false, 'b': true});
      expect(out.map((t) => t.args['name']), ['a']);
      expect(trashed, ['E_a']);
    });

    test('Skip holds for a second source of a replaced name', () async {
      db.execute(
        'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size) '
        "VALUES ('E_a', 'a', 'F1', 'Work/a', 1, 0, 1)",
      );
      final out = await svc.planBatch(
        [
          localFile('one/a', [1, 2]),
          localFile('two/a', [1, 2, 3]),
        ],
        'F1',
        batchResolver: (all) async => UploadConflictBatchResolution(
          perConflict: {
            all[0].id: const UploadConflictResolution(
              action: UploadConflictAction.replace,
            ),
            all[1].id: const UploadConflictResolution(
              action: UploadConflictAction.skip,
            ),
          },
        ),
      );
      expect(out.map((t) => t.args['src']), [endsWith('one/a')]);
    });

    test('fileMd5 gives up past its size or time limit', () {
      final f = File(localFile('h', [1, 2, 3, 4, 5, 6, 7, 8]));
      expect(fileMd5(f, maxBytes: 8), '0ee0646c1c77d8131cc8f4ee65c7673b');
      expect(fileMd5(f, maxBytes: 7), isNull);
      expect(fileMd5(f, deadline: DateTime(2000)), isNull);
    });

    test('a nested bulk rule keeps what the bounded review found', () async {
      const bytes = [1, 2, 3, 4, 5, 6, 7, 8];
      db.execute('''
        INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size, md5) VALUES
          ('E_b', 'b', 'F_SUB', 'Work/Photos/b', 1, 0, 8, '0ee0646c1c77d8131cc8f4ee65c7673b')
      ''');
      final b = File(localFile('Photos/b', bytes));
      final modified = b.statSync().modified;
      final out = await svc.planBatch(
        [p.join(dir.path, 'src', 'Photos')],
        'F1',
        batchResolver: (roots) async {
          expect(roots.single.children.single.isIdentical, isTrue);
          // Other bytes, same size and date: only a second read would notice.
          b
            ..writeAsBytesSync([8, 7, 6, 5, 4, 3, 2, 1])
            ..setLastModifiedSync(modified);
          return UploadConflictBatchResolution(
            perConflict: {roots.single.id: merge},
            bulkRule: ConflictBulkRule.skipIdentical,
            fileDefault: const UploadConflictResolution(
              action: UploadConflictAction.replace,
            ),
          );
        },
      );
      expect(out, isEmpty);
    });

    test('an unreadable subfolder can be skipped, not merged', () async {
      db.execute(
        'INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) '
        "VALUES ('F_RAW', 'Raw', 'F_SUB', 'Work/Photos/Raw', 1, 0)",
      );
      localFile('Photos/Raw/a', [1]);
      localFile('Photos/new', [1]);
      final raw = p.join(dir.path, 'src', 'Photos', 'Raw');
      Process.runSync('chmod', ['000', raw]);
      addTearDown(() => Process.runSync('chmod', ['755', raw]));
      Future<List<String>> plan(UploadConflictAction nested) async => [
        for (final t in await svc.planBatch(
          [p.join(dir.path, 'src', 'Photos')],
          'F1',
          batchResolver: (roots) async => UploadConflictBatchResolution(
            perConflict: {
              roots.single.id: merge,
              roots.single.children.single.id: UploadConflictResolution(
                action: nested,
              ),
            },
          ),
        ))
          t.args['name']! as String,
      ];

      await expectLater(
        plan(UploadConflictAction.merge),
        throwsA(isA<FileSystemException>()),
      );
      expect(await plan(UploadConflictAction.skip), ['new']);
    });

    for (final action in [UploadConflictAction.skip, null]) {
      test('folder default ${action?.name} governs nested folders', () async {
        db.execute(
          'INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) '
          "VALUES ('F_RAW', 'Raw', 'F_SUB', 'Work/Photos/Raw', 1, 0)",
        );
        db.execute(
          'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed, size) '
          "VALUES ('E_a', 'a', 'F_RAW', 'Work/Photos/Raw/a', 1, 0, 1)",
        );
        localFile('Photos/Raw/a', [1, 2, 3]);

        final out = await svc.planBatch(
          [p.join(dir.path, 'src', 'Photos')],
          'F1',
          batchResolver: (conflicts) async => UploadConflictBatchResolution(
            perConflict: {conflicts.single.id: merge},
            folderDefault: action == null
                ? null
                : UploadConflictResolution(action: action),
            fileDefault: const UploadConflictResolution(
              action: UploadConflictAction.replace,
            ),
          ),
        );

        expect(
          out.map((t) => t.args['name']),
          action == null ? ['a'] : isEmpty,
        );
        expect(trashed, action == null ? ['E_a'] : isEmpty);
      });
    }
  });
}
