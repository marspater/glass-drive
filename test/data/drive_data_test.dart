import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/path_utils.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:drive_glass/data/rclone_downloader.dart';

void main() {
  group('rcloneSanitizeName & resolveLocalVideoPathSync', () {
    test('replaces forward slashes with fullwidth solidus', () {
      expect(rcloneSanitizeName('normal_name.mp4'), 'normal_name.mp4');
      expect(rcloneSanitizeName('2026/01/clip.mov'), '2026\uFF0F01\uFF0Fclip.mov');
    });

    test('resolves exact, case-insensitive, and blocks path traversal', () {
      final tmp = Directory.systemTemp.createTempSync('dg_mount_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final sub = Directory(p.join(tmp.path, 'Trips'))..createSync();
      final vid = File(p.join(sub.path, 'Tokyo_4K.mp4'))
        ..writeAsStringSync('fake');

      expect(
        resolveLocalVideoPathSync(tmp.path, 'Trips/Tokyo_4K.mp4'),
        vid.path,
      );
      expect(
        resolveLocalVideoPathSync(tmp.path, 'Trips/tokyo_4k.mp4')?.toLowerCase(),
        vid.path.toLowerCase(),
      );
      expect(resolveLocalVideoPathSync(tmp.path, '../etc/passwd'), isNull);
      expect(resolveLocalVideoPathSync(tmp.path, '/etc/passwd'), isNull);
      expect(resolveLocalVideoPathSync(tmp.path, ''), isNull);
      expect(
        resolveLocalVideoPathSync(tmp.path, 'Trips/missing.mp4'),
        isNull,
      );
    });
  });

  group('RcloneOAuthConfig.parseIni', () {
    test('parses [gdrive] client_id, client_secret, and refresh_token', () {
      const ini = '''
# rclone config
[other]
type = local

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
    });

    test('throws FormatException when [gdrive] or refresh_token is missing', () {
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
  });

  group('parseRcloneJsonLogLine', () {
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
  });

  group('LibraryDatabase & DriveLibraryServiceImpl', () {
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

      // Folders:
      // root_1 -> f_travel (Trips) -> f_japan (Japan)
      // root_1 -> f_empty (EmptyFolder) -- should be pruned from folder tree
      db.execute('''
        INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time) VALUES
        ('f_travel', 'Trips', 'root_1', 'Trips', 1, '2026-10-01T00:00:00Z'),
        ('f_japan', 'Japan', 'f_travel', 'Trips/Japan', 1, '2026-10-02T00:00:00Z'),
        ('f_empty', 'EmptyFolder', 'root_1', 'EmptyFolder', 1, '2026-10-03T00:00:00Z')
      ''');

      // Videos:
      // v1 in root_1, v2 & v3 in f_japan, v4 in shared (in_my_drive = 0)
      db.execute('''
        INSERT INTO videos(
          id, name, parent_id, rel_path, in_my_drive, mime_type, size,
          modified_time, duration_ms, width, height, thumb_status, last_opened
        ) VALUES
        ('v1', 'Intro.mp4', 'root_1', 'Intro.mp4', 1, 'video/mp4', 1000, '2026-11-01T10:00:00Z', 10000, 1920, 1080, 'ok', 0),
        ('v2', 'Shibuya_Walk.mp4', 'f_japan', 'Trips/Japan/Shibuya_Walk.mp4', 1, 'video/mp4', 5000, '2026-11-03T10:00:00Z', 60000, 3840, 2160, 'ok', 1700000000),
        ('v3', 'Kyoto_Night.mov', 'f_japan', 'Trips/Japan/Kyoto_Night.mov', 1, 'video/quicktime', 3000, '2026-11-02T10:00:00Z', 30000, 1080, 1920, 'failed', 0),
        ('v4', 'Shared_Clip.mp4', 'other_root', '', 0, 'video/mp4', 2000, '2026-11-04T10:00:00Z', 20000, 1280, 720, 'none', 0)
      ''');
      db.close();

      File(p.join(thumbsDir, 'v1.jpg')).writeAsBytesSync(List.filled(300, 1));
      File(p.join(thumbsDir, 'v2.jpg')).writeAsBytesSync(List.filled(450, 2));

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

    test('getFolderTree builds nested tree and prunes empty folders', () async {
      final tree = await service.getFolderTree();
      expect(tree.rootId, 'root_1');
      expect(tree.rootDirectCount, 1);
      expect(tree.totalMyDrive, 3);
      expect(tree.totalShared, 1);
      expect(tree.totalRecent, 1);

      expect(tree.folders.length, 1);
      final trips = tree.folders.first;
      expect(trips.id, 'f_travel');
      expect(trips.directCount, 0);
      expect(trips.totalCount, 2);
      expect(trips.children.length, 1);
      expect(trips.children.first.id, 'f_japan');
      expect(trips.children.first.directCount, 2);
      expect(trips.children.first.totalCount, 2);
    });

    test('queryVideos handles scopes, subfolders, breadcrumbs, search, and all sorts', () async {
      // Root My Drive (non-recursive) -> v1 + subfolder Trips
      final rootRes = await service.queryVideos(const VideoQuery());
      expect(rootRes.breadcrumbs.map((b) => b.name), ['My Drive']);
      expect(rootRes.videos.map((v) => v.id), ['v1']);
      expect(rootRes.subfolders.length, 1);
      expect(rootRes.subfolders.first.id, 'f_travel');
      expect(rootRes.subfolders.first.videoCount, 2);
      expect(rootRes.subfolders.first.previewVideoIds, ['v2']);

      // Recursive inside Trips -> v2, v3
      final recRes = await service.queryVideos(
        const VideoQuery(folderId: 'f_travel', recursive: true),
      );
      expect(recRes.breadcrumbs.map((b) => b.name), ['My Drive', 'Trips']);
      expect(recRes.subfolders, isEmpty);
      expect(recRes.videos.map((v) => v.id), ['v2', 'v3']);

      // Multi-token search across name and rel_path
      final searchRes = await service.queryVideos(
        const VideoQuery(scope: LibraryScope.allVideos, searchQuery: 'Japan Shibuya'),
      );
      expect(searchRes.videos.map((v) => v.id), ['v2']);

      // Shared Web Only
      final sharedRes = await service.queryVideos(
        const VideoQuery(scope: LibraryScope.sharedWebOnly),
      );
      expect(sharedRes.videos.map((v) => v.id), ['v4']);

      // Recently Watched + markVideoOpened
      await service.markVideoOpened('v1');
      final recentRes = await service.queryVideos(
        const VideoQuery(scope: LibraryScope.recentlyWatched),
      );
      expect(recentRes.videos.first.id, 'v1');
      expect(recentRes.videos.length, 2);

      // All 10 VideoSort options execute cleanly
      for (final sort in VideoSort.values) {
        final sorted = await service.queryVideos(
          VideoQuery(scope: LibraryScope.allVideos, sort: sort),
        );
        expect(sorted.videos.length, 3);
      }
    });

    test('getLibraryStats reports DB and disk thumbnail metrics', () async {
      final stats = await service.getLibraryStats();
      expect(stats.totalVideos, 4);
      expect(stats.myDriveVideos, 3);
      expect(stats.sharedOnlyVideos, 1);
      expect(stats.thumbsOk, 2);
      expect(stats.thumbsFailed, 1);
      expect(stats.thumbsNone, 1);
      expect(stats.thumbFiles, 2);
      expect(stats.thumbDiskBytes, 750);
      expect(stats.lastSync, '2026-11-26 19:00:00');
    });
  });
}
