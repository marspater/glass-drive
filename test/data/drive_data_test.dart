import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/drive_sync_isolate.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/core/platform/path_utils.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:drive_glass/data/rclone_downloader.dart';
import 'package:drive_glass/data/smart_search_parser.dart';

void main() {
  group('rcloneSanitizeName, isValidJpegBytes & resolveLocalFilePathSync', () {
    test('replaces forward slashes with fullwidth solidus', () {
      expect(rcloneSanitizeName('normal_name.mp4'), 'normal_name.mp4');
      expect(
        rcloneSanitizeName('2026/01/clip.mov'),
        '2026\uFF0F01\uFF0Fclip.mov',
      );
    });

    test('validates JPEG header, EOI marker, and minimum size', () {
      final valid = <int>[
        0xFF,
        0xD8,
        ...List<int>.filled(210, 0x20),
        0xFF,
        0xD9,
      ];
      expect(isValidJpegBytes(valid), isTrue);

      final tooSmall = <int>[
        0xFF,
        0xD8,
        ...List<int>.filled(50, 0x20),
        0xFF,
        0xD9,
      ];
      expect(isValidJpegBytes(tooSmall), isFalse);

      final truncated = <int>[0xFF, 0xD8, ...List<int>.filled(250, 0x20)];
      expect(isValidJpegBytes(truncated), isFalse);

      final badHeader = <int>[
        0x00,
        0x00,
        ...List<int>.filled(250, 0x20),
        0xFF,
        0xD9,
      ];
      expect(isValidJpegBytes(badHeader), isFalse);
    });

    test('resolves exact, case-insensitive, and blocks path traversal', () {
      final tmp = Directory.systemTemp.createTempSync('dg_mount_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final sub = Directory(p.join(tmp.path, 'Trips'))..createSync();
      final vid = File(p.join(sub.path, 'Tokyo_4K.mp4'))
        ..writeAsStringSync('fake');

      expect(
        resolveLocalFilePathSync(tmp.path, 'Trips/Tokyo_4K.mp4'),
        vid.path,
      );
      expect(
        resolveLocalFilePathSync(tmp.path, 'Trips/tokyo_4k.mp4')?.toLowerCase(),
        vid.path.toLowerCase(),
      );
      expect(resolveLocalFilePathSync(tmp.path, '../etc/passwd'), isNull);
      expect(resolveLocalFilePathSync(tmp.path, '/etc/passwd'), isNull);
      expect(resolveLocalFilePathSync(tmp.path, ''), isNull);
      expect(resolveLocalFilePathSync(tmp.path, 'Trips/missing.mp4'), isNull);
    });
  });

  group('RcloneOAuthConfig & SyncErrorKind classification', () {
    test('parses [gdrive] and custom remote sections', () {
      const ini = '''
# rclone config
[workdrive]
type = drive
client_id = work_id
client_secret = work_sec
token = {"refresh_token":"1//work_ref"}

[gdrive]
type = drive
client_id = 12345.apps.googleusercontent.com
client_secret = sec_abc
scope = drive.readonly
token = {"access_token":"ya29.old","token_type":"Bearer","refresh_token":"1//0g_refresh","expiry":"2026-01-01T00:00:00Z"}
''';
      final cfg = RcloneOAuthConfig.parseIni(ini);
      expect(cfg.clientId, '12345.apps.googleusercontent.com');
      expect(cfg.clientSecret, 'sec_abc');
      expect(cfg.refreshToken, '1//0g_refresh');

      final workCfg = RcloneOAuthConfig.parseIni(ini, remoteName: 'workdrive');
      expect(workCfg.clientId, 'work_id');
      expect(workCfg.refreshToken, '1//work_ref');
    });

    test('throws FormatException when remote or refresh_token is missing', () {
      expect(
        () => RcloneOAuthConfig.parseIni('[other]\nkey = val\n'),
        throwsFormatException,
      );
      expect(
        () => RcloneOAuthConfig.parseIni(
          '[gdrive]\nclient_id = a\nclient_secret = b\ntoken = {"access_token":"x"}\n',
        ),
        throwsFormatException,
      );
    });

    test('classifies invalid_grant, offline, rateLimited, configMissing, sqliteBusy', () {
      expect(
        isInvalidGrantResponse(
          400,
          '{"error":"invalid_grant","error_description":"Token has been expired or revoked."}',
        ),
        isTrue,
      );
      expect(isInvalidGrantResponse(500, 'invalid_grant'), isFalse);

      final oauthErr = classifySyncError(
        const OAuthExpiredException('expired', remoteName: 'myremote'),
        remoteName: 'myremote',
      );
      expect(oauthErr.kind, SyncErrorKind.oauthExpired);
      expect(oauthErr.recoveryCommand, "rclone config reconnect 'myremote:'");

      expect(
        classifySyncError(const SocketException('Failed host lookup')).kind,
        SyncErrorKind.networkOffline,
      );
      expect(
        classifySyncError(const DriveRateLimitException('429')).kind,
        SyncErrorKind.rateLimited,
      );
      expect(
        classifySyncError(const ConfigMissingException('no conf')).kind,
        SyncErrorKind.configMissing,
      );
      expect(
        classifySyncError(
          SqliteException(extendedResultCode: 5, message: 'database is locked'),
        ).kind,
        SyncErrorKind.sqliteBusy,
      );
    });
  });

  group('SmartSearchParser', () {
    test('parses all smart search operators and phrases', () {
      final parsed = SmartSearchParser.parse(
        '4k portrait >10m size:<500mb in:Japan ext:mov year:2026 watched "tokyo drift" -teaser',
      );
      expect(parsed.resolutions, contains('4k'));
      expect(parsed.orientations, contains('portrait'));
      expect(parsed.minDurationMs, 10 * 60 * 1000);
      expect(parsed.maxSizeBytes, 500 * 1024 * 1024);
      expect(parsed.folderFilters, ['Japan']);
      expect(parsed.extensions, ['mov']);
      expect(parsed.years, ['2026']);
      expect(parsed.watchedFilter, isTrue);
      expect(parsed.exactPhrases, ['tokyo drift']);
      expect(parsed.negatedTerms, ['teaser']);
      expect(parsed.freeTerms, isEmpty);
      expect(parsed.matchedTerms, ['tokyo drift']);
    });

    test('parses dur:>30m, short, long, size:>1gb, unwatched, 1080p, 720p, hd, landscape', () {
      final p1 = SmartSearchParser.parse(
        '1080p landscape dur:>30m size:>1gb unwatched',
      );
      expect(p1.resolutions, contains('1080p'));
      expect(p1.orientations, contains('landscape'));
      expect(p1.minDurationMs, 30 * 60 * 1000);
      expect(p1.minSizeBytes, 1024 * 1024 * 1024);
      expect(p1.watchedFilter, isFalse);

      final p2 = SmartSearchParser.parse('short 720p');
      expect(p2.maxDurationMs, 5 * 60 * 1000);
      expect(p2.resolutions, contains('720p'));

      final p3 = SmartSearchParser.parse('long hd');
      expect(p3.minDurationMs, 20 * 60 * 1000);
      expect(p3.resolutions, contains('hd'));
    });
  });

  group('SQLite busy retry', () {
    test('retries SQLITE_BUSY and succeeds on subsequent attempt', () {
      var attempts = 0;
      final result = withSqliteBusyRetry<String>(
        () {
          attempts++;
          if (attempts < 3) {
            throw SqliteException(
              extendedResultCode: 5,
              message: 'database is locked',
            );
          }
          return 'ok';
        },
        maxAttempts: 4,
        baseDelayMs: 1,
      );
      expect(result, 'ok');
      expect(attempts, 3);
    });
  });

  group('parseRcloneJsonLogLine & RcloneDownloader concurrency/cancel/retry', () {
    test('parses rclone stats JSON line', () {
      const line =
          '{"time":"2026-11-26T20:13:28+01:00","level":"info","msg":"stats","stats":{"bytes":52428800,"totalBytes":104857600,"speed":10485760.5,"eta":5}}';
      final stats = parseRcloneJsonLogLine(line);
      expect(stats, isNotNull);
      expect(stats!.bytes, 52428800);
      expect(stats.totalBytes, 104857600);
      expect(stats.speedBytesPerSec, closeTo(10485760.5, 0.01));
      expect(stats.etaSeconds, 5);
    });

    test('handles null eta and ignores non-stats lines', () {
      const lineNullEta =
          '{"level":"info","stats":{"bytes":100,"totalBytes":100,"speed":0,"eta":null}}';
      final stats = parseRcloneJsonLogLine(lineNullEta);
      expect(stats, isNotNull);
      expect(stats!.etaSeconds, isNull);

      expect(parseRcloneJsonLogLine('{"level":"info","msg":"hello"}'), isNull);
      expect(parseRcloneJsonLogLine('plain text log'), isNull);
    });

    test(
      'enforces maxConcurrentDownloads, cancelDownload, and retryDownload',
      () async {
        final tmp = Directory.systemTemp.createTempSync('dg_dl_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final fakeRclone = File(p.join(tmp.path, 'fake_rclone.sh'))
          ..writeAsStringSync('#!/bin/sh\nsleep 2\nexit 0\n');
        Process.runSync('chmod', ['+x', fakeRclone.path]);

        final downloader = RcloneDownloader(
          downloadsDir: tmp.path,
          rcloneBin: fakeRclone.path,
          maxConcurrentDownloads: 1,
        );
        addTearDown(downloader.dispose);

        DriveFile makeVid(String id) => DriveFile(
          id: id,
          name: '$id.mp4',
          parentId: 'root',
          relPath: '$id.mp4',
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 1000,
          modifiedTime: '2026-11-01T00:00:00Z',
          durationMs: 1000,
          width: 1920,
          height: 1080,
          thumbStatus: 'ok',
          lastOpened: 0,
        );

        final v1 = makeVid('v1');
        final v2 = makeVid('v2');

        await downloader.startDownload(v1);
        await downloader.startDownload(v2);

        // v1 active, v2 queued
        expect(downloader.activeCount, 1);
        expect(downloader.queuedCount, 1);

        await downloader.cancelDownload('v1');
        final cancelledJob = downloader.currentDownloads.firstWhere(
          (j) => j.id == 'v1',
        );
        expect(cancelledJob.state, DownloadState.cancelled);

        // v2 should have been promoted from queue
        expect(downloader.queuedCount, 0);

        // retryDownload on cancelled v1 re-enqueues/starts it
        final retried = await downloader.retryDownload(v1);
        expect(retried.state, DownloadState.downloading);
      },
    );

    test('a restart right after cancel waits for the old rclone to exit and '
        'keeps its own state', () async {
      final tmp = Directory.systemTemp.createTempSync('dg_dl_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      // Takes 0.3 s to exit after SIGTERM, with a non-zero code.
      final fakeRclone = File(p.join(tmp.path, 'fake_rclone.sh'))
        ..writeAsStringSync(
          '#!/bin/sh\ntrap \'sleep 0.3; exit 1\' TERM\n'
          'sleep 3 &\nwait \$!\n',
        );
      Process.runSync('chmod', ['+x', fakeRclone.path]);
      final downloader = RcloneDownloader(
        downloadsDir: tmp.path,
        rcloneBin: fakeRclone.path,
        maxConcurrentDownloads: 1,
      );
      addTearDown(downloader.dispose);
      const v1 = DriveFile(
        id: 'v1',
        name: 'v1.mp4',
        parentId: 'root',
        relPath: 'v1.mp4',
        inMyDrive: true,
        mimeType: 'video/mp4',
        size: 1000,
        modifiedTime: '2026-11-01T00:00:00Z',
        durationMs: 1000,
        width: 1920,
        height: 1080,
        thumbStatus: 'ok',
        lastOpened: 0,
      );

      await downloader.startDownload(v1);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final cancelled = downloader.cancelDownload('v1');
      final again = await downloader.startDownload(v1);
      expect(again.state, DownloadState.downloading);
      expect(downloader.activeCount, 1);
      await cancelled;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final job = downloader.currentDownloads.single;
      expect(job.state, DownloadState.downloading);
      expect(downloader.activeCount, 1);
    });

    test(
      'never targets an existing local file or a path outside the folder',
      () async {
        final tmp = Directory.systemTemp.createTempSync('dg_dl_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final args = File(p.join(tmp.path, 'args.txt'));
        final fakeRclone = File(p.join(tmp.path, 'fake_rclone.sh'))
          ..writeAsStringSync(
            '#!/bin/sh\necho "\$@" >> "${args.path}"\nexit 0\n',
          );
        Process.runSync('chmod', ['+x', fakeRclone.path]);
        final dl = Directory(p.join(tmp.path, 'dl'))..createSync();
        File(p.join(dl.path, 'clip.mp4')).writeAsStringSync('mine');

        final downloader = RcloneDownloader(
          downloadsDir: dl.path,
          rcloneBin: fakeRclone.path,
        );
        addTearDown(downloader.dispose);
        DriveFile vid(String id, String name) => DriveFile(
          id: id,
          name: name,
          parentId: 'root',
          relPath: name,
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 1000,
          modifiedTime: '2026-11-01T00:00:00Z',
          durationMs: 1000,
          width: 1920,
          height: 1080,
          thumbStatus: 'ok',
          lastOpened: 0,
        );

        final taken = await downloader.startDownload(vid('a', 'clip.mp4'));
        expect(taken.destPath, p.join(dl.path, 'clip (2).mp4'));
        final escape = await downloader.startDownload(
          vid('b', '../../evil.mp4'),
        );
        expect(p.isWithin(dl.path, p.normalize(escape.destPath)), isTrue);

        for (
          var i = 0;
          i < 500 && !(args.existsSync() && args.lengthSync() > 0);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final line = args.readAsLinesSync().first;
        expect(line, contains('copyto'));
        expect(line, contains('--ignore-existing'));
        expect(File(p.join(dl.path, 'clip.mp4')).readAsStringSync(), 'mine');
      },
    );
  });

  group('LibraryDatabase FTS5, Smart Search, Ranking & Recent Searches', () {
    late Directory tempDir;
    late String dbPath;
    late String thumbsDir;
    late DriveLibraryServiceImpl service;

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('dg_db_');
      dbPath = p.join(tempDir.path, 'library.db');
      thumbsDir = p.join(tempDir.path, 'thumbs');
      Directory(thumbsDir).createSync();

      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);

      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
      db.execute(
        "INSERT INTO meta(key, value) VALUES('last_sync', '2026-11-26 19:00:00')",
      );

      db.execute('''
        INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time) VALUES
        ('f_travel', 'Trips', 'root_1', 'Trips', 1, '2026-10-01T00:00:00Z'),
        ('f_japan', 'Japan', 'f_travel', 'Trips/Japan', 1, '2026-10-02T00:00:00Z'),
        ('f_empty', 'EmptyFolder', 'root_1', 'EmptyFolder', 1, '2026-10-03T00:00:00Z')
      ''');

      db.execute('''
        INSERT INTO files(
          id, name, parent_id, rel_path, in_my_drive, mime_type, size,
          modified_time, duration_ms, width, height
        ) VALUES
        ('v1', 'Intro.mp4', 'root_1', 'Intro.mp4', 1, 'video/mp4', 1000, '2026-11-01T10:00:00Z', 10000, 1920, 1080),
        ('v2', 'Shibuya_Walk.mp4', 'f_japan', 'Trips/Japan/Shibuya_Walk.mp4', 1, 'video/mp4', 2000000000, '2026-11-03T10:00:00Z', 900000, 3840, 2160),
        ('v3', 'Kyoto_Night_Teaser.mov', 'f_japan', 'Trips/Japan/Kyoto_Night_Teaser.mov', 1, 'video/quicktime', 300000000, '2025-11-02T10:00:00Z', 120000, 1080, 1920),
        ('v4', 'Shared_Clip.mp4', 'other_root', '', 0, 'video/mp4', 2000, '2026-11-04T10:00:00Z', 20000, 1280, 720)
      ''');
      db.execute('''
        INSERT INTO file_local(file_id, thumb_status, last_opened) VALUES
        ('v1', 'ok', 0),
        ('v2', 'ok', 1700000000),
        ('v3', 'failed', 0),
        ('v4', 'none', 0)
      ''');
      db.close();

      File(p.join(thumbsDir, 'v1.jpg'))
          .writeAsBytesSync(List<int>.filled(300, 1));
      File(p.join(thumbsDir, 'v2.jpg'))
          .writeAsBytesSync(List<int>.filled(450, 2));

      service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: tempDir.path,
      );
      await service.initialize();
    });

    tearDown(() async {
      await service.dispose();
      tempDir.deleteSync(recursive: true);
    });

    test(
      'punctuation searches retain SQL order across large rank ties',
      () async {
        final db = openLibraryDatabase(dbPath);
        for (var i = 0; i < 70; i++) {
          final name = 'Artist - Song Tom & Jerry $i.mp4';
          db.execute(
            'INSERT INTO files(id,name,parent_id,rel_path,in_my_drive,mime_type,size) '
            'VALUES(?,?,?,?,1,?,?)',
            ['rank$i', name, 'root_1', name, 'video/mp4', i + 1],
          );
        }
        db.close();
        for (final text in ['artist - song', 'tom & jerry', '"Tom & Jerry"']) {
          final page = await service.queryFiles(
            FileQuery(
              scope: LibraryScope.allVideos,
              searchQuery: text,
              sort: VideoSort.sizeDesc,
            ),
          );
          expect(page.files.map((f) => f.size), [
            for (var i = 70; i > 0; i--) i,
          ]);
        }
      },
    );

    test(
      'getFolderTree builds nested tree and keeps folders with no videos',
      () async {
        final tree = await service.getFolderTree();
        expect(tree.rootId, 'root_1');
        expect(tree.rootDirectCount, 1);
        expect(tree.totalMyDrive, 3);
        expect(tree.totalShared, 1);
        expect(tree.totalRecent, 1);

        expect(tree.folders.map((f) => f.id), <String>['f_empty', 'f_travel']);
        expect(tree.folders.first.totalCount, 0);
        final trips = tree.folders.last;
        expect(trips.id, 'f_travel');
        expect(trips.totalCount, 2);
        expect(trips.children.first.id, 'f_japan');
      },
    );

    test(
      'FTS5 + smart operators + negation + searchAllDrive + fuzzy fallback',
      () async {
        // Smart operators: 4k + watched + size:>1gb
        final opRes = await service.queryFiles(
          const FileQuery(
            scope: LibraryScope.allVideos,
            searchQuery: '4k watched size:>1gb',
          ),
        );
        expect(opRes.files.map((v) => v.id), <String>['v2']);

        // Negation + folder + year
        final negRes = await service.queryFiles(
          const FileQuery(
            scope: LibraryScope.allVideos,
            searchQuery: 'in:Japan -Teaser year:2026',
          ),
        );
        expect(negRes.files.map((v) => v.id), <String>['v2']);

        // searchAllDrive from root folder finds v2 inside Trips/Japan
        final allDriveRes = await service.queryFiles(
          const FileQuery(searchQuery: 'Shibuya', searchAllDrive: true),
        );
        expect(allDriveRes.files.map((v) => v.id), <String>['v2']);
        expect(allDriveRes.matchedTerms, <String>['Shibuya']);

        // Fuzzy fallback for typo "Shbuya" -> matches Shibuya_Walk.mp4
        final fuzzyRes = await service.queryFiles(
          const FileQuery(scope: LibraryScope.allVideos, searchQuery: 'Shbuya'),
        );
        expect(fuzzyRes.files.map((v) => v.id), <String>['v2']);
      },
    );

    test('persists, deduplicates, and clears recent_searches', () async {
      expect(await service.getRecentSearches(), isEmpty);
      await service.saveRecentSearch('4k japan');
      await service.saveRecentSearch('portrait');
      await service.saveRecentSearch('4K Japan');
      expect(await service.getRecentSearches(), <String>[
        '4K Japan',
        'portrait',
      ]);

      await service.clearRecentSearches();
      expect(await service.getRecentSearches(), isEmpty);
    });

    test('FTS5 search resolves in <20ms across 5,000+ files', () async {
      final db = openLibraryDatabase(dbPath);
      db.execute('BEGIN IMMEDIATE;');
      final stmt = db.prepare('''
        INSERT INTO files(
          id, name, parent_id, rel_path, in_my_drive, mime_type, size,
          modified_time, duration_ms, width, height
        ) VALUES(?, ?, 'f_japan', ?, 1, 'video/mp4', 100000, '2026-11-01T00:00:00Z', 60000, 1920, 1080)
      ''');
      for (var i = 0; i < 5000; i++) {
        final name = i == 2500 ? 'Tokyo_Special_Target.mp4' : 'Clip_$i.mp4';
        stmt.execute(['bulk_$i', name, 'Trips/Japan/$name']);
      }
      stmt.close();
      db.execute('COMMIT;');
      db.close();

      final res = await service.queryFiles(
        const FileQuery(
          scope: LibraryScope.allVideos,
          searchQuery: 'Tokyo_Special',
        ),
      );
      expect(res.files.map((v) => v.id), <String>['bulk_2500']);
      expect(res.queryElapsedMs, lessThan(20));
    });

    test(
      'default query returns all rows past 5,000 without truncation',
      () async {
        final db = openLibraryDatabase(dbPath);
        db.execute('BEGIN IMMEDIATE;');
        final stmt = db.prepare('''
        INSERT INTO files(
          id, name, parent_id, rel_path, in_my_drive, mime_type, size,
          modified_time, duration_ms, width, height
        ) VALUES(?, ?, 'f_japan', ?, 1, 'video/mp4', 100000, '2026-11-01T00:00:00Z', 60000, 1920, 1080)
      ''');
        for (var i = 0; i < 5500; i++) {
          final name = 'Clip_$i.mp4';
          stmt.execute(['bulk_$i', name, 'Trips/Japan/$name']);
        }
        stmt.close();
        db.execute('COMMIT;');
        db.close();

        final res = await service.queryFiles(
          const FileQuery(scope: LibraryScope.allVideos),
        );
        expect(res.total, greaterThan(5000));
        expect(res.files.length, res.total);
      },
    );

    group('scopes', () {
      Future<List<String>> ids(FileQuery q) async =>
          <String>[for (final v in (await service.queryFiles(q)).files) v.id]
            ..sort();

      void seedExtra() {
        final db = openLibraryDatabase(dbPath);
        db.execute("""
          INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type,
                            starred, trashed) VALUES
          ('img1', 'Photo.jpg', 'root_1', 'Photo.jpg', 1, 'image/jpeg', 1, 0),
          ('doc1', 'Notes.pdf', 'root_1', 'Notes.pdf', 1, 'application/pdf', 0, 0),
          ('old1', 'Old.mp4', 'root_1', 'Old.mp4', 1, 'video/mp4', 1, 1),
          ('old2', 'Old.png', 'root_1', 'Old.png', 1, 'image/png', 0, 1),
          ('sh_img', 'Shared.png', 'other_root', '', 0, 'image/png', 0, 0)
        """);
        db.execute("UPDATE files SET starred = 1 WHERE id = 'v1'");
        db.close();
      }

      test(
        'root breadcrumb says Home for Home and All Files for All files',
        () async {
          final home = await service.queryFiles(const FileQuery());
          expect(home.breadcrumbs.single.name, 'Home');
          final all = await service.queryFiles(
            const FileQuery(scope: LibraryScope.allFiles),
          );
          expect(all.breadcrumbs.single.name, 'All Files');
        },
      );

      test('Home and All files show all live My Drive types; Videos is videos only', () async {
        seedExtra();
        expect(await ids(const FileQuery()), <String>['doc1', 'img1', 'v1']);
        expect(
          await ids(const FileQuery(kind: FileKindFilter.images)),
          <String>['img1'],
        );
        expect(
          await ids(const FileQuery(scope: LibraryScope.allVideos)),
          <String>['v1', 'v2', 'v3'],
        );
        expect(
          await ids(const FileQuery(scope: LibraryScope.allFiles, limit: 100)),
          <String>['doc1', 'img1', 'v1'],
        );
        expect(
          await ids(
            const FileQuery(scope: LibraryScope.allFiles, folderId: 'f_japan'),
          ),
          <String>['v2', 'v3'],
        );
      });

      test('favorites, trash and shared scopes', () async {
        seedExtra();
        expect(
          await ids(const FileQuery(scope: LibraryScope.favorites)),
          <String>['img1', 'v1'],
        );
        expect(await ids(const FileQuery(scope: LibraryScope.trash)), <String>[
          'old1',
          'old2',
        ]);
        expect(
          await ids(const FileQuery(scope: LibraryScope.sharedWebOnly)),
          <String>['sh_img', 'v4'],
        );
        final r = await service.queryFiles(
          const FileQuery(scope: LibraryScope.favorites),
        );
        expect(r.files.firstWhere((v) => v.id == 'v1').starred, isTrue);
      });

      test('search stays inside the scope and ignores trash', () async {
        seedExtra();
        expect(
          await ids(
            const FileQuery(scope: LibraryScope.allFiles, searchQuery: 'Old'),
          ),
          isEmpty,
        );
        expect(
          await ids(
            const FileQuery(scope: LibraryScope.trash, searchQuery: 'Old'),
          ),
          <String>['old1', 'old2'],
        );
        // Video-only filters do not match non-videos.
        expect(
          await ids(
            const FileQuery(scope: LibraryScope.allFiles, searchQuery: '4k'),
          ),
          <String>['v2'],
        );
      });

      test(
        'trashed folders are hidden and subfolder cards keep empty folders',
        () async {
          final db = openLibraryDatabase(dbPath);
          db.execute("UPDATE folders SET trashed = 1 WHERE id = 'f_japan'");
          db.close();
          final tree = await service.getFolderTree();
          expect(tree.folders.map((f) => f.id), <String>[
            'f_empty',
            'f_travel',
          ]);
          expect(tree.folders.last.children, isEmpty);
          final home = await service.queryFiles(const FileQuery());
          expect(home.subfolders.map((s) => s.id), <String>[
            'f_empty',
            'f_travel',
          ]);
          expect(home.subfolders.first.videoCount, 0);
        },
      );
    });
  });
}
