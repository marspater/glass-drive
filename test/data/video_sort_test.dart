import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../ui/fakes.dart';

void main() {
  test('saved Newest/Oldest keep their names; new keys round-trip', () {
    expect(VideoSort.fromApiKey('modified_desc'), VideoSort.createdDesc);
    expect(VideoSort.fromApiKey('modified_asc'), VideoSort.createdAsc);
    expect(VideoSort.fromApiKey(null), VideoSort.createdDesc);
    for (final s in VideoSort.values) {
      expect(VideoSort.fromApiKey(s.apiKey), s);
    }
    expect(VideoSort.createdDesc.label, 'Newest');
    expect(const UiPreferences().defaultSort, VideoSort.createdDesc);
  });

  test(
    'Newest is the latest added to Drive, not the latest modified',
    () async {
      final tmp = Directory.systemTemp.createTempSync('dg_sort_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final dbPath = p.join(tmp.path, 'library.db');
      final db = openLibraryDatabase(dbPath);
      addTearDown(db.close);
      ensureLibrarySchema(db);
      // An old Mac file uploaded today; a file edited yesterday, added in May;
      // an old row without created_time.
      upsertFiles(db, [
        {
          'id': 'uploaded',
          'name': 'Uploaded.mp4',
          'mime_type': 'video/mp4',
          'in_my_drive': 1,
          'created_time': '2026-11-29T12:00:00Z',
          'modified_time': '2020-01-01T00:00:00Z',
        },
        {
          'id': 'edited',
          'name': 'Edited.mp4',
          'mime_type': 'video/mp4',
          'in_my_drive': 1,
          'created_time': '2026-05-01T00:00:00Z',
          'modified_time': '2026-11-28T00:00:00Z',
        },
        {
          'id': 'legacy',
          'name': 'Legacy.mp4',
          'mime_type': 'video/mp4',
          'in_my_drive': 1,
          'modified_time': '2026-06-01T00:00:00Z',
        },
      ]);
      final svc = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
        mountDirPath: p.join(tmp.path, 'mount'),
        hostBridge: FakeHostPlatformBridge(),
      );
      await svc.initialize();
      addTearDown(svc.dispose);

      Future<List<String>> order(VideoSort sort) async => (await svc.queryFiles(
        FileQuery(
          scope: LibraryScope.allVideos,
          sort: sort,
          foldersFirst: false,
        ),
      )).files.map((f) => f.id).toList();

      expect(await order(VideoSort.createdDesc), [
        'uploaded',
        'legacy',
        'edited',
      ]);
      expect(await order(VideoSort.createdAsc), [
        'edited',
        'legacy',
        'uploaded',
      ]);
      expect(await order(VideoSort.modifiedDesc), [
        'edited',
        'legacy',
        'uploaded',
      ]);
    },
  );

  test('Added, Length and Quality filters match their rows', () async {
    final tmp = Directory.systemTemp.createTempSync('dg_filter_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final dbPath = p.join(tmp.path, 'library.db');
    final db = openLibraryDatabase(dbPath);
    addTearDown(db.close);
    ensureLibrarySchema(db);
    Map<String, Object?> row(
      String id, {
      required String added,
      required int minutes,
      required int w,
      required int h,
    }) => {
      'id': id,
      'name': '$id.mp4',
      'mime_type': 'video/mp4',
      'in_my_drive': 1,
      'created_time': added,
      'modified_time': '2020-01-01T00:00:00Z',
      'duration_ms': minutes * 60000,
      'width': w,
      'height': h,
    };
    upsertFiles(db, [
      row(
        'clip',
        added: '2026-11-29T10:00:00.500Z',
        minutes: 3,
        w: 3840,
        h: 2160,
      ),
      row('film', added: '2026-01-01T00:00:00Z', minutes: 95, w: 1920, h: 1080),
      row('show', added: '2026-11-20T00:00:00Z', minutes: 25, w: 1280, h: 720),
      row('old', added: '2025-05-01T00:00:00Z', minutes: 8, w: 640, h: 480),
    ]);
    final svc = DriveLibraryServiceImpl(
      dbPath: dbPath,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
      mountDirPath: p.join(tmp.path, 'mount'),
      hostBridge: FakeHostPlatformBridge(),
    );
    await svc.initialize();
    addTearDown(svc.dispose);

    Future<Set<String>> ids(FileQuery q) async =>
        (await svc.queryFiles(q)).files.map((f) => f.id).toSet();
    const all = FileQuery(scope: LibraryScope.allVideos);

    expect(await ids(all.copyWith(addedAfter: DateTime.utc(2026, 11, 29))), {
      'clip',
    });
    // Inclusive, and by instant: a fractional second is not "earlier".
    final at10 = DateTime.utc(2026, 11, 29, 10);
    expect(await ids(all.copyWith(addedAfter: at10)), {'clip'});
    expect(
      await ids(all.copyWith(addedAfter: at10.add(const Duration(seconds: 1)))),
      isEmpty,
    );
    expect(await ids(all.copyWith(duration: DurationFilter.short)), {'clip'});
    expect(await ids(all.copyWith(duration: DurationFilter.medium)), {'old'});
    expect(await ids(all.copyWith(duration: DurationFilter.long)), {'show'});
    expect(await ids(all.copyWith(duration: DurationFilter.feature)), {'film'});
    expect(await ids(all.copyWith(quality: QualityFilter.uhd)), {'clip'});
    expect(await ids(all.copyWith(quality: QualityFilter.fullHd)), {'film'});
    expect(await ids(all.copyWith(quality: QualityFilter.hd)), {'show'});
    expect(await ids(all.copyWith(quality: QualityFilter.sd)), {'old'});
    // The Dart predicates (used off the database) agree with the SQL.
    for (final f in (await svc.queryFiles(all)).files) {
      for (final q in QualityFilter.values) {
        expect(
          q.matches(f),
          (await ids(all.copyWith(quality: q))).contains(f.id),
          reason: '${f.id} / $q',
        );
      }
    }
  });

  test(
    'combined filters apply before count and paging on every path',
    () async {
      final tmp = Directory.systemTemp.createTempSync('dg_filter_combo_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final dbPath = p.join(tmp.path, 'library.db');
      final db = openLibraryDatabase(dbPath);
      addTearDown(db.close);
      ensureLibrarySchema(db);
      Map<String, Object?> row(String id, String added, int minutes, int h) => {
        'id': id,
        'name': 'sunset-$id.mp4',
        'mime_type': 'video/mp4',
        'in_my_drive': 1,
        'created_time': added,
        'modified_time': '2020-01-01T00:00:00Z',
        'duration_ms': minutes * 60000,
        'width': h * 16 ~/ 9,
        'height': h,
      };
      // Only "z" passes all three; every other row fails exactly one filter
      // and sorts ahead of "z" by name and by length.
      upsertFiles(db, [
        row('a', '2026-11-25T00:00:00Z', 30, 720), // too long
        row('b', '2026-11-25T00:00:00Z', 4, 480), // SD
        row('c', '2026-10-01T00:00:00Z', 4, 720), // added before T
        row('z', '2026-11-25T00:00:00Z', 3, 720),
      ]);
      final svc = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
        mountDirPath: p.join(tmp.path, 'mount'),
        hostBridge: FakeHostPlatformBridge(),
      );
      await svc.initialize();
      addTearDown(svc.dispose);

      final q = FileQuery(
        scope: LibraryScope.allVideos,
        addedAfter: DateTime.utc(2026, 11, 10),
        duration: DurationFilter.short,
        quality: QualityFilter.hd,
        limit: 1,
      );
      for (final (label, query) in [
        ('SQL sort', q.copyWith(sort: VideoSort.durationDesc)),
        ('natural name sort', q.copyWith(sort: VideoSort.nameAsc)),
        ('FTS search', q.copyWith(searchQuery: 'sunset')),
        ('fuzzy search', q.copyWith(searchQuery: 'sunsit')),
      ]) {
        final r = await svc.queryFiles(query);
        expect(r.files.map((f) => f.id), ['z'], reason: label);
        expect(r.total, 1, reason: label);
      }
      // The typo really reaches the fuzzy fallback: unfiltered, it finds all.
      final loose = await svc.queryFiles(
        const FileQuery(scope: LibraryScope.allVideos, searchQuery: 'sunsit'),
      );
      expect(loose.total, 4);
    },
  );

  test(
    'a name-sorted page is the same order the whole set would give',
    () async {
      final tmp = Directory.systemTemp.createTempSync('dg_natpage_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final dbPath = p.join(tmp.path, 'library.db');
      final db = openLibraryDatabase(dbPath);
      addTearDown(db.close);
      ensureLibrarySchema(db);
      // Names whose natural order differs from their string order.
      const names = <String>[
        'clip 10.mp4',
        'clip 2.mp4',
        'clip 1.mp4',
        'clip 3.mp4',
        'clip 20.mp4',
        'clip 4.mp4',
        'clip 5.mp4',
        'clip 6.mp4',
        'clip 7.mp4',
        'clip 8.mp4',
        'clip 9.mp4',
        'clip 11.mp4',
      ];
      upsertFiles(db, [
        for (final (index, name) in names.indexed)
          {
            'id': 'f$index',
            'name': name,
            'mime_type': 'video/mp4',
            'in_my_drive': 1,
            'modified_time': '2026-11-01T00:00:00Z',
          },
      ]);
      final svc = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
        mountDirPath: p.join(tmp.path, 'mount'),
        hostBridge: FakeHostPlatformBridge(),
      );
      await svc.initialize();
      addTearDown(svc.dispose);

      Future<List<String>> page(int offset, int limit) async {
        final result = await svc.queryFiles(
          FileQuery(
            scope: LibraryScope.allVideos,
            sort: VideoSort.nameAsc,
            foldersFirst: false,
            offset: offset,
            limit: limit,
          ),
        );
        expect(
          result.total,
          names.length,
          reason: 'the total is the match set',
        );
        return result.files.map((file) => file.name).toList();
      }

      final whole = await page(0, names.length);
      expect(whole.take(3), ['clip 1.mp4', 'clip 2.mp4', 'clip 3.mp4']);
      expect(await page(0, 5), whole.sublist(0, 5));
      expect(await page(5, 5), whole.sublist(5, 10));
      expect(await page(10, 5), whole.sublist(10));
    },
  );
}
