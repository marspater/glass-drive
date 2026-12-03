import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LibraryDatabase lib;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_filters_');
    final dbPath = p.join(tmp.path, 'library.db');
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root')");
    db.execute('''
      INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time, trashed) VALUES
      ('docs', 'Docs', 'root', 'Docs', 1, '2026-01-01T00:00:00Z', 0),
      ('deep', 'Deep', 'docs', 'Docs/Deep', 1, '2026-01-01T00:00:00Z', 0),
      ('gone', 'Gone', 'root', 'Gone', 1, '2026-01-01T00:00:00Z', 1),
      ('gone_in', 'Inner', 'gone', 'Gone/Inner', 1, '2026-01-01T00:00:00Z', 1)
    ''');
    db.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed) VALUES
      ('vid', 'a.mp4', 'root', 'a.mp4', 1, 'video/mp4', 10, '2026-11-20T10:00:00Z', 0),
      ('img', 'b.jpg', 'root', 'b.jpg', 1, 'image/jpeg', 20, '2026-11-01T10:00:00Z', 0),
      ('aud', 'c.mp3', 'docs', 'Docs/c.mp3', 1, 'audio/mpeg', 30, '2026-02-01T10:00:00Z', 0),
      ('pdf', 'd.pdf', 'docs', 'Docs/d.pdf', 1, 'application/pdf', 40, '2026-03-01T10:00:00Z', 0),
      ('txt', 'e.txt', 'deep', 'Docs/Deep/e.txt', 1, 'text/plain', 50, '2026-04-01T10:00:00Z', 0),
      ('gdoc', 'f', 'deep', 'Docs/Deep/f', 1, 'application/vnd.google-apps.document', 0, '2026-05-01T10:00:00Z', 0),
      ('old', 'g.mp4', 'gone', 'Gone/g.mp4', 1, 'video/mp4', 60, '2026-06-01T10:00:00Z', 1)
    ''');
    db.close();
    lib = LibraryDatabase(
      dbPath: dbPath,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
    )..initialize();
  });

  tearDown(() {
    lib.close();
    tmp.deleteSync(recursive: true);
  });

  List<String> ids(FileQuery q) =>
      <String>[for (final f in lib.queryFiles(q).files) f.id]..sort();

  const all = FileQuery(scope: LibraryScope.allFiles, recursive: true);

  test('same-named sibling folders keep their own totals', () {
    // Drive allows two "Trips" in one folder; both get rel_path 'Trips'.
    lib.database.execute('''
      INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time, trashed) VALUES
      ('t1', 'Trips', 'root', 'Trips', 1, '2026-01-01T00:00:00Z', 0),
      ('t2', 'Trips', 'root', 'Trips', 1, '2026-01-01T00:00:00Z', 0),
      ('t2_in', 'Inner', 't2', 'Trips/Inner', 1, '2026-01-01T00:00:00Z', 0)
    ''');
    lib.database.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed) VALUES
      ('t1_a', 'x.mp4', 't1', 'Trips/x.mp4', 1, 'video/mp4', 100, '2026-11-20T10:00:00Z', 0),
      ('t2_a', 'y.mp4', 't2', 'Trips/y.mp4', 1, 'video/mp4', 200, '2026-11-20T10:00:00Z', 0),
      ('t2_b', 'z.mp4', 't2_in', 'Trips/Inner/z.mp4', 1, 'video/mp4', 50, '2026-11-20T10:00:00Z', 0)
    ''');
    final root = lib.queryFiles(const FileQuery(scope: LibraryScope.allFiles));
    final byId = {for (final s in root.subfolders) s.id: s};
    expect(byId['t1']!.totalBytes, 100);
    expect(byId['t1']!.videoCount, 1);
    expect(byId['t2']!.totalBytes, 250);
    expect(byId['t2']!.videoCount, 2);
  });

  test('recursive view walks the folder by id, not by rel_path', () {
    lib.database.execute('''
      INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time, trashed) VALUES
      ('t1', 'Trips', 'root', 'Trips', 1, '2026-01-01T00:00:00Z', 0),
      ('t2', 'Trips', 'root', 'Trips', 1, '2026-01-01T00:00:00Z', 0)
    ''');
    // 'moved' went into Deep locally: parent_id is new, rel_path is not yet.
    lib.database.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed) VALUES
      ('t1_a', 'x.mp4', 't1', 'Trips/x.mp4', 1, 'video/mp4', 1, '2026-11-20T10:00:00Z', 0),
      ('t2_a', 'y.mp4', 't2', 'Trips/y.mp4', 1, 'video/mp4', 1, '2026-11-20T10:00:00Z', 0),
      ('moved', 'm.mp4', 'deep', 'm.mp4', 1, 'video/mp4', 1, '2026-11-20T10:00:00Z', 0),
      ('lost', 'l.mp4', 'no_row', 'Docs/Lost/l.mp4', 1, 'video/mp4', 1, '2026-11-20T10:00:00Z', 0)
    ''');
    expect(ids(all.copyWith(folderId: 't1')), ['t1_a']);
    expect(ids(all.copyWith(folderId: 'docs')), [
      'aud',
      'gdoc',
      'lost',
      'moved',
      'pdf',
      'txt',
    ]);
  });

  test('All Drive search from Home reaches files outside My Drive', () {
    lib.database.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed) VALUES
      ('shared', 'holiday.mp4', 'elsewhere', '', 0, 'video/mp4', 1, '2026-11-20T10:00:00Z', 0),
      ('mine', 'holiday2.mp4', 'root', 'holiday2.mp4', 1, 'video/mp4', 1, '2026-11-20T10:00:00Z', 0)
    ''');
    const q = FileQuery(searchQuery: 'holiday');
    expect(ids(q), ['mine']);
    expect(ids(q.copyWith(searchAllDrive: true)), ['mine', 'shared']);
    expect(
      ids(q.copyWith(scope: LibraryScope.allFiles, searchAllDrive: true)),
      ['mine', 'shared'],
    );
  });

  test('a typo still matches next to a one- or two-letter word', () {
    lib.database.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed) VALUES
      ('shib', '01 shibuya.mp4', 'root', '01 shibuya.mp4', 1, 'video/mp4', 1, '2026-11-20T10:00:00Z', 0),
      ('shib2', '02 shibuya.mp4', 'root', '02 shibuya.mp4', 1, 'video/mp4', 1, '2026-11-20T10:00:00Z', 0)
    ''');
    expect(ids(const FileQuery(searchQuery: '01 shibya')), ['shib']);
  });

  test('rating comparisons: a maximum never matches unrated files', () {
    lib.database.execute(
      "INSERT INTO file_local(file_id, rating) VALUES ('vid', 2), ('img', 4)",
    );
    expect(ids(all.copyWith(searchQuery: 'rating:<3')), ['vid']);
    expect(ids(all.copyWith(searchQuery: 'rating:<=4')), ['img', 'vid']);
    expect(ids(all.copyWith(searchQuery: 'rating:>2')), ['img']);
    expect(ids(all.copyWith(searchQuery: 'rating:>2 rating:<4')), isEmpty);
  });

  test('kind filter', () {
    expect(ids(all.copyWith(kind: FileKindFilter.videos)), ['vid']);
    expect(ids(all.copyWith(kind: FileKindFilter.images)), ['img']);
    expect(ids(all.copyWith(kind: FileKindFilter.audio)), ['aud']);
    expect(ids(all.copyWith(kind: FileKindFilter.pdfs)), ['pdf']);
    expect(ids(all.copyWith(kind: FileKindFilter.documents)), ['gdoc', 'txt']);
    expect(ids(all), hasLength(6));
  });

  test('modifiedAfter is inclusive and uses UTC seconds', () {
    final q = all.copyWith(modifiedAfter: DateTime.utc(2026, 4, 1, 10));
    expect(ids(q), ['gdoc', 'img', 'txt', 'vid']);
    expect(ids(all.copyWith(modifiedAfter: DateTime.utc(2026, 11, 2))), [
      'vid',
    ]);
  });

  test('kind sorts order by mime type', () {
    final asc = lib
        .queryFiles(all.copyWith(sort: VideoSort.kindAsc))
        .files
        .map((f) => f.mimeType)
        .toList();
    expect(asc, [...asc]..sort((a, b) => a.compareTo(b)));
    final desc = lib
        .queryFiles(all.copyWith(sort: VideoSort.kindDesc))
        .files
        .map((f) => f.id)
        .toList();
    expect(desc.first, 'vid');
  });

  test('Home and All files browse folders with all-type counts; Videos stays videos', () {
    final root = lib.queryFiles(const FileQuery(scope: LibraryScope.allFiles));
    expect(root.files.map((f) => f.id).toSet(), {'vid', 'img'});
    expect(root.subfolders.map((s) => s.id), ['docs']);
    expect(root.subfolders.single.videoCount, 4);
    expect(root.breadcrumbs.single.name, 'All Files');

    final docs = lib.queryFiles(
      const FileQuery(scope: LibraryScope.allFiles, folderId: 'docs'),
    );
    expect(docs.files.map((f) => f.id).toSet(), {'aud', 'pdf'});
    expect(docs.subfolders.single.videoCount, 2);
    expect(docs.breadcrumbs.map((b) => b.name), ['All Files', 'Docs']);

    final home = lib.queryFiles(const FileQuery());
    expect(home.files.map((f) => f.id).toSet(), {'vid', 'img'});
    expect(home.subfolders.single.videoCount, 4);

    final homeImages = lib.queryFiles(
      const FileQuery(kind: FileKindFilter.images),
    );
    expect(homeImages.files.map((f) => f.id), ['img']);

    final homePdfs = lib.queryFiles(
      const FileQuery(recursive: true, kind: FileKindFilter.pdfs),
    );
    expect(homePdfs.files.map((f) => f.id), ['pdf']);

    final videosOnly = lib.queryFiles(
      const FileQuery(scope: LibraryScope.allVideos),
    );
    expect(videosOnly.files.map((f) => f.id), ['vid']);
  });

  test('Trash lists trashed folders whose parent is not trashed', () {
    final r = lib.queryFiles(const FileQuery(scope: LibraryScope.trash));
    expect(r.subfolders.map((s) => s.id), ['gone']);
    expect(r.subfolders.single.videoCount, 1);
    expect(r.files.map((f) => f.id), ['old']);
  });

  test('a trashed folder does not count a live namesake\'s files', () {
    lib.database.execute('''
      INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time, trashed) VALUES
      ('gone_live', 'Gone', 'root', 'Gone', 1, '2026-01-01T00:00:00Z', 0)
    ''');
    lib.database.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed) VALUES
      ('alive', 'h.mp4', 'gone_live', 'Gone/h.mp4', 1, 'video/mp4', 1, '2026-06-01T10:00:00Z', 0)
    ''');
    final r = lib.queryFiles(const FileQuery(scope: LibraryScope.trash));
    expect(r.subfolders.single.videoCount, 1);
  });
}
