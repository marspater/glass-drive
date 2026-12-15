import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/bulk_rename_engine.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/drive_sync_isolate.dart';
import 'package:drive_glass/data/drive_write_client.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';

import '../ui/fakes.dart';
import 'fake_drive.dart';

/// The `name` field of a Drive `files.update` rename payload, typed so the
/// mock never handles a bare map.
({String name}) renamePayload(String body) => switch (jsonDecode(body)) {
  {'name': final String name} => (name: name),
  _ => throw FormatException('Unexpected rename payload: $body'),
};

void main() {
  group('DriveWriteClient & Drive stars', () {
    test(
      'retries both rate-limit reasons; refreshes the token only on 401',
      () async {
        final tmp = Directory.systemTemp.createTempSync('dg_wc_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final drive = FakeDrive()..items['f1'] = FakeItem(name: 'a');
        final wc = DriveWriteClient(
          tokenManager: drive.tokens(tmp),
          httpClient: drive.client,
          retryDelay: (_) => Duration.zero,
        );
        drive
          ..failNext(403, reason: 'userRateLimitExceeded')
          ..failNext(429);
        await wc.setStarred('f1', true);
        expect(drive.items['f1']!.starred, isTrue);
        expect(drive.tokenRefreshes, 1);

        drive.failNext(401);
        await wc.renameFile('f1', 'b');
        expect(drive.items['f1']!.name, 'b');
        expect(drive.tokenRefreshes, 2);
      },
    );

    late Directory tmp;
    late String confPath;
    late String dbPath;
    late String thumbsDir;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('dg_p6_write_');
      confPath = p.join(tmp.path, 'rclone.conf');
      dbPath = p.join(tmp.path, 'library.db');
      thumbsDir = p.join(tmp.path, 'thumbs');
      Directory(thumbsDir).createSync();
      File(confPath).writeAsStringSync(
        '[gdrive]\ntype = drive\nclient_id = cid\nclient_secret = cs\n'
        'token = {"access_token":"a","refresh_token":"r"}\n',
      );
      Process.runSync('/bin/chmod', ['600', confPath]);
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    test(
      'patches starred and name via Drive v3 API with 401 token refresh',
      () async {
        final recorded =
            <({String method, Uri uri, String body, String auth})>[];
        var oauthCalls = 0;
        var patchCalls = 0;

        final mockClient = MockClient((req) async {
          if (req.url.host == 'oauth2.googleapis.com') {
            oauthCalls++;
            return http.Response(
              jsonEncode({
                'access_token': 'tok_$oauthCalls',
                'expires_in': 3600,
              }),
              200,
            );
          }
          patchCalls++;
          recorded.add((
            method: req.method,
            uri: req.url,
            body: req.body,
            auth: req.headers['Authorization'] ?? '',
          ));
          if (patchCalls == 1) {
            return http.Response('{"error":"unauthorized"}', 401);
          }
          return http.Response('{"id":"f1","starred":true}', 200);
        });

        final writeClient = DriveWriteClient.fromRcloneConfig(
          rcloneConfPath: confPath,
          httpClient: mockClient,
          retryDelay: (_) => Duration.zero,
        );
        addTearDown(writeClient.close);

        await writeClient.setStarred('f1', true);
        await writeClient.renameFile('f1', 'Renamed.mp4');

        expect(oauthCalls, 2);
        expect(recorded.length, 3);
        expect(recorded[1].method, 'PATCH');
        expect(recorded[1].uri.path, '/drive/v3/files/f1');
        expect(recorded[1].uri.queryParameters['supportsAllDrives'], 'true');
        expect(jsonDecode(recorded[1].body), <String, dynamic>{
          'starred': true,
        });
        expect(recorded[1].auth, 'Bearer tok_2');
        expect(jsonDecode(recorded[2].body), <String, dynamic>{
          'name': 'Renamed.mp4',
        });
      },
    );

    test('setFileStarred updates DB immediately and rolls back on API failure', () async {
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
      db.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, starred, trashed) "
        "VALUES('f1', 'Clip.mp4', 'root_1', 'Clip.mp4', 1, 'video/mp4', 0, 0)",
      );
      db.close();

      var shouldFail = false;
      final mockClient = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com') {
          return http.Response(
            jsonEncode({'access_token': 'at', 'expires_in': 3600}),
            200,
          );
        }
        if (shouldFail) {
          return http.Response('{"error":"forbidden"}', 403);
        }
        return http.Response('{"id":"f1","starred":true}', 200);
      });

      final writeClient = DriveWriteClient(
        tokenManager: GoogleTokenManager(
          rcloneConfPath: confPath,
          httpClient: mockClient,
        ),
        httpClient: mockClient,
        retryDelay: (_) => Duration.zero,
      );
      final service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        rcloneConfPath: confPath,
        writeClient: writeClient,
      );
      await service.initialize();
      addTearDown(() async {
        writeClient.close();
        await service.dispose();
      });

      await service.setFilesRating(const <String>['f1'], 5);
      await service.setFilesTags(
        const <String>['f1'],
        addTags: const <String>['Select'],
      );

      await service.setFileStarred('f1', true);
      final favs = await service.queryFiles(
        const FileQuery(scope: LibraryScope.favorites),
      );
      expect(favs.files.map((v) => v.id), <String>['f1']);
      expect(favs.files.single.starred, isTrue);
      expect(favs.files.single.rating, 5);
      expect(favs.files.single.tags, <String>['Select']);

      shouldFail = true;
      await expectLater(
        service.setFileStarred('f1', false),
        throwsA(isA<DriveHttpException>()),
      );

      // Rolled back to starred = true.
      final afterFail = await service.queryFiles(
        const FileQuery(scope: LibraryScope.favorites),
      );
      expect(afterFail.files.map((v) => v.id), <String>['f1']);
      expect(afterFail.files.single.starred, isTrue);
    });
  });

  group('Tags, Color Labels, Ratings, Sorting & Smart Folders', () {
    late Directory tmp;
    late String dbPath;
    late String thumbsDir;
    late DriveLibraryServiceImpl service;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('dg_p6_db_');
      dbPath = p.join(tmp.path, 'library.db');
      thumbsDir = p.join(tmp.path, 'thumbs');
      Directory(thumbsDir).createSync();

      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
      db.execute('''
        INSERT INTO files(
          id, name, parent_id, rel_path, in_my_drive, mime_type, size,
          created_time, modified_time, duration_ms, width, height, starred, trashed
        ) VALUES
        ('f_10', 'Episode 10.mp4', 'root_1', 'Episode 10.mp4', 1, 'video/mp4', 500000000, '2026-11-01T10:00:00Z', '2026-11-10T10:00:00Z', 120000, 3840, 2160, 1, 0),
        ('f_2', 'Episode 2.mp4', 'root_1', 'Episode 2.mp4', 1, 'video/mp4', 100000000, '2026-11-05T10:00:00Z', '2026-11-05T10:00:00Z', 60000, 1920, 1080, 0, 0),
        ('f_1', 'Episode 1.mp4', 'root_1', 'Episode 1.mp4', 1, 'video/mp4', 200000000, '2026-11-03T10:00:00Z', '2026-11-03T10:00:00Z', 90000, 1920, 1080, 0, 0),
        ('f_img', 'Still 1.jpg', 'root_1', 'Still 1.jpg', 1, 'image/jpeg', 5000000, '2026-11-12T10:00:00Z', '2026-11-12T10:00:00Z', 0, 4000, 3000, 1, 0),
        ('f_fld', 'A_Folder_In_Files', 'root_1', 'A_Folder_In_Files', 1, 'application/vnd.google-apps.folder', 0, '2026-11-02T10:00:00Z', '2026-11-02T10:00:00Z', 0, 0, 0, 0, 0)
      ''');
      db.close();

      service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: tmp.path,
      );
      await service.initialize();
    });

    tearDown(() async {
      await service.dispose();
      tmp.deleteSync(recursive: true);
    });

    test('CRUD tags, ratings, color labels and queryFiles hydration', () async {
      final bRoll = await service.createTag('B-Roll', color: '#3B82F6');
      final hero = await service.createTag('Hero', color: '#EF4444');
      // Idempotent case-insensitive create.
      final bRollDup = await service.createTag('b-roll');
      expect(bRollDup.id, bRoll.id);
      expect((await service.getAllTags()).map((t) => t.name), <String>[
        'B-Roll',
        'Hero',
      ]);

      await service.setFilesTags(
        const <String>['f_1', 'f_10'],
        addTags: const <String>['B-Roll', 'Select'],
      );
      await service.setFilesTags(
        const <String>['f_10'],
        addTags: const <String>['Hero'],
        removeTags: const <String>['B-Roll'],
      );
      await service.setFilesRating(const <String>['f_10'], 5);
      await service.setFilesRating(const <String>['f_2'], 3);
      await service.setFilesColorLabel(const <String>['f_10', 'f_img'], 'red');

      final res = await service.queryFiles(
        const FileQuery(
          scope: LibraryScope.allFiles,
          sort: VideoSort.ratingDesc,
        ),
      );
      final byId = {for (final f in res.files) f.id: f};
      expect(byId['f_10']!.rating, 5);
      expect(byId['f_10']!.colorLabel, 'red');
      expect(byId['f_10']!.tags, <String>['Hero', 'Select']);
      expect(byId['f_1']!.tags, <String>['B-Roll', 'Select']);
      expect(byId['f_2']!.rating, 3);
      expect(byId['f_2']!.colorLabel, isNull);

      await service.deleteTag(hero.id);
      final afterDelete = await service.queryFiles(
        const FileQuery(scope: LibraryScope.allFiles),
      );
      final f10After = afterDelete.files.firstWhere((f) => f.id == 'f_10');
      expect(f10After.tags, <String>['Select']);

      await service.setFilesColorLabel(const <String>['f_10'], null);
      final cleared = (await service.queryFiles(
        const FileQuery(scope: LibraryScope.allFiles),
      )).files.firstWhere((f) => f.id == 'f_10');
      expect(cleared.colorLabel, isNull);
    });

    test(
      'natural name sort, foldersFirst, ratingDesc, createdDesc, kindAsc',
      () async {
        final natAsc = await service.queryFiles(
          const FileQuery(
            scope: LibraryScope.allFiles,
            sort: VideoSort.nameAsc,
          ),
        );
        expect(natAsc.files.map((v) => v.id), <String>[
          'f_fld',
          'f_1',
          'f_2',
          'f_10',
          'f_img',
        ]);

        final natPaged = await service.queryFiles(
          const FileQuery(
            scope: LibraryScope.allFiles,
            sort: VideoSort.nameAsc,
            foldersFirst: false,
            limit: 2,
            offset: 1,
          ),
        );
        expect(natPaged.total, 5);
        expect(natPaged.files.map((v) => v.id), <String>['f_1', 'f_2']);

        final natDesc = await service.queryFiles(
          const FileQuery(
            scope: LibraryScope.allFiles,
            sort: VideoSort.nameDesc,
          ),
        );
        expect(natDesc.files.map((v) => v.id), <String>[
          'f_fld',
          'f_img',
          'f_10',
          'f_2',
          'f_1',
        ]);

        await service.setFilesRating(const <String>['f_2'], 4);
        final byRating = await service.queryFiles(
          const FileQuery(
            scope: LibraryScope.allVideos,
            sort: VideoSort.ratingDesc,
          ),
        );
        expect(byRating.files.first.id, 'f_2');

        final byCreated = await service.queryFiles(
          const FileQuery(scope: LibraryScope.allFiles, foldersFirst: false),
        );
        expect(byCreated.files.first.id, 'f_img');

        final byKind = await service.queryFiles(
          const FileQuery(
            scope: LibraryScope.allFiles,
            sort: VideoSort.kindAsc,
            foldersFirst: false,
          ),
        );
        expect(byKind.files.first.id, 'f_fld');
        expect(byKind.files[1].id, 'f_img');
      },
    );

    test(
      'smart folders compile AND/OR nested SQL and reflect sync updates',
      () async {
        await service.setFilesRating(const <String>['f_10'], 5);
        await service.setFilesTags(
          const <String>['f_10', 'f_img'],
          addTags: const <String>['Keep'],
        );
        await service.setFilesColorLabel(const <String>['f_2'], 'green');

        final sf = await service.saveSmartFolder(
          const SmartFolder(
            name: 'Top Picks',
            sort: VideoSort.nameAsc,
            rules: SmartFolderGroup(
              rules: <SmartFolderRule>[
                SmartFolderRule(
                  field: SmartRuleField.tag,
                  operator: SmartRuleOperator.equals,
                  value: 'Keep',
                ),
              ],
              groups: <SmartFolderGroup>[
                SmartFolderGroup(
                  combinator: SmartRuleCombinator.or,
                  rules: <SmartFolderRule>[
                    SmartFolderRule(
                      field: SmartRuleField.rating,
                      operator: SmartRuleOperator.greaterOrEqual,
                      value: '4',
                    ),
                    SmartFolderRule(
                      field: SmartRuleField.mimeType,
                      operator: SmartRuleOperator.equals,
                      value: 'image',
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
        expect(sf.id, isNotNull);
        expect((await service.getSmartFolders()).length, 1);

        final res1 = await service.queryFiles(
          FileQuery(smartFolderId: sf.id, sort: sf.sort),
        );
        expect(res1.files.map((v) => v.id), <String>['f_10', 'f_img']);

        // Simulate sync adding a new matching image without any rescan.
        final db = openLibraryDatabase(dbPath);
        db.execute(
          "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, trashed) "
          "VALUES('f_new_img', 'Still 2.jpg', 'root_1', 'Still 2.jpg', 1, 'image/jpeg', 0)",
        );
        db.close();
        await service.setFilesTags(
          const <String>['f_new_img'],
          addTags: const <String>['Keep'],
        );

        final res2 = await service.queryFiles(
          FileQuery(smartFolderId: sf.id, sort: sf.sort),
        );
        expect(res2.files.map((v) => v.id), <String>[
          'f_10',
          'f_img',
          'f_new_img',
        ]);

        // Depth > 1 rejected.
        expect(
          () => SmartFolderSqlCompiler.compile(
            const SmartFolderGroup(
              groups: <SmartFolderGroup>[
                SmartFolderGroup(
                  groups: <SmartFolderGroup>[SmartFolderGroup()],
                ),
              ],
            ),
          ),
          throwsArgumentError,
        );

        await service.deleteSmartFolder(sf.id!);
        expect(await service.getSmartFolders(), isEmpty);
      },
    );
  });

  group('BulkRenameEngine & persistence', () {
    late Directory tmp;
    late String dbPath;
    late String thumbsDir;
    late String confPath;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('dg_p6_rename_');
      dbPath = p.join(tmp.path, 'library.db');
      thumbsDir = p.join(tmp.path, 'thumbs');
      confPath = p.join(tmp.path, 'rclone.conf');
      Directory(thumbsDir).createSync();
      File(confPath).writeAsStringSync(
        '[gdrive]\ntype = drive\nclient_id = cid\nclient_secret = cs\n'
        'token = {"access_token":"a","refresh_token":"r"}\n',
      );
      Process.runSync('/bin/chmod', ['600', confPath]);
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    test('pure Dart preview validates empty, slash, >255, regex, and same-parent duplicates', () {
      const files = <DriveFile>[
        DriveFile(
          id: 'a',
          name: 'raw_clip_01.mp4',
          parentId: 'p1',
          relPath: 'Trips/raw_clip_01.mp4',
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 100,
          modifiedTime: '',
          durationMs: 0,
          width: 0,
          height: 0,
          thumbStatus: 'ok',
          lastOpened: 0,
        ),
        DriveFile(
          id: 'b',
          name: 'raw_clip_02.mp4',
          parentId: 'p1',
          relPath: 'Trips/raw_clip_02.mp4',
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 100,
          modifiedTime: '',
          durationMs: 0,
          width: 0,
          height: 0,
          thumbStatus: 'ok',
          lastOpened: 0,
        ),
      ];

      final numbered = BulkRenameEngine.preview(
        files,
        const BulkRenameRule(
          find: r'^raw_',
          useRegex: true,
          prefix: 'Kyoto_',
          numberPlacement: BulkRenameNumberPlacement.suffix,
          caseTransform: BulkRenameCaseTransform.titleCase,
        ),
      );
      expect(numbered.every((i) => i.isValid), isTrue);
      expect(numbered[0].newName, 'Kyoto_Clip_01_01.mp4');
      expect(numbered[1].newName, 'Kyoto_Clip_02_02.mp4');

      // Duplicate in same parent when stripping numbers.
      final dup = BulkRenameEngine.preview(
        files,
        const BulkRenameRule(find: r'_\d+$', useRegex: true),
      );
      expect(dup.every((i) => !i.isValid), isTrue);
      expect(dup.first.error, contains('Duplicate'));

      // Invalid '/' character.
      final slashErr = BulkRenameEngine.preview(
        files,
        const BulkRenameRule(prefix: 'bad/'),
      );
      expect(slashErr.first.error, contains('/'));

      // >255 chars.
      final longErr = BulkRenameEngine.preview(
        files,
        BulkRenameRule(prefix: 'x' * 250),
      );
      expect(longErr.first.error, contains('255'));

      // Empty name.
      final emptyErr = BulkRenameEngine.preview(const <DriveFile>[
        DriveFile(
          id: 'c',
          name: 'only',
          parentId: 'p1',
          relPath: 'only',
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 10,
          modifiedTime: '',
          durationMs: 0,
          width: 0,
          height: 0,
          thumbStatus: 'ok',
          lastOpened: 0,
        ),
      ], const BulkRenameRule(find: 'only'));
      expect(emptyErr.first.error, contains('empty'));
    });

    test('executeBulkRename updates Drive, SQLite name/rel_path, FTS, and returns undo pairs', () async {
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
      db.execute(
        "INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive) "
        "VALUES('f_tr', 'Trips', 'root_1', 'Trips', 1)",
      );
      db.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type) VALUES "
        "('v1', 'old_one.mp4', 'f_tr', 'Trips/old_one.mp4', 1, 'video/mp4'), "
        "('v2', 'old_two.mp4', 'f_tr', 'Trips/old_two.mp4', 1, 'video/mp4')",
      );
      db.close();

      final patchedNames = <String, String>{};
      final mockClient = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com') {
          return http.Response(
            jsonEncode({'access_token': 'at', 'expires_in': 3600}),
            200,
          );
        }
        final id = req.url.pathSegments.last;
        final (:name) = renamePayload(req.body);
        patchedNames[id] = name;
        return http.Response(jsonEncode({'id': id, 'name': name}), 200);
      });

      final writeClient = DriveWriteClient.fromRcloneConfig(
        rcloneConfPath: confPath,
        httpClient: mockClient,
        retryDelay: (_) => Duration.zero,
      );
      final service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        rcloneConfPath: confPath,
        writeClient: writeClient,
      );
      await service.initialize();
      addTearDown(() async {
        writeClient.close();
        await service.dispose();
      });

      final inverse = await service.executeBulkRename(const [
        (fileId: 'v1', newName: 'Kyoto_01.mp4'),
        (fileId: 'v2', newName: 'Kyoto_02.mp4'),
      ]);

      expect(patchedNames, <String, String>{
        'v1': 'Kyoto_01.mp4',
        'v2': 'Kyoto_02.mp4',
      });

      final ftsHit = await service.queryFiles(
        const FileQuery(scope: LibraryScope.allVideos, searchQuery: 'Kyoto_01'),
      );
      expect(ftsHit.files.single.relPath, 'Trips/Kyoto_01.mp4');

      // 1-click undo.
      await service.executeBulkRename(inverse);
      final afterUndo = await service.queryFiles(
        const FileQuery(scope: LibraryScope.allVideos, sort: VideoSort.nameAsc),
      );
      expect(afterUndo.files.map((v) => v.name), <String>[
        'old_one.mp4',
        'old_two.mp4',
      ]);
      expect(afterUndo.files.first.relPath, 'Trips/old_one.mp4');
    });

    test('a Drive-confirmed rename stays in completedInverse when the local update fails', () async {
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
      db.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type) VALUES "
        "('v1', 'old_one.mp4', 'root_1', 'old_one.mp4', 1, 'video/mp4'), "
        "('v2', 'old_two.mp4', 'root_1', 'old_two.mp4', 1, 'video/mp4')",
      );
      db.close();

      final patchedNames = <String, String>{};
      var disposed = false;
      late final DriveLibraryServiceImpl service;
      final mockClient = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com') {
          return http.Response(
            jsonEncode({'access_token': 'at', 'expires_in': 3600}),
            200,
          );
        }
        final id = req.url.pathSegments.last;
        final (:name) = renamePayload(req.body);
        patchedNames[id] = name;
        if (patchedNames.length == 2) {
          // Drive takes the second rename, then the worker goes away before
          // the local row is updated.
          await service.dispose();
          disposed = true;
        }
        return http.Response(jsonEncode({'id': id, 'name': name}), 200);
      });

      final writeClient = DriveWriteClient.fromRcloneConfig(
        rcloneConfPath: confPath,
        httpClient: mockClient,
        retryDelay: (_) => Duration.zero,
      );
      service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        rcloneConfPath: confPath,
        writeClient: writeClient,
      );
      addTearDown(() async {
        writeClient.close();
        if (!disposed) await service.dispose();
      });
      await service.initialize();

      await expectLater(
        service.executeBulkRename(const [
          (fileId: 'v1', newName: 'Kyoto_01.mp4'),
          (fileId: 'v2', newName: 'Kyoto_02.mp4'),
        ]),
        throwsA(
          isA<BulkRenameException>().having(
            (e) => e.completedInverse,
            'completedInverse',
            const <({String fileId, String newName})>[
              (fileId: 'v2', newName: 'old_two.mp4'),
              (fileId: 'v1', newName: 'old_one.mp4'),
            ],
          ),
        ),
      );
      expect(patchedNames, <String, String>{
        'v1': 'Kyoto_01.mp4',
        'v2': 'Kyoto_02.mp4',
      });
    });

    test('a rename Drive rejects adds no undo entry', () async {
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
      db.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type) VALUES "
        "('v1', 'old_one.mp4', 'root_1', 'old_one.mp4', 1, 'video/mp4')",
      );
      db.close();

      final mockClient = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com') {
          return http.Response(
            jsonEncode({'access_token': 'at', 'expires_in': 3600}),
            200,
          );
        }
        return http.Response('{"error":{"message":"server_error"}}', 500);
      });
      final writeClient = DriveWriteClient.fromRcloneConfig(
        rcloneConfPath: confPath,
        httpClient: mockClient,
        retryDelay: (_) => Duration.zero,
      );
      final service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        rcloneConfPath: confPath,
        writeClient: writeClient,
      );
      addTearDown(() async {
        writeClient.close();
        await service.dispose();
      });
      await service.initialize();

      await expectLater(
        service.executeBulkRename(const [
          (fileId: 'v1', newName: 'Kyoto_01.mp4'),
        ]),
        throwsA(
          isA<BulkRenameException>().having(
            (e) => e.completedInverse,
            'completedInverse',
            isEmpty,
          ),
        ),
      );
    });

    test(
      'persists extended UiPreferences and tabs session JSON across launches',
      () async {
        final s1 = DriveLibraryServiceImpl(
          dbPath: dbPath,
          thumbsDirPath: thumbsDir,
          mountDirPath: tmp.path,
        );
        await s1.initialize();

        const prefs = UiPreferences(
          sidebarCollapsed: true,
          previewPanelOpen: true,
          previewPanelWidth: 360.0,
          foldersFirst: false,
          defaultSort: VideoSort.ratingDesc,
        );
        await s1.saveUiPreferences(prefs);
        await s1.saveTabsSessionJson('{"activeIndex":1,"tabs":[]}');
        await s1.dispose();

        final s2 = DriveLibraryServiceImpl(
          dbPath: dbPath,
          thumbsDirPath: thumbsDir,
          mountDirPath: tmp.path,
        );
        await s2.initialize();
        expect(await s2.getUiPreferences(), prefs);
        expect(await s2.getTabsSessionJson(), '{"activeIndex":1,"tabs":[]}');
        await s2.dispose();
      },
    );

    test(
      'FakeDriveLibraryService supports all Phase 6 methods and smart folders',
      () async {
        final fake = FakeDriveLibraryService();
        addTearDown(fake.dispose);

        await fake.setFileStarred('vid_root_4k', true);
        await fake.setFilesRating(const <String>['vid_root_4k'], 5);
        await fake.setFilesColorLabel(const <String>['vid_root_4k'], 'purple');
        await fake.setFilesTags(
          const <String>['vid_root_4k'],
          addTags: const <String>['Drone'],
        );

        final sf = await fake.saveSmartFolder(
          const SmartFolder(
            name: 'Starred Drone',
            rules: SmartFolderGroup(
              rules: <SmartFolderRule>[
                SmartFolderRule(
                  field: SmartRuleField.starred,
                  operator: SmartRuleOperator.isTrue,
                ),
                SmartFolderRule(
                  field: SmartRuleField.tag,
                  operator: SmartRuleOperator.equals,
                  value: 'Drone',
                ),
              ],
            ),
          ),
        );

        final sfRes = await fake.queryFiles(FileQuery(smartFolderId: sf.id));
        expect(sfRes.files.map((v) => v.id), <String>['vid_root_4k']);
        expect(sfRes.files.single.rating, 5);
        expect(sfRes.files.single.colorLabel, 'purple');
        expect(sfRes.files.single.tags, <String>['Drone']);

        fake.failSetFileStarred = true;
        await expectLater(
          fake.setFileStarred('vid_root_4k', false),
          throwsException,
        );
        final afterRollback = await fake.queryFiles(
          const FileQuery(scope: LibraryScope.favorites),
        );
        expect(afterRollback.files.map((v) => v.id), <String>['vid_root_4k']);
      },
    );
  });
}
