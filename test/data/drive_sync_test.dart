import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_sync_isolate.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const _folderMime = 'application/vnd.google-apps.folder';
final _jpeg = <int>[0xFF, 0xD8, ...List<int>.filled(300, 7), 0xFF, 0xD9];

Map<String, dynamic> _item(
  String id,
  String name, {
  String mime = 'video/mp4',
  String parent = 'root',
  String modified = '2026-01-01T00:00:00Z',
  bool trashed = false,
  String? driveId,
  bool thumb = true,
  Map<String, dynamic>? extra,
}) => <String, dynamic>{
  'id': id,
  'name': name,
  'mimeType': mime,
  'parents': [parent],
  'modifiedTime': modified,
  'trashed': trashed,
  'driveId': ?driveId,
  if (thumb && mime != _folderMime)
    'thumbnailLink': 'https://lh3.googleusercontent.com/$id=s220',
  ...?extra,
};

void main() {
  late Directory tmp;
  late Database db;
  late String thumbs;
  late String conf;
  late List<http.BaseRequest> requests;
  late List<Map<String, dynamic>> listing;
  late String startToken;
  // Response for /changes: status code and JSON body.
  late (int, Object) Function(String pageToken) changes;
  late Set<String> badThumbs; // served as non-JPEG bytes
  late String? accountId; // about.user.permissionId; null: not answered
  late String rootId;
  // Response for one /files page, by pageToken (null for the first).
  late Map<String, dynamic> Function(String? pageToken) filesPage;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gd_sync_');
    db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    ensureLibrarySchema(db);
    thumbs = p.join(tmp.path, 'thumbs');
    conf = p.join(tmp.path, 'rclone.conf');
    File(conf).writeAsStringSync(
      '[gdrive]\ntype = drive\nclient_id = cid\nclient_secret = cs\n'
      'token = {"access_token":"a","refresh_token":"r"}\n',
    );
    Process.runSync('/bin/chmod', ['600', conf]);
    requests = [];
    badThumbs = {};
    accountId = 'acctA';
    rootId = 'root';
    filesPage = (_) => {'files': listing};
    startToken = 'tok1';
    changes = (_) =>
        (200, {'newStartPageToken': 'tok1', 'changes': <Object>[]});
    listing = [
      _item('f1', 'Trips', mime: _folderMime),
      _item('v1', 'clip.mp4', parent: 'f1'),
      _item(
        'i1',
        'photo.jpg',
        mime: 'image/jpeg',
        extra: {
          'imageMediaMetadata': {'width': 4000, 'height': 3000},
        },
      ),
      _item('s1', 'team.mov', parent: 'd1', driveId: 'd1'),
      _item('t1', 'old.mp4', trashed: true, thumb: false),
    ];
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  final client = MockClient((req) async {
    requests.add(req);
    final path = req.url.path;
    if (req.url.host == 'oauth2.googleapis.com') {
      return http.Response(
        jsonEncode({'access_token': 'at', 'expires_in': 3600}),
        200,
      );
    }
    if (req.url.host == 'lh3.googleusercontent.com') {
      final bad = badThumbs.any((id) => req.url.path.startsWith('/$id='));
      return http.Response.bytes(bad ? List<int>.filled(300, 1) : _jpeg, 200);
    }
    final (int, Object) out = switch (path) {
      '/drive/v3/files/root' => (200, {'id': rootId}),
      '/drive/v3/about' => (
        200,
        {
          if (accountId != null) 'user': {'permissionId': accountId},
        },
      ),
      '/drive/v3/changes/startPageToken' => (
        200,
        {'startPageToken': startToken},
      ),
      '/drive/v3/files' => (
        200,
        filesPage(req.url.queryParameters['pageToken']),
      ),
      '/drive/v3/changes' => changes(req.url.queryParameters['pageToken']!),
      _ => (404, 'unexpected $path'),
    };
    return http.Response(
      out.$2 is String ? out.$2 as String : jsonEncode(out.$2),
      out.$1,
    );
  });

  Future<SyncStatus> sync({bool retryFailed = false}) async {
    requests.clear();
    final s = await runDriveSync(
      db: db,
      client: client,
      rcloneConfPath: conf,
      thumbsDirPath: thumbs,
      retryFailed: retryFailed,
    );
    expect(s.phase, SyncPhase.done, reason: s.message);
    return s;
  }

  Iterable<http.BaseRequest> thumbGets() =>
      requests.where((r) => r.url.host == 'lh3.googleusercontent.com');
  bool listedFiles() => requests.any((r) => r.url.path == '/drive/v3/files');
  Row file(String id) =>
      db.select('SELECT * FROM files WHERE id = ?', [id]).single;
  File thumb(String id) => File(p.join(thumbs, '$id.jpg'));
  int totalChanges() =>
      db.select('SELECT total_changes() AS c').first['c'] as int;
  List<String> ftsHits(String q) => [
    for (final r in db.select(
      'SELECT f.id FROM files_fts JOIN files f ON f.rid = files_fts.rowid '
      'WHERE files_fts MATCH ? ORDER BY f.id',
      [q],
    ))
      r['id'] as String,
  ];
  void feed(List<Map<String, dynamic>> list, {String next = 'tok2'}) =>
      changes = (_) => (200, {'newStartPageToken': next, 'changes': list});
  Map<String, dynamic> fileChange(Map<String, dynamic> f) => {
    'changeType': 'file',
    'fileId': f['id'],
    'removed': false,
    'file': f,
  };

  test('full run indexes every type and stores the changes token', () async {
    final s = await sync();
    final nonThumb = requests.length - thumbGets().length;
    expect(s.apiCalls, nonThumb); // refresh + about + root + token + 1 page
    expect(s.apiCalls, 5);

    expect(file('v1')['rel_path'], 'Trips/clip.mp4');
    expect(file('i1')['width'], 4000);
    expect(file('i1')['rel_path'], 'photo.jpg');
    expect(file('s1')['drive_id'], 'd1');
    expect(file('s1')['in_my_drive'], 0);
    expect(file('t1')['trashed'], 1);
    expect(
      db.select('SELECT rel_path FROM folders').single['rel_path'],
      'Trips',
    );
    final meta = {
      for (final r in db.select('SELECT key, value FROM meta'))
        r['key']: r['value'],
    };
    expect(meta['changes_token'], 'tok1');
    expect(meta['root_id'], 'root');
    expect(thumbGets().length, 3); // v1, i1, s1; t1 has no link
    expect(thumb('i1').existsSync(), isTrue);
  });

  test('unchanged poll: one call plus refresh, no writes, no thumbs', () async {
    await sync();
    final before = totalChanges();
    final s = await sync();
    expect(s.apiCalls, lessThanOrEqualTo(3));
    expect(s.apiCalls, requests.length);
    expect(s.rowsWritten, 0);
    expect(totalChanges(), before);
    expect(thumbGets(), isEmpty);
    expect(listedFiles(), isFalse);
  });

  test('a second full listing of unchanged data writes nothing', () async {
    await sync();
    db.execute("DELETE FROM meta WHERE key = 'changes_token'");
    final before = totalChanges();
    final s = await sync();
    expect(listedFiles(), isTrue);
    expect(s.rowsWritten, 0);
    // Meta only: the re-added token, plus last_full_sync unless same second.
    expect(totalChanges(), inInclusiveRange(before + 1, before + 2));
    expect(thumbGets(), isEmpty);
  });

  test('folder rename rewrites the paths of its contents', () async {
    await sync();
    feed([fileChange(_item('f1', 'Travel', mime: _folderMime))]);
    final s = await sync();
    expect(s.rowsWritten, 2); // folder + child path
    expect(file('v1')['rel_path'], 'Travel/clip.mp4');
    expect(ftsHits('Travel'), ['v1']);
    expect(thumbGets(), isEmpty);
  });

  test('file renamed via the changes feed updates name and FTS', () async {
    await sync();
    feed([
      fileChange(
        _item('v1', 'sunset.mp4', parent: 'f1', modified: '2026-02-01'),
      ),
    ]);
    await sync();
    expect(file('v1')['name'], 'sunset.mp4');
    expect(ftsHits('sunset'), ['v1']);
    expect(ftsHits('clip'), isEmpty);
    expect(thumbGets().length, 1); // modifiedTime changed
  });

  test('a file renamed to a macOS sidecar leaves the library', () async {
    await sync();
    expect(file('v1')['name'], 'clip.mp4');
    feed([fileChange(_item('v1', '._clip.mp4', parent: 'f1'))]);
    await sync();
    expect(db.select("SELECT 1 FROM files WHERE id = 'v1'"), isEmpty);
  });

  test('removed deletes the row and its thumbnail', () async {
    await sync();
    expect(thumb('v1').existsSync(), isTrue);
    feed([
      {'changeType': 'file', 'fileId': 'v1', 'removed': true},
    ]);
    await sync();
    expect(db.select("SELECT 1 FROM files WHERE id = 'v1'"), isEmpty);
    expect(thumb('v1').existsSync(), isFalse);
  });

  test('trashed keeps the row and its thumbnail', () async {
    await sync();
    feed([
      fileChange(
        _item(
          'i1',
          'photo.jpg',
          mime: 'image/jpeg',
          trashed: true,
          extra: {
            'imageMediaMetadata': {'width': 4000, 'height': 3000},
          },
        ),
      ),
    ]);
    final s = await sync();
    expect(s.rowsWritten, 1);
    expect(file('i1')['trashed'], 1);
    expect(thumb('i1').existsSync(), isTrue);
  });

  test('shared drive changes are ignored', () async {
    await sync();
    feed([
      {'changeType': 'drive', 'fileId': 'd1', 'driveId': 'd1'},
    ], next: 'tok1');
    final s = await sync();
    expect(s.rowsWritten, 0);
    expect(db.select("SELECT 1 FROM files WHERE id = 'd1'"), isEmpty);
  });

  for (final (status, body) in [
    (410, 'gone'),
    (404, 'not found'),
    (400, '{"error":{"message":"Invalid pageToken"}}'),
  ]) {
    test('$status on changes falls back to a full listing', () async {
      await sync();
      changes = (_) => (status, body);
      startToken = 'tok9';
      listing.removeWhere((f) => f['id'] == 'v1');
      final s = await sync();
      expect(listedFiles(), isTrue);
      expect(db.select("SELECT 1 FROM files WHERE id = 'v1'"), isEmpty);
      expect(thumb('v1').existsSync(), isFalse); // pruned after full listing
      expect(
        db
            .select("SELECT value FROM meta WHERE key = 'changes_token'")
            .single
            .values
            .single,
        'tok9',
      );
      expect(s.apiCalls, requests.length - thumbGets().length);
    });
  }

  test('trashing a folder falls back to a full listing', () async {
    await sync();
    feed([fileChange(_item('f1', 'Trips', mime: _folderMime, trashed: true))]);
    listing[0] = _item('f1', 'Trips', mime: _folderMime, trashed: true);
    listing[1] = _item('v1', 'clip.mp4', parent: 'f1', trashed: true);
    await sync();
    expect(listedFiles(), isTrue);
    expect(file('v1')['trashed'], 1);
    expect(
      db
          .select("SELECT trashed FROM folders WHERE id = 'f1'")
          .single['trashed'],
      1,
    );
  });

  test(
    'other changes-feed errors are reported, not hidden by a re-list',
    () async {
      await sync();
      changes = (_) => (403, 'forbidden');
      requests.clear();
      final s = await runDriveSync(
        db: db,
        client: client,
        rcloneConfPath: conf,
        thumbsDirPath: thumbs,
      );
      expect(s.phase, SyncPhase.error);
      expect(listedFiles(), isFalse);
    },
  );

  test('a change for the root folder is ignored', () async {
    await sync();
    feed([fileChange(_item('root', 'My Drive', mime: _folderMime))]);
    final s = await sync();
    expect(s.rowsWritten, 0);
    expect(db.select("SELECT 1 FROM folders WHERE id = 'root'"), isEmpty);
  });

  test('a failed thumbnail is retried only on change or request', () async {
    badThumbs = {'i1'};
    final first = await sync();
    expect(first.failed, 1);
    db.execute("DELETE FROM meta WHERE key = 'changes_token'");
    await sync(); // full listing, same modifiedTime
    expect(thumbGets(), isEmpty);
    db.execute("DELETE FROM meta WHERE key = 'changes_token'");
    badThumbs = {};
    final retried = await sync(retryFailed: true);
    expect(thumbGets().length, 1);
    expect(retried.fetched, 1);
    expect(thumb('i1').existsSync(), isTrue);
  });

  test('thumbnails off: returns pending work, makes no thumbnail GETs', () async {
    Future<SyncStatus> run() async {
      requests.clear();
      return runDriveSync(
        db: db,
        client: client,
        rcloneConfPath: conf,
        thumbsDirPath: thumbs,
        fetchThumbnails: false,
      );
    }

    final first = await run();
    expect(first.phase, SyncPhase.done, reason: first.message);
    expect(thumbGets(), isEmpty);
    expect(first.fetched, 0);
    expect(first.progress, 1);
    expect(
      {for (final t in first.pendingThumbs) t.id: t.link},
      {
        'v1': 'https://lh3.googleusercontent.com/v1=s220',
        'i1': 'https://lh3.googleusercontent.com/i1=s220',
        's1': 'https://lh3.googleusercontent.com/s1=s220',
      },
    );
    expect(first.pendingThumbs.map((t) => t.modTime).toSet(), {
      '2026-01-01T00:00:00Z',
    });

    // An unchanged poll lists nothing, yet the backlog comes back, linkless.
    final poll = await run();
    expect(thumbGets(), isEmpty);
    expect(listedFiles(), isFalse);
    expect(
      {for (final t in poll.pendingThumbs) t.id: t.link},
      {'v1': '', 'i1': '', 's1': ''},
    );

    // Settled rows leave the backlog.
    db.execute(
      "UPDATE file_local SET thumb_status = 'ok' WHERE file_id IN ('v1', 'i1')",
    );
    expect((await run()).pendingThumbs.map((t) => t.id), ['s1']);
  });

  Map<String, Object?> meta() => {
    for (final r in db.select('SELECT key, value FROM meta'))
      r['key'] as String: r['value'],
  };

  /// Serves [listing] in pages of 2; [incompleteFrom] marks that page and
  /// later ones `incompleteSearch` and drops their last item.
  void pagedListing({int? incompleteFrom}) => filesPage = (token) {
    final page = int.tryParse(token ?? '') ?? 0;
    final incomplete = incompleteFrom != null && page >= incompleteFrom;
    final items = listing.skip(page * 2).take(incomplete ? 1 : 2).toList();
    return {
      'files': items,
      if ((page + 1) * 2 < listing.length) 'nextPageToken': '${page + 1}',
      'incompleteSearch': incomplete,
    };
  };
  List<String?> filePageTokens() => [
    for (final r in requests)
      if (r.url.path == '/drive/v3/files') r.url.queryParameters['pageToken'],
  ];

  test(
    'a full listing over 3 pages indexes everything, prunes nothing',
    () async {
      await sync();
      db.execute("DELETE FROM meta WHERE key = 'changes_token'");
      pagedListing();
      await sync();
      expect(filePageTokens(), [null, '1', '2']);
      expect(
        requests
            .firstWhere((r) => r.url.path == '/drive/v3/files')
            .url
            .queryParameters['fields'],
        contains('incompleteSearch'),
      );
      expect(
        db.select('SELECT id FROM files ORDER BY id').map((r) => r['id']),
        ['i1', 's1', 't1', 'v1'],
      );
      expect(file('v1')['rel_path'], 'Trips/clip.mp4');
      for (final id in ['v1', 'i1', 's1']) {
        expect(thumb(id).existsSync(), isTrue, reason: id);
      }
    },
  );

  test(
    'a 2-page changes feed applies both and stores the last token',
    () async {
      await sync();
      changes = (token) => token == 'tok1'
          ? (
              200,
              {
                'nextPageToken': 'c2',
                'changes': [fileChange(_item('v1', 'a.mp4', parent: 'f1'))],
              },
            )
          : (
              200,
              {
                'newStartPageToken': 'tok3',
                'changes': [
                  fileChange(_item('i1', 'b.jpg', mime: 'image/jpeg')),
                ],
              },
            );
      await sync();
      expect(file('v1')['name'], 'a.mp4');
      expect(file('i1')['name'], 'b.jpg');
      expect(meta()['changes_token'], 'tok3');
    },
  );

  test('incompleteSearch aborts the full listing before any prune', () async {
    await sync();
    db.execute("DELETE FROM meta WHERE key = 'changes_token'");
    pagedListing(incompleteFrom: 1);
    final before = db.select('SELECT id FROM files ORDER BY id').toString();
    requests.clear();
    final s = await runDriveSync(
      db: db,
      client: client,
      rcloneConfPath: conf,
      thumbsDirPath: thumbs,
    );
    expect(s.phase, SyncPhase.error);
    expect(db.select('SELECT id FROM files ORDER BY id').toString(), before);
    expect(db.select('SELECT 1 FROM folders'), hasLength(1));
    expect(meta().containsKey('changes_token'), isFalse);
    for (final id in ['v1', 'i1', 's1']) {
      expect(thumb(id).existsSync(), isTrue, reason: id);
    }
  });

  test(
    'an install without account_id records it and keeps its index',
    () async {
      await sync();
      db.execute("DELETE FROM meta WHERE key = 'account_id'");
      db.execute(
        "INSERT INTO file_local(file_id, rating) VALUES('v1', 5) "
        'ON CONFLICT(file_id) DO UPDATE SET rating = 5',
      );
      await sync();
      expect(listedFiles(), isFalse);
      expect(meta()['account_id'], 'acctA');
      expect(
        db
            .select("SELECT rating FROM file_local WHERE file_id = 'v1'")
            .single
            .columnAt(0),
        5,
      );

      accountId = null; // identity unknown: nothing wiped, nothing recorded
      await sync();
      expect(listedFiles(), isFalse);
      expect(meta()['account_id'], 'acctA');
    },
  );

  test('an account switch forgets the old index and re-lists', () async {
    await sync();
    db.execute("UPDATE file_local SET rating = 4 WHERE file_id = 'v1'");
    db.execute("INSERT INTO tags(id, name) VALUES(1, 'keep')");
    db.execute("INSERT INTO file_tags(file_id, tag_id) VALUES('v1', 1)");
    db.execute(
      "INSERT INTO meta(key, value) VALUES('drive_storage_quota', '{}')",
    );
    expect(thumb('v1').existsSync(), isTrue);

    accountId = 'acctB';
    rootId = 'rootB';
    listing = [
      _item('fB', 'Work', mime: _folderMime, parent: 'rootB'),
      _item('vB', 'b.mp4', parent: 'fB'),
    ];
    await sync();

    expect(listedFiles(), isTrue);
    expect(db.select('SELECT id FROM files').map((r) => r['id']), ['vB']);
    expect(file('vB')['rel_path'], 'Work/b.mp4');
    expect(file('vB')['in_my_drive'], 1);
    // The user's own ratings and tags survive for a switch back.
    final local = db
        .select(
          "SELECT rating, thumb_status FROM file_local WHERE file_id = 'v1'",
        )
        .single;
    expect((local['rating'], local['thumb_status']), (4, 'pending'));
    expect(db.select('SELECT 1 FROM file_tags'), hasLength(1));
    expect(db.select('SELECT name FROM tags').single['name'], 'keep');
    expect(ftsHits('clip'), isEmpty);
    expect(ftsHits('Work'), ['vB']);
    expect(thumb('v1').existsSync(), isFalse);
    final m = meta();
    expect(m['account_id'], 'acctB');
    expect(m['root_id'], 'rootB');
    expect(m.containsKey('drive_storage_quota'), isFalse);
  });

  group('upload temporaries', () {
    Map<String, Object?>? transient(String id) => db.select(
      'SELECT * FROM transient_artifacts WHERE id = ?',
      [id],
    ).firstOrNull;

    test('a full listing keeps them out of the library index', () async {
      listing = [
        ...listing,
        _item('t2', 'clip.temp.mp4', parent: 'f1', thumb: false),
        _item('t3', 'notes.txt', mime: 'text/plain', thumb: false),
      ];
      await sync();

      expect(db.select("SELECT 1 FROM files WHERE id = 't2'"), isEmpty);
      final row = transient('t2')!;
      expect(row['name'], 'clip.temp.mp4');
      expect(row['rel_path'], 'Trips/clip.temp.mp4');
      expect(row['trashed'], 0);
      // A legitimately empty file is not a temporary.
      expect(
        db.select("SELECT size FROM files WHERE id = 't3'").single['size'],
        0,
      );
      expect(transient('t3'), isNull);
      // Neither reaches full-text search.
      expect(ftsHits('temp'), isEmpty);
    });

    test('a rename into a temporary leaves the library', () async {
      await sync();
      expect(file('v1')['name'], 'clip.mp4');
      changes = (_) => (
        200,
        {
          'newStartPageToken': 'tok3',
          'changes': [
            fileChange(
              _item('v1', 'clip.mp4.temp', parent: 'f1', thumb: false),
            ),
          ],
        },
      );
      await sync();
      expect(db.select("SELECT 1 FROM files WHERE id = 'v1'"), isEmpty);
      expect(transient('v1')!['name'], 'clip.mp4.temp');
    });

    test('a rename out of a temporary returns it to the library', () async {
      listing = [...listing, _item('t2', 'clip.temp.mp4', parent: 'f1')];
      await sync();
      expect(transient('t2'), isNotNull);
      changes = (_) => (
        200,
        {
          'newStartPageToken': 'tok3',
          'changes': [fileChange(_item('t2', 'clip.mp4', parent: 'f1'))],
        },
      );
      await sync();
      expect(transient('t2'), isNull);
      expect(file('t2')['rel_path'], 'Trips/clip.mp4');
    });

    test('a removal deletes the temporary row', () async {
      listing = [...listing, _item('t2', 'clip.temp.mp4', parent: 'f1')];
      await sync();
      changes = (_) => (
        200,
        {
          'newStartPageToken': 'tok3',
          'changes': [
            {'changeType': 'file', 'fileId': 't2', 'removed': true},
          ],
        },
      );
      await sync();
      expect(transient('t2'), isNull);
    });
  });

  test('hasChangesToken reads a WAL library, open or closed', () async {
    final path = p.join(tmp.path, 'library.db');
    expect(hasChangesToken(path), isFalse);
    expect(hasChangesToken(p.join(tmp.path, 'missing.db')), isFalse);
    await sync();
    expect(hasChangesToken(path), isTrue); // another connection open
    db.close();
    expect(hasChangesToken(path), isTrue); // closed, WAL checkpointed away
    db = openLibraryDatabase(path);
  });
}
