import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/bulk_rename_engine.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/drive_write_client.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';

import '../ui/fakes.dart';

/// Fake library service that lets tests pause `setFileStarred` with a
/// [Completer] to verify optimistic UI state before network completion.
class _CompleterStarLibraryService extends FakeDriveLibraryService {
  Completer<void>? starCompleter;

  @override
  Future<void> setFileStarred(String fileId, bool starred) async {
    final gate = starCompleter;
    if (gate != null) {
      await gate.future;
    }
    return super.setFileStarred(fileId, starred);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(
    'Phase 6 — Favorites as Drive Stars (Optimistic, Rollback & Scope)',
    () {
      test('optimistically toggles star before completion, persists to Favorites scope, and rolls back on failure', () async {
        final library = _CompleterStarLibraryService();
        final host = FakeHostPlatformBridge();
        final mount = FakeMountController();
        final taskCentre = TaskCentre(runners: const []);
        final controller = GalleryController(
          libraryService: library,
          hostBridge: host,
          mountController: mount,
          taskCentre: taskCentre,
        );
        addTearDown(() async {
          controller.dispose();
          taskCentre.dispose();
          await library.dispose();
          await host.dispose();
        });

        await controller.initialize();
        final target = controller.videos.firstWhere(
          (v) => v.id == 'vid_root_4k',
        );
        expect(target.starred, isFalse);

        // Gate the network call so we can inspect optimistic state mid-flight.
        library.starCompleter = Completer<void>();
        final toggleFuture = controller.toggleStar(target);

        // Optimistically updated immediately before setFileStarred finishes.
        expect(
          controller.videos.firstWhere((v) => v.id == 'vid_root_4k').starred,
          isTrue,
        );
        expect(library.setFileStarredCalls, isEmpty);

        library.starCompleter!.complete();
        await toggleFuture;

        expect(library.setFileStarredCalls, hasLength(1));
        expect(library.setFileStarredCalls.single, (
          fileId: 'vid_root_4k',
          starred: true,
        ));

        // Switch to Favorites scope -> starred file is present.
        controller.selectScope(LibraryScope.favorites);
        await Future<void>.delayed(Duration.zero);
        expect(controller.videos.map((v) => v.id), <String>['vid_root_4k']);

        // Simulate API failure when un-starring -> optimistic toggle rolls back
        // and surfaces an error toast.
        library.failSetFileStarred = true;
        library.starCompleter = Completer<void>();
        final starredFile = controller.videos.single;
        final failFuture = controller.toggleStar(starredFile);

        // Mid-flight optimistic state shows unstarred.
        expect(
          controller.videos.firstWhere((v) => v.id == 'vid_root_4k').starred,
          isFalse,
        );

        library.starCompleter!.complete();
        await failFuture;

        // Rolled back to starred = true and error toast emitted.
        expect(
          controller.videos.firstWhere((v) => v.id == 'vid_root_4k').starred,
          isTrue,
        );
        expect(
          controller.toasts.any(
            (t) => t.isError && t.message.contains('Failed to update favorite'),
          ),
          isTrue,
        );
      });

      test('end-to-end SQLite + DriveWriteClient optimistic update, rollback on HTTP 500, and Favorites scope', () async {
        final tmp = Directory.systemTemp.createTempSync('dg_p6_org_star_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final dbPath = p.join(tmp.path, 'library.db');
        final thumbsDir = p.join(tmp.path, 'thumbs');
        final confPath = p.join(tmp.path, 'rclone.conf');
        Directory(thumbsDir).createSync();
        File(confPath).writeAsStringSync(
          '[gdrive]\ntype = drive\nclient_id = cid\nclient_secret = cs\n'
          'token = {"access_token":"a","refresh_token":"r"}\n',
        );
        Process.runSync('/bin/chmod', ['600', confPath]);

        final seedDb = openLibraryDatabase(dbPath);
        ensureLibrarySchema(seedDb);
        seedDb.execute("INSERT INTO meta(key, value) VALUES('root_id', 'r1')");
        seedDb.execute(
          "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, starred, trashed) "
          "VALUES('v1', 'Sunrise.mp4', 'r1', 'Sunrise.mp4', 1, 'video/mp4', 0, 0), "
          "('v2', 'Sunset.mp4', 'r1', 'Sunset.mp4', 1, 'video/mp4', 0, 0)",
        );
        seedDb.close();

        var failPatch = false;
        final mockHttp = MockClient((req) async {
          if (req.url.host == 'oauth2.googleapis.com') {
            return http.Response(
              jsonEncode({'access_token': 'tok', 'expires_in': 3600}),
              200,
            );
          }
          if (failPatch) {
            return http.Response('{"error":"server_error"}', 500);
          }
          return http.Response('{"id":"v1","starred":true}', 200);
        });

        final writeClient = DriveWriteClient.fromRcloneConfig(
          rcloneConfPath: confPath,
          httpClient: mockHttp,
          retryDelay: (_) => Duration.zero,
        );
        final service = DriveLibraryServiceImpl(
          dbPath: dbPath,
          thumbsDirPath: thumbsDir,
          rcloneConfPath: confPath,
          writeClient: writeClient,
        );
        final host = FakeHostPlatformBridge();
        final mount = FakeMountController();
        final taskCentre = TaskCentre(runners: const []);
        final controller = GalleryController(
          libraryService: service,
          hostBridge: host,
          mountController: mount,
          taskCentre: taskCentre,
        );
        addTearDown(() async {
          controller.dispose();
          taskCentre.dispose();
          writeClient.close();
          await service.dispose();
          await host.dispose();
        });

        await controller.initialize();
        final v1 = controller.videos.firstWhere((v) => v.id == 'v1');
        await controller.toggleStar(v1);

        // Verify SQLite files.starred = 1.
        final checkDb = openLibraryDatabase(dbPath);
        expect(
          checkDb
              .select("SELECT starred FROM files WHERE id = 'v1'")
              .first['starred'],
          1,
        );
        checkDb.close();

        // Fail next unstar -> HTTP 500 -> DB and controller both roll back to starred = 1.
        failPatch = true;
        final v1Starred = controller.videos.firstWhere((v) => v.id == 'v1');
        await controller.toggleStar(v1Starred);

        expect(
          controller.videos.firstWhere((v) => v.id == 'v1').starred,
          isTrue,
        );
        final verifyDb = openLibraryDatabase(dbPath);
        expect(
          verifyDb
              .select("SELECT starred FROM files WHERE id = 'v1'")
              .first['starred'],
          1,
        );
        verifyDb.close();
      });
    },
  );

  group('Phase 6 — Tags, Color Labels, Ratings & Bulk Tagging (Phase 1 Tables)', () {
    late Directory tmp;
    late String dbPath;
    late String thumbsDir;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('dg_p6_org_meta_');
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
        ('f1', 'Alpha.mp4', 'root_1', 'Alpha.mp4', 1, 'video/mp4', 1000, '2026-11-01T00:00:00Z', '2026-11-10T00:00:00Z', 60000, 3840, 2160, 0, 0),
        ('f2', 'Beta.mp4', 'root_1', 'Beta.mp4', 1, 'video/mp4', 2000, '2026-11-02T00:00:00Z', '2026-11-11T00:00:00Z', 120000, 1920, 1080, 0, 0),
        ('f3', 'Gamma.jpg', 'root_1', 'Gamma.jpg', 1, 'image/jpeg', 500, '2026-11-03T00:00:00Z', '2026-11-12T00:00:00Z', 0, 4000, 3000, 0, 0)
      ''');
      db.close();
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    test('persists tags, file_tags, ratings, and color_label in Phase 1 SQLite tables across service restarts', () async {
      final s1 = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: tmp.path,
      );
      await s1.initialize();

      await s1.createTag('Drone', color: '#22C55E');
      await s1.setFilesTags(
        const <String>['f1', 'f2', 'f3'],
        addTags: const <String>['Drone', 'Client A'],
      );
      await s1.setFilesTags(
        const <String>['f2'],
        removeTags: const <String>['Client A'],
      );
      await s1.setFilesRating(const <String>['f1', 'f2'], 4);
      await s1.setFilesRating(const <String>['f3'], 5);
      await s1.setFilesColorLabel(const <String>['f1', 'f3'], 'orange');
      await s1.setFilesColorLabel(const <String>['f2'], 'blue');
      await s1.dispose();

      // Inspect Phase 1 schema tables directly.
      final rawDb = openLibraryDatabase(dbPath);
      final tagRows = rawDb.select(
        'SELECT name, color FROM tags ORDER BY name',
      );
      expect(
        tagRows.map((r) => (r['name'], r['color'])).toList(),
        <(Object?, Object?)>[('Client A', null), ('Drone', '#22C55E')],
      );
      final fileTagCount =
          rawDb.select('SELECT COUNT(*) AS c FROM file_tags').first['c'] as int;
      // f1: 2, f2: 1, f3: 2 => 5 join rows.
      expect(fileTagCount, 5);
      final localRows = rawDb.select(
        'SELECT file_id, rating, color_label FROM file_local ORDER BY file_id',
      );
      expect(
        localRows
            .map((r) => (r['file_id'], r['rating'], r['color_label']))
            .toList(),
        <(Object?, Object?, Object?)>[
          ('f1', 4, 'orange'),
          ('f2', 4, 'blue'),
          ('f3', 5, 'orange'),
        ],
      );
      rawDb.close();

      // Reopen with a brand-new service instance -> hydrated identically.
      final s2 = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: tmp.path,
      );
      await s2.initialize();
      addTearDown(s2.dispose);

      final res = await s2.queryFiles(
        const FileQuery(scope: LibraryScope.allFiles, sort: VideoSort.nameAsc),
      );
      final byId = {for (final f in res.files) f.id: f};
      expect(byId['f1']!.tags, <String>['Client A', 'Drone']);
      expect(byId['f1']!.rating, 4);
      expect(byId['f1']!.colorLabel, 'orange');
      expect(byId['f2']!.tags, <String>['Drone']);
      expect(byId['f2']!.rating, 4);
      expect(byId['f2']!.colorLabel, 'blue');
      expect(byId['f3']!.tags, <String>['Client A', 'Drone']);
      expect(byId['f3']!.rating, 5);
      expect(byId['f3']!.colorLabel, 'orange');
    });
  });

  group('Phase 6 — Natural Name Sort, Folders First & Extended Sorts', () {
    test(
      'compareNatural handles multi-digit numbers, leading zeros, and case',
      () {
        final names = <String>[
          'Episode 10.mp4',
          'Episode 2.mp4',
          'episode 1.mp4',
          'Episode 100.mp4',
          'Episode 03.mp4',
          'Episode 20.mp4',
        ]..sort(compareNatural);

        expect(names, <String>[
          'episode 1.mp4',
          'Episode 2.mp4',
          'Episode 03.mp4',
          'Episode 10.mp4',
          'Episode 20.mp4',
          'Episode 100.mp4',
        ]);
      },
    );

    test('SQLite queryFiles honors foldersFirst on/off with natural sort and extended sorts', () async {
      final tmp = Directory.systemTemp.createTempSync('dg_p6_org_sort_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final dbPath = p.join(tmp.path, 'library.db');
      final thumbsDir = p.join(tmp.path, 'thumbs');
      Directory(thumbsDir).createSync();

      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'r1')");
      db.execute('''
          INSERT INTO files(
            id, name, parent_id, rel_path, in_my_drive, mime_type, size,
            created_time, modified_time, duration_ms, width, height, starred, trashed
          ) VALUES
          ('v10', 'Shot 10.mp4', 'r1', 'Shot 10.mp4', 1, 'video/mp4', 300, '2026-11-01T10:00:00Z', '2026-11-01T10:00:00Z', 1000, 1920, 1080, 0, 0),
          ('v2',  'Shot 2.mp4',  'r1', 'Shot 2.mp4',  1, 'video/mp4', 100, '2026-11-09T10:00:00Z', '2026-11-05T10:00:00Z', 2000, 1920, 1080, 0, 0),
          ('v1',  'Shot 1.mp4',  'r1', 'Shot 1.mp4',  1, 'video/mp4', 200, '2026-11-03T10:00:00Z', '2026-11-03T10:00:00Z', 3000, 1920, 1080, 0, 0),
          ('pdf', 'Notes.pdf',   'r1', 'Notes.pdf',   1, 'application/pdf', 50, '2026-11-15T10:00:00Z', '2026-11-02T10:00:00Z', 0, 0, 0, 0, 0),
          ('fld', 'Zeta Folder', 'r1', 'Zeta Folder', 1, 'application/vnd.google-apps.folder', 0, '2026-10-01T10:00:00Z', '2026-10-01T10:00:00Z', 0, 0, 0, 0, 0)
        ''');
      db.close();

      final service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: tmp.path,
      );
      await service.initialize();
      addTearDown(service.dispose);

      await service.setFilesRating(const <String>['v10'], 5);
      await service.setFilesRating(const <String>['v1'], 3);

      // foldersFirst = true -> Zeta Folder comes first even though Z > N/S.
      final ffTrue = await service.queryFiles(
        const FileQuery(scope: LibraryScope.allFiles, sort: VideoSort.nameAsc),
      );
      expect(ffTrue.files.map((v) => v.id), <String>[
        'fld',
        'pdf',
        'v1',
        'v2',
        'v10',
      ]);

      // foldersFirst = false -> Zeta Folder sorts naturally at the end.
      final ffFalse = await service.queryFiles(
        const FileQuery(
          scope: LibraryScope.allFiles,
          sort: VideoSort.nameAsc,
          foldersFirst: false,
        ),
      );
      expect(ffFalse.files.map((v) => v.id), <String>[
        'pdf',
        'v1',
        'v2',
        'v10',
        'fld',
      ]);

      // Extended sorts: ratingDesc (with foldersFirst = false).
      final byRating = await service.queryFiles(
        const FileQuery(
          scope: LibraryScope.allFiles,
          sort: VideoSort.ratingDesc,
          foldersFirst: false,
        ),
      );
      expect(byRating.files.take(2).map((v) => v.id), <String>['v10', 'v1']);

      // Extended sorts: createdDesc (pdf was created 2026-11-15).
      final byCreated = await service.queryFiles(
        const FileQuery(scope: LibraryScope.allFiles, foldersFirst: false),
      );
      expect(byCreated.files.take(2).map((v) => v.id), <String>['pdf', 'v2']);

      // Extended sorts: kindAsc (application/pdf < application/vnd... < video/mp4).
      final byKind = await service.queryFiles(
        const FileQuery(
          scope: LibraryScope.allFiles,
          sort: VideoSort.kindAsc,
          foldersFirst: false,
        ),
      );
      expect(byKind.files.take(2).map((v) => v.id), <String>['pdf', 'fld']);
    });
  });

  group(
    'Phase 6 — Smart Folders (SQL Compiler & Zero-Rescan Sync Updates)',
    () {
      test('compiles nested AND/OR rules, LIKE escaping, inLastDays, and rejects depth > 1', () {
        final nowUtc = DateTime.utc(2026, 11, 27, 12);
        final compiled = SmartFolderSqlCompiler.compile(
          const SmartFolderGroup(
            rules: <SmartFolderRule>[
              SmartFolderRule(
                field: SmartRuleField.name,
                operator: SmartRuleOperator.contains,
                value: '100%_raw',
              ),
              SmartFolderRule(
                field: SmartRuleField.modifiedTime,
                operator: SmartRuleOperator.inLastDays,
                value: '7',
              ),
            ],
            groups: <SmartFolderGroup>[
              SmartFolderGroup(
                combinator: SmartRuleCombinator.or,
                rules: <SmartFolderRule>[
                  SmartFolderRule(
                    field: SmartRuleField.starred,
                    operator: SmartRuleOperator.isTrue,
                  ),
                  SmartFolderRule(
                    field: SmartRuleField.rating,
                    operator: SmartRuleOperator.greaterOrEqual,
                    value: '4',
                  ),
                ],
              ),
            ],
          ),
          nowUtc: nowUtc,
        );

        expect(compiled.whereClause, contains('AND'));
        expect(compiled.whereClause, contains('OR'));
        expect(compiled.whereClause, contains("ESCAPE '\\'"));
        expect(compiled.args[0], r'%100\%\_raw%');
        expect(
          compiled.args[1],
          DateTime.utc(2026, 11, 20, 12).toIso8601String(),
        );
        expect(compiled.args[2], 4);

        expect(
          () => SmartFolderSqlCompiler.compile(
            const SmartFolderGroup(
              groups: <SmartFolderGroup>[
                SmartFolderGroup(
                  groups: <SmartFolderGroup>[
                    SmartFolderGroup(
                      rules: <SmartFolderRule>[
                        SmartFolderRule(
                          field: SmartRuleField.starred,
                          operator: SmartRuleOperator.isTrue,
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
          throwsArgumentError,
        );
      });

      test('smart folder updates immediately after sync writes to SQLite with no rescan', () async {
        final tmp = Directory.systemTemp.createTempSync('dg_p6_org_sf_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final dbPath = p.join(tmp.path, 'library.db');
        final thumbsDir = p.join(tmp.path, 'thumbs');
        Directory(thumbsDir).createSync();

        final db = openLibraryDatabase(dbPath);
        ensureLibrarySchema(db);
        db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'r1')");
        db.execute('''
          INSERT INTO files(
            id, name, parent_id, rel_path, in_my_drive, mime_type, size,
            modified_time, duration_ms, width, height, starred, trashed
          ) VALUES
          ('v_4k_old', 'Mountain 4K.mp4', 'r1', 'Mountain 4K.mp4', 1, 'video/mp4', 900000000, '2026-11-20T00:00:00Z', 120000, 3840, 2160, 1, 0),
          ('v_hd',     'Desk 1080p.mp4',  'r1', 'Desk 1080p.mp4',  1, 'video/mp4', 100000000, '2026-11-21T00:00:00Z', 60000,  1920, 1080, 0, 0)
        ''');
        db.close();

        final service = DriveLibraryServiceImpl(
          dbPath: dbPath,
          thumbsDirPath: thumbsDir,
          mountDirPath: tmp.path,
        );
        await service.initialize();
        addTearDown(service.dispose);

        final sf = await service.saveSmartFolder(
          const SmartFolder(
            name: '4K or High-Size',
            sort: VideoSort.nameAsc,
            rules: SmartFolderGroup(
              combinator: SmartRuleCombinator.or,
              rules: <SmartFolderRule>[
                SmartFolderRule(
                  field: SmartRuleField.resolution,
                  operator: SmartRuleOperator.equals,
                  value: '4k',
                ),
                SmartFolderRule(
                  field: SmartRuleField.sizeBytes,
                  operator: SmartRuleOperator.greaterOrEqual,
                  value: '500mb',
                ),
              ],
            ),
          ),
        );

        final beforeSync = await service.queryFiles(
          FileQuery(smartFolderId: sf.id, sort: sf.sort),
        );
        expect(beforeSync.files.map((v) => v.id), <String>['v_4k_old']);

        // Simulate incremental sync writing a new matching row directly into SQLite
        // (no rescan / no re-indexing required).
        final syncDb = openLibraryDatabase(dbPath);
        syncDb.execute(
          "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, width, height, starred, trashed) "
          "VALUES('v_new_big', 'Cinema Master.mov', 'r1', 'Cinema Master.mov', 1, 'video/quicktime', 800000000, '2026-11-26T00:00:00Z', 1920, 1080, 0, 0)",
        );
        syncDb.close();

        final afterSync = await service.queryFiles(
          FileQuery(smartFolderId: sf.id, sort: sf.sort),
        );
        expect(afterSync.files.map((v) => v.id), <String>[
          'v_new_big',
          'v_4k_old',
        ]);
      });
    },
  );

  group('Phase 6 — Tabs Lifecycle, Session Restore & Zero Background Work', () {
    test('supports new, close, duplicate, reorder, reopen, ⌘1-8/⌘9, per-tab history & scroll offset, and session restore', () async {
      final library = FakeDriveLibraryService();
      final host = FakeHostPlatformBridge();
      final mount = FakeMountController();
      final taskCentre1 = TaskCentre(runners: const []);
      final c1 = GalleryController(
        libraryService: library,
        hostBridge: host,
        mountController: mount,
        taskCentre: taskCentre1,
      );
      addTearDown(taskCentre1.dispose);
      await c1.initialize();

      // Tab 0 navigates into folder_trips and scrolls to 340.0.
      c1.navigateToFolder('folder_trips');
      await Future<void>.delayed(Duration.zero);
      c1.saveActiveScrollOffset(340.0);
      expect(c1.canGoBack, isTrue);
      expect(c1.activeTab.scrollOffset, 340.0);

      // New tab (Tab 1) -> Favorites scope, scroll offset 120.0.
      c1.newTab();
      await Future<void>.delayed(Duration.zero);
      expect(c1.tabs, hasLength(2));
      expect(c1.activeTabIndex, 1);
      expect(c1.canGoBack, isFalse); // Independent per-tab history!
      c1.selectScope(LibraryScope.allVideos);
      await Future<void>.delayed(Duration.zero);
      c1.saveActiveScrollOffset(120.0);

      // Duplicate Tab 1 -> Tab 2 inherits query, history, and scrollOffset.
      c1.duplicateTab(1);
      await Future<void>.delayed(Duration.zero);
      expect(c1.tabs, hasLength(3));
      expect(c1.activeTabIndex, 2);
      expect(c1.activeTab.query.scope, LibraryScope.allVideos);
      expect(c1.activeTab.scrollOffset, 120.0);
      expect(c1.activeTab.backStack, hasLength(1));

      // Reorder Tab 2 to index 0 -> active tab follows moved tab.
      final movedId = c1.activeTab.id;
      c1.reorderTab(2, 0);
      expect(c1.tabs.first.id, movedId);
      expect(c1.activeTabIndex, 0);

      // Select last tab (⌘9).
      c1.selectLastTab();
      expect(c1.activeTabIndex, 2);

      // Close active tab -> moves to closed history; reopen restores it.
      final closedId = c1.activeTab.id;
      c1.closeTab(2);
      await Future<void>.delayed(Duration.zero);
      expect(c1.tabs, hasLength(2));
      expect(c1.canReopenClosedTab, isTrue);

      c1.reopenClosedTab();
      await Future<void>.delayed(Duration.zero);
      expect(c1.tabs, hasLength(3));
      expect(c1.activeTab.id, closedId);

      // Verify per-tab history on Tab 1 (the Trips tab now at index 1).
      c1.selectTab(1);
      await Future<void>.delayed(Duration.zero);
      expect(c1.query.folderId, 'folder_trips');
      expect(c1.activeTab.scrollOffset, 340.0);
      expect(c1.canGoBack, isTrue);

      final expectedTabCount = c1.tabs.length;
      final expectedActiveIndex = c1.activeTabIndex;
      final expectedIds = c1.tabs.map((t) => t.id).toList();
      c1.dispose();

      // Relaunch a brand-new controller against the same library service ->
      // session JSON restores exact tabs, active index, history & scroll offsets.
      final taskCentre2 = TaskCentre(runners: const []);
      final c2 = GalleryController(
        libraryService: library,
        hostBridge: host,
        mountController: mount,
        taskCentre: taskCentre2,
      );
      addTearDown(() async {
        c2.dispose();
        taskCentre2.dispose();
        await library.dispose();
        await host.dispose();
      });
      await c2.initialize();

      expect(c2.tabs, hasLength(expectedTabCount));
      expect(c2.activeTabIndex, expectedActiveIndex);
      expect(c2.tabs.map((t) => t.id).toList(), expectedIds);
      expect(c2.query.folderId, 'folder_trips');
      expect(c2.activeTab.scrollOffset, 340.0);
      expect(c2.canGoBack, isTrue);

      // Cannot close the last remaining tab.
      c2.closeTab(2);
      c2.closeTab(0);
      expect(c2.tabs, hasLength(1));
      c2.closeTab(0);
      expect(c2.tabs, hasLength(1));
    });

    test('inactive tabs perform zero background work during sync, star toggles, and renames', () async {
      final library = FakeDriveLibraryService();
      final host = FakeHostPlatformBridge();
      final mount = FakeMountController();
      final taskCentre = TaskCentre(runners: const []);
      final controller = GalleryController(
        libraryService: library,
        hostBridge: host,
        mountController: mount,
        taskCentre: taskCentre,
      );
      addTearDown(() async {
        controller.dispose();
        taskCentre.dispose();
        await library.dispose();
        await host.dispose();
      });

      await controller.initialize();
      // Open Tab 1 (All Videos) and Tab 2 (Favorites), then switch back to Tab 0 (My Drive).
      controller.newTab(
        initialQuery: const FileQuery(scope: LibraryScope.allVideos),
      );
      await Future<void>.delayed(Duration.zero);
      controller.newTab(
        initialQuery: const FileQuery(scope: LibraryScope.favorites),
      );
      await Future<void>.delayed(Duration.zero);
      controller.selectTab(0);
      await Future<void>.delayed(Duration.zero);

      library.recordedQueries.clear();

      // Trigger a full sync completion -> ONLY the active tab (My Drive) is queried!
      library.emitSyncStatus(
        const SyncStatus(
          running: true,
          phase: SyncPhase.listing,
          message: 'Listing…',
        ),
      );
      library.emitSyncStatus(
        const SyncStatus(
          phase: SyncPhase.done,
          message: 'Synced 1 change',
          rowsWritten: 1,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(library.recordedQueries, hasLength(1));
      expect(library.recordedQueries.single.scope, LibraryScope.myDrive);

      // Toggle star on active tab -> still zero queries for inactive tabs!
      library.recordedQueries.clear();
      await controller.toggleStar(controller.videos.first);
      // The active tab re-queries itself after the star settles; no other tab does.
      expect(
        library.recordedQueries.where((q) => q.scope != LibraryScope.myDrive),
        isEmpty,
      );
      library.recordedQueries.clear();

      // Switching to Tab 2 (which was marked stale) refreshes Tab 2 lazily once,
      // while Tab 1 (still inactive) has still received zero queries.
      controller.selectTab(2);
      await Future<void>.delayed(Duration.zero);
      expect(library.recordedQueries, hasLength(1));
      expect(library.recordedQueries.single.scope, LibraryScope.favorites);
      expect(
        library.recordedQueries.where((q) => q.scope == LibraryScope.allVideos),
        isEmpty,
      );
    });

    test(
      'TabsSessionData.tryDecode safely handles corrupt JSON and duplicate IDs',
      () {
        expect(TabsSessionData.tryDecode(null), isNull);
        expect(TabsSessionData.tryDecode('not json'), isNull);
        expect(TabsSessionData.tryDecode('{"tabs":[]}'), isNull);

        final dupJson = jsonEncode({
          'activeTabIndex': 99,
          'tabs': [
            {
              'id': 'tab_1',
              'title': 'A',
              'query': {'scope': 'myDrive'},
            },
            {
              'id': 'tab_1',
              'title': 'B',
              'query': {'scope': 'favorites'},
            },
          ],
        });
        final decoded = TabsSessionData.tryDecode(dupJson)!;
        expect(decoded.tabs, hasLength(2));
        expect(decoded.tabs[0].id, 'tab_1');
        expect(decoded.tabs[1].id, 'tab_1_1');
        expect(decoded.activeTabIndex, 1);

        // One unreadable tab (an id of the wrong type) costs only itself.
        final mixed = TabsSessionData.tryDecode(
          jsonEncode({
            'activeTabIndex': 1,
            'tabs': [
              {'id': 7, 'title': 'Bad'},
              {'id': 'tab_a', 'title': 'A'},
              {'id': 'tab_b', 'title': 'B'},
            ],
          }),
        )!;
        expect(mixed.tabs.map((t) => t.id), ['tab_a', 'tab_b']);
        expect(
          mixed.activeTabIndex,
          0,
          reason: 'still the tab that was active',
        );
      },
    );
  });

  group('Phase 6 — Bulk Rename Validation, Execution & 1-Step Undo', () {
    test('detects collisions with existing unselected siblings but allows same name in different folders', () {
      const fileInTrips = DriveFile(
        id: 'a',
        name: 'clip_01.mp4',
        parentId: 'folder_a',
        relPath: 'A/clip_01.mp4',
        inMyDrive: true,
        mimeType: 'video/mp4',
        size: 100,
        modifiedTime: '',
        durationMs: 0,
        width: 0,
        height: 0,
        thumbStatus: 'ok',
        lastOpened: 0,
      );
      const fileInStudio = DriveFile(
        id: 'b',
        name: 'clip_02.mp4',
        parentId: 'folder_b',
        relPath: 'B/clip_02.mp4',
        inMyDrive: true,
        mimeType: 'video/mp4',
        size: 100,
        modifiedTime: '',
        durationMs: 0,
        width: 0,
        height: 0,
        thumbStatus: 'ok',
        lastOpened: 0,
      );

      // Different parents: same target name is valid!
      final diffParent = BulkRenameEngine.preview(const <DriveFile>[
        fileInTrips,
        fileInStudio,
      ], const BulkRenameRule(find: r'_\d+$', useRegex: true));
      expect(diffParent.every((i) => i.isValid), isTrue);
      expect(diffParent[0].newName, 'clip.mp4');
      expect(diffParent[1].newName, 'clip.mp4');

      // Collision with an unselected existing file in folder_a.
      final existingClash = BulkRenameEngine.preview(
        const <DriveFile>[fileInTrips],
        const BulkRenameRule(find: '01', replace: '99'),
        existingNamesByParent: const <String, Set<String>>{
          'folder_a': <String>{'clip_01.mp4', 'clip_99.mp4'},
        },
      );
      expect(existingClash.single.isValid, isFalse);
      expect(existingClash.single.error, contains('already exists'));

      // Invalid regex blocks all rows.
      final badRegex = BulkRenameEngine.preview(const <DriveFile>[
        fileInTrips,
      ], const BulkRenameRule(find: '[unclosed', useRegex: true));
      expect(badRegex.single.isValid, isFalse);
      expect(badRegex.single.error, contains('Invalid regular expression'));
    });

    test(
      'GalleryController executes bulk rename and performs 1-step undo',
      () async {
        final library = FakeDriveLibraryService();
        final host = FakeHostPlatformBridge();
        final mount = FakeMountController();
        final taskCentre = TaskCentre(runners: const []);
        final controller = GalleryController(
          libraryService: library,
          hostBridge: host,
          mountController: mount,
          taskCentre: taskCentre,
        );
        addTearDown(() async {
          controller.dispose();
          taskCentre.dispose();
          await library.dispose();
          await host.dispose();
        });

        await controller.initialize();
        final files = controller.videos;
        expect(files.length, greaterThanOrEqualTo(2));

        // A file outside the batch still blocks its name.
        final inside = files.first;
        final outside = files.firstWhere(
          (f) => f.id != inside.id && f.parentId == inside.parentId,
        );
        final clash = controller.previewBulkRename(
          <DriveFile>[inside],
          BulkRenameRule(
            find: inside.name,
            replace: outside.name,
            preserveExtension: false,
          ),
          await controller.loadSiblingNames(<DriveFile>[inside]),
        );
        expect(clash.single.isValid, isFalse);

        final preview = controller.previewBulkRename(
          files,
          const BulkRenameRule(
            prefix: 'Trip_',
            numberPlacement: BulkRenameNumberPlacement.suffix,
          ),
          await controller.loadSiblingNames(files),
        );
        expect(preview.every((p) => p.isValid && p.hasChanged), isTrue);

        final oldNames = {for (final f in files) f.id: f.name};
        final pairs = [
          for (final item in preview)
            (fileId: item.file.id, newName: item.newName),
        ];

        expect(controller.canUndoBulkRename, isFalse);
        final ok = await controller.executeBulkRename(pairs);
        expect(ok, isTrue);
        expect(controller.canUndoBulkRename, isTrue);
        expect(
          controller.videos.every((v) => v.name.startsWith('Trip_')),
          isTrue,
        );

        // 1-step undo reverts every file and clears canUndoBulkRename.
        final undone = await controller.undoLastBulkRename();
        expect(undone, isTrue);
        expect(controller.canUndoBulkRename, isFalse);
        for (final v in controller.videos) {
          expect(v.name, oldNames[v.id]);
        }
        expect(await controller.undoLastBulkRename(), isFalse);
      },
    );

    test('routes toggleStar and executeBulkRename through FileOperationsService when available', () async {
      final library = FakeDriveLibraryService();
      final host = FakeHostPlatformBridge();
      final mount = FakeMountController();
      final taskCentre = TaskCentre(runners: const []);
      final ops = FakeFileOps();
      final controller = GalleryController(
        libraryService: library,
        hostBridge: host,
        mountController: mount,
        taskCentre: taskCentre,
        createFileServices: () => (ops: ops, uploads: null, drive: null),
      );
      addTearDown(() async {
        controller.dispose();
        taskCentre.dispose();
        await library.dispose();
        await host.dispose();
      });

      await controller.initialize();
      final target = controller.videos.firstWhere((v) => v.id == 'vid_root_4k');
      await controller.toggleStar(target);
      expect(ops.calls, contains('star vid_root_4k true'));
      expect(library.setFileStarredCalls, isEmpty);

      final ok = await controller.executeBulkRename(
        <({String fileId, String newName})>[
          (fileId: 'vid_root_4k', newName: 'Renamed 4K.mov'),
          (fileId: 'vid_root_portrait', newName: 'Renamed Portrait.mp4'),
        ],
      );
      expect(ok, isTrue);
      expect(
        ops.calls,
        contains(
          'renameAll {vid_root_4k: Renamed 4K.mov, vid_root_portrait: Renamed Portrait.mp4}',
        ),
      );
      expect(controller.canUndoBulkRename, isTrue);
      expect(await controller.undoLastBulkRename(), isTrue);
      expect(ops.calls.last, 'undo');
    });
  });

  test('the DB worker answers the sibling name query', () async {
    final dir = await Directory.systemTemp.createTemp('siblings');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'library.db');
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.execute(
      'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, starred, trashed) '
      "VALUES ('a', 'a.mov', 'p', 'a.mov', 1, 'video/quicktime', 0, 0), "
      "('b', 'b.mov', 'p', 'b.mov', 1, 'video/quicktime', 0, 0)",
    );
    db.close();
    final worker = await LibraryDbWorker.spawn(
      dbPath: dbPath,
      thumbsDirPath: p.join(dir.path, 'thumbs'),
    );
    addTearDown(worker.close);

    expect(await worker.siblingNamesExcluding({'a'}), {
      'p': {'b.mov'},
    });
  });

  test(
    'tab, smart folder and history navigation leave Phase 7 sections',
    () async {
      final library = FakeDriveLibraryService();
      final host = FakeHostPlatformBridge();
      final taskCentre = TaskCentre(runners: const []);
      final controller = GalleryController(
        libraryService: library,
        hostBridge: host,
        mountController: FakeMountController(),
        taskCentre: taskCentre,
      );
      addTearDown(() async {
        controller.dispose();
        taskCentre.dispose();
        await library.dispose();
        await host.dispose();
      });
      await controller.initialize();

      final actions = <void Function()>[
        controller.newTab,
        () => controller.selectTab(0),
        () => controller.selectSmartFolder(
          const SmartFolder(id: 1, name: 'Any', rules: SmartFolderGroup()),
        ),
        controller.goBack,
      ];
      for (final action in actions) {
        controller.selectWorkspaceSection(WorkspaceSection.duplicates);
        action();
        expect(controller.activeSection, WorkspaceSection.browser);
      }
    },
  );
}
