import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'fake_drive.dart';

void main() {
  late Directory tmp;
  late FakeDrive drive;
  late SpyGate gate;
  late DriveApiClient api;
  late Database db;
  late OperationJournal j;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_drive_api_');
    drive = FakeDrive()
      ..items['a'] = FakeItem(name: 'a.mp4', parents: ['p1'])
      ..items['p1'] = FakeItem(
        name: 'P1',
        mimeType: 'application/vnd.google-apps.folder',
      )
      ..items['p2'] = FakeItem(
        name: 'P2',
        mimeType: 'application/vnd.google-apps.folder',
      );
    gate = SpyGate();
    api = DriveApiClient(
      tokens: drive.tokens(tmp),
      gate: gate,
      client: drive.client,
    );
    db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    ensureLibrarySchema(db);
    upsertFiles(db, [
      {'id': 'a', 'name': 'a.mp4', 'parent_id': 'p1', 'mime_type': 'video/mp4'},
    ]);
    j = OperationJournal(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  int op(
    OpKind kind,
    String id,
    Map<String, Object?> b,
    Map<String, Object?> a,
  ) => j.record(kind, id, before: b, after: a);

  Future<OpState> run(int id) => j.execute(id, api.execute);

  TypeMatcher<DriveWriteError> writeError({
    required int status,
    required bool retryable,
  }) => isA<DriveWriteError>()
      .having((e) => e.status, 'status', status)
      .having((e) => e.retryable, 'retryable', retryable);

  test('every op kind lands on Drive through the journal', () async {
    final [newId, copyId] = await api.takeIds(2);
    final ids = [
      op(OpKind.rename, 'a', {'name': 'a.mp4'}, {'name': 'b.mp4'}),
      op(OpKind.move, 'a', {'parent_id': 'p1'}, {'parent_id': 'p2'}),
      op(OpKind.star, 'a', {'starred': 0}, {'starred': 1}),
      op(OpKind.copy, 'a', {}, {'newId': copyId, 'name': 'c.mp4'}),
      op(OpKind.createFolder, 'p2', {}, {'newId': newId, 'name': 'New'}),
      op(OpKind.trash, 'a', {'trashed': false}, {'trashed': true}),
    ];
    for (final id in ids) {
      expect(await run(id), OpState.done);
    }
    final a = drive.items['a']!;
    expect(
      [a.name, a.parents, a.starred, a.trashed],
      [
        'b.mp4',
        ['p2'],
        true,
        true,
      ],
    );
    expect(drive.items[copyId]!.name, 'c.mp4');
    expect(drive.items[newId]!.mimeType, 'application/vnd.google-apps.folder');
    expect(drive.items[newId]!.parents, ['p2']);

    final move = drive.log.firstWhere((r) => r.url.query.contains('add'));
    expect(move.url.queryParameters, {
      'supportsAllDrives': 'true',
      'fields': 'id',
      'addParents': 'p2',
      'removeParents': 'p1',
    });
    expect(jsonDecode(drive.log.last.body), {
      'trashed': true,
    }, reason: 'stored 0/1 and bools are sent as JSON bools');
    // generateIds is a read; every op is one gated write.
    expect(gate.writes, [false, ...List.filled(6, true)]);
  });

  test('takeIds keeps a pool and never hands out an id twice', () async {
    final got = await Future.wait([api.takeIds(60), api.takeIds(60)]);
    final all = [...got[0], ...got[1]];
    expect(all.toSet(), hasLength(120));
    expect(
      drive.log.where((r) => r.url.path.endsWith('generateIds')),
      hasLength(2),
    );
    expect(drive.log.first.url.queryParameters, {
      'count': '100',
      'space': 'drive',
      'type': 'files',
      'fields': 'ids',
    });
  });

  group('401', () {
    test('a write retries once after a forced refresh', () async {
      await api.get('a'); // first token
      drive.tokenRefreshes++; // the server rotates: our token is now stale
      final id = op(OpKind.rename, 'a', {'name': 'a.mp4'}, {'name': 'r.mp4'});
      expect(await run(id), OpState.done);
      expect(drive.items['a']!.name, 'r.mp4');
      expect(drive.tokenRefreshes, 3, reason: 'initial, rotation, forced');
      expect(gate.writes, [false, true, true], reason: 'gate on each attempt');
    });

    test('a second 401 is not retried and asks to reconnect', () async {
      drive.failNext(401, times: 2);
      final id = op(OpKind.star, 'a', {'starred': 0}, {'starred': 1});
      await expectLater(
        api.execute(j.get(id)),
        throwsA(
          writeError(
            status: 401,
            retryable: false,
          ).having((e) => e.message, 'message', 'Reconnect Google Drive'),
        ),
      );
      expect(drive.log, hasLength(2));
      expect(drive.tokenRefreshes, 2);
    });

    test('an expired refresh token asks to reconnect', () async {
      drive.grantRevoked = true;
      await expectLater(
        api.get('a'),
        throwsA(writeError(status: 401, retryable: false)),
      );
    });
  });

  group('error mapping', () {
    Future<DriveWriteError> errorFor(int status, [String? reason]) async {
      drive.failNext(status, reason: reason);
      final id = op(OpKind.trash, 'a', {'trashed': 0}, {'trashed': 1});
      try {
        await api.execute(j.get(id));
      } on DriveWriteError catch (e) {
        return e;
      }
      fail('no error');
    }

    test('retryable: 5xx, 429, rate-limit 403, socket error', () async {
      for (final (status, reason, rate) in [
        (503, null, false),
        (429, null, true),
        (403, 'rateLimitExceeded', true),
        (403, 'userRateLimitExceeded', true),
        (0, null, false),
      ]) {
        final e = await errorFor(status, reason);
        expect([e.retryable, e.rateLimited], [true, rate], reason: '$status');
      }
      expect(
        drive.log,
        hasLength(5),
        reason: 'writes never retry on their own',
      );
      expect(drive.items['a']!.trashed, isFalse);
    });

    test('not retryable: 404 gone, 403 forbidden, 400', () async {
      final gone = await errorFor(404, 'notFound');
      expect([gone.retryable, gone.message], [false, 'gone']);
      final forbidden = await errorFor(403, 'insufficientFilePermissions');
      expect(
        [forbidden.retryable, forbidden.reason, forbidden.message],
        [false, 'insufficientFilePermissions', 'fake 403'],
      );
      expect((await errorFor(400, 'badRequest')).retryable, isFalse);
      expect(
        (await errorFor(403, 'storageQuotaExceeded')).rateLimited,
        isFalse,
      );
    });

    test('journal: retryable stays applied, non-retryable reverts', () async {
      drive.failNext(503);
      final id = op(OpKind.rename, 'a', {'name': 'a.mp4'}, {'name': 'x.mp4'});
      expect(await run(id), OpState.appliedLocal);
      drive.failNext(403, reason: 'insufficientFilePermissions');
      expect(await run(id), OpState.reverted);
      expect(j.get(id).error, 'fake 403');
      expect(
        db.select("SELECT name FROM files WHERE id = 'a'").single['name'],
        'a.mp4',
      );
    });
  });

  group('idempotent replay', () {
    test('409 on a copy whose newId exists is success', () async {
      final [newId] = await api.takeIds(1);
      final id = op(OpKind.copy, 'a', {}, {'newId': newId});
      expect(await run(id), OpState.done);
      // Replay after a crash: Drive already has newId and answers 409.
      final again = op(OpKind.copy, 'a', {}, {'newId': newId});
      expect(await run(again), OpState.done);
      expect(drive.items.keys.where((k) => k == newId), hasLength(1));
    });

    test('409 on a new folder whose newId exists is success', () async {
      drive.items['f'] = FakeItem(name: 'F');
      final id = op(OpKind.createFolder, 'p1', {}, {'newId': 'f', 'name': 'F'});
      expect(await run(id), OpState.done);
    });

    test('another 4xx when Drive already shows after is success', () async {
      drive.items['a']!.parents = ['p2']; // the first attempt landed
      drive.failNext(400, reason: 'badRequest');
      final id = op(OpKind.move, 'a', {'parent_id': 'p1'}, {'parent_id': 'p2'});
      expect(await run(id), OpState.done);
      expect(drive.log.last.method, 'GET', reason: 'probed after the 400');
    });

    test('a 4xx when Drive does not show after still fails', () async {
      drive.failNext(400, reason: 'badRequest');
      final id = op(OpKind.move, 'a', {'parent_id': 'p1'}, {'parent_id': 'p2'});
      expect(await run(id), OpState.reverted);
    });

    test('a network blip while probing after a 409 stays applied', () async {
      drive.items['c'] = FakeItem(name: 'a.mp4'); // the copy landed
      drive.failNext(409, reason: 'duplicate');
      drive.failNext(0, times: 2); // both probe attempts fail
      final id = op(OpKind.copy, 'a', {}, {'newId': 'c'});
      expect(await run(id), OpState.appliedLocal);
      expect(await run(id), OpState.done);
    });

    test('copying a folder is refused by Drive and reverted', () async {
      final id = op(OpKind.copy, 'p1', {}, {'newId': 'p1c'});
      expect(await run(id), OpState.reverted);
      expect(drive.items.containsKey('p1c'), isFalse);
    });
  });

  group('probe', () {
    test('returns state, null on 404', () async {
      drive.items['a']!.starred = true;
      final s = (await api.get('a'))!;
      expect(
        [s.name, s.parents, s.trashed, s.starred],
        [
          'a.mp4',
          ['p1'],
          false,
          true,
        ],
      );
      expect(await api.get('missing'), isNull);
      expect(gate.writes, [false, false]);
    });

    test('a read gets 2 attempts on a retryable error', () async {
      drive.failNext(503, times: 2);
      await expectLater(
        api.get('a'),
        throwsA(writeError(status: 503, retryable: true)),
      );
      expect(drive.log, hasLength(2));
      expect((await api.get('a'))!.name, 'a.mp4');
    });

    test('recover uses the client as its probe', () async {
      final id = op(OpKind.rename, 'a', {'name': 'a.mp4'}, {'name': 'z.mp4'});
      j.applyLocal(id);
      drive.items['a']!.name = 'z.mp4';
      expect((await j.recover(api)).completed, [id]);
    });
  });

  group('sharing', () {
    test('list, add with notify flag, link, remove', () async {
      expect(await api.permissions('a'), isEmpty);
      final added = await api.addPermission(
        'a',
        emailAddress: 'x@example.com',
        role: 'reader',
        notify: false,
      );
      expect([added.role, added.emailAddress], ['reader', 'x@example.com']);
      expect(drive.notified, [false]);
      expect((await api.permissions('a')).map((p) => p.id), [added.id]);
      expect(await api.webViewLink('a'), contains('/a/view'));
      await api.removePermission('a', added.id);
      expect(await api.permissions('a'), isEmpty);
      expect(gate.writes, [false, true, false, false, true, false]);
      expect(
        drive.log.where((r) => r.method == 'DELETE').single.url.path,
        '/drive/v3/files/a/permissions/${added.id}',
      );
    });
  });

  test('permissions reads every page', () async {
    drive.maxPageSize = 2;
    drive.items['a']!.permissions.addAll([
      for (var i = 0; i < 5; i++)
        {'id': 'p$i', 'type': 'user', 'role': 'reader'},
    ]);
    expect((await api.permissions('a')).map((p) => p.id), [
      'p0',
      'p1',
      'p2',
      'p3',
      'p4',
    ]);
    expect(drive.log, hasLength(3));
  });

  group('empty-folder cleanup', () {
    test('isFolderEmpty is false when the live child is on page 2', () async {
      drive.items['old'] = FakeItem(
        name: 'old',
        parents: ['p2'],
        trashed: true,
      );
      drive.items['new'] = FakeItem(name: 'new', parents: ['p2']);
      expect(await api.isFolderEmpty('p2'), isFalse);
      expect(
        drive.log.where((r) => r.url.queryParameters['pageToken'] == '1'),
        hasLength(1),
      );
    });

    test('isFolderEmpty fails closed on incompleteSearch', () async {
      expect(await api.isFolderEmpty('p2'), isTrue);
      drive.incompleteSearch = true;
      expect(await api.isFolderEmpty('p2'), isFalse);
    });

    test('a child added before the trash lands restores the folder', () async {
      final racing = DriveApiClient(
        tokens: drive.tokens(tmp),
        gate: gate,
        client: MockClient((req) async {
          if (req.method == 'PATCH' && req.url.path.endsWith('/p2')) {
            drive.items['late'] = FakeItem(name: 'late.mp4', parents: ['p2']);
          }
          final copy = http.Request(req.method, req.url)
            ..headers.addAll(req.headers)
            ..bodyBytes = req.bodyBytes;
          return http.Response.fromStream(await drive.client.send(copy));
        }),
      );
      upsertFolders(db, [
        {'id': 'p2', 'name': 'P2'},
      ]);
      final id = op(
        OpKind.trash,
        'p2',
        {'trashed': 0},
        {'trashed': 1, 'requireEmptyFolder': true},
      );
      expect(await j.execute(id, racing.execute), OpState.reverted);
      expect(drive.items['p2']!.trashed, isFalse);
      expect(j.get(id).error, contains('no longer empty'));
    });

    test('items trashed before do not block the cleanup', () async {
      drive.items['old'] = FakeItem(
        name: 'old',
        parents: ['p2'],
        trashed: true,
      );
      final id = op(
        OpKind.trash,
        'p2',
        {'trashed': 0},
        {'trashed': 1, 'requireEmptyFolder': true},
      );
      expect(await run(id), OpState.done);
      expect(drive.items['p2']!.trashed, isTrue);
    });

    test('network failure during post-trash verification retries and restores non-empty folder', () async {
      var failTrashedQuery = true;
      var failFirstRestore = true;
      final flaky = DriveApiClient(
        tokens: drive.tokens(tmp),
        gate: gate,
        client: MockClient((req) async {
          if (req.method == 'PATCH' && req.url.path.endsWith('/p2')) {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            if (body['trashed'] == true) {
              // Race: a child arrives right before the folder is trashed.
              drive.items['late'] = FakeItem(name: 'late.mp4', parents: ['p2']);
            } else if (body['trashed'] == false && failFirstRestore) {
              failFirstRestore = false;
              return http.Response('{"error":{"message":"down"}}', 503);
            }
          }
          if (req.method == 'GET' &&
              (req.url.queryParameters['q'] ?? '').contains('trashed = true') &&
              failTrashedQuery) {
            failTrashedQuery = false;
            return http.Response('{"error":{"message":"blip"}}', 503);
          }
          final copy = http.Request(req.method, req.url)
            ..headers.addAll(req.headers)
            ..bodyBytes = req.bodyBytes;
          return http.Response.fromStream(await drive.client.send(copy));
        }),
      );
      upsertFolders(db, [
        {'id': 'p2', 'name': 'P2'},
      ]);
      final id = op(
        OpKind.trash,
        'p2',
        {'trashed': 0},
        {'trashed': 1, 'requireEmptyFolder': true},
      );
      // Attempt 1: folder trashed, post-trash check & compensating restore fail -> retryable.
      expect(await j.execute(id, flaky.execute), OpState.appliedLocal);
      expect(drive.items['p2']!.trashed, isTrue);

      // Attempt 2: sees folder is already trashed, verifies _trashedWithFolder,
      // restores p2, and reverts the op.
      expect(await j.execute(id, flaky.execute), OpState.reverted);
      expect(drive.items['p2']!.trashed, isFalse);
    });

    test('crash recovery replays trashed requireEmptyFolder op instead of marking done', () async {
      upsertFolders(db, [
        {'id': 'p2', 'name': 'P2'},
      ]);
      final id = op(
        OpKind.trash,
        'p2',
        {'trashed': 0},
        {'trashed': 1, 'requireEmptyFolder': true},
      );
      j.applyLocal(id);
      // Simulate crash right after PATCH {trashed: true} with a child implicitly trashed.
      drive.items['p2']!.trashed = true;
      drive.items['late'] = FakeItem(name: 'late.mp4', parents: ['p2']);

      final report = await j.recover(api);
      expect(report.completed, isEmpty);
      expect(report.replay, [id]);
      expect(j.get(id).state, OpState.appliedLocal);

      // Replaying the op restores the non-empty folder and reverts the op.
      expect(await run(id), OpState.reverted);
      expect(drive.items['p2']!.trashed, isFalse);
    });
  });

  test('the DELETE guard runs before the gate and the network', () async {
    await expectLater(api.removePermission('a', 'p/x'), throwsStateError);
    expect(drive.log, isEmpty);
    expect(gate.writes, isEmpty);
  });

  test('no DELETE except a permission ever leaves the client', () {
    for (final path in [
      'files/a',
      'files/trash',
      'files/a/permissions',
      'files/a/permissions/p/x',
      'files/a/revisions/r',
      'files/a/permissions/..',
      'files/../permissions/p',
      'files/a/permissions/p%2F..',
    ]) {
      expect(() => DriveApiClient.checkDelete(path), throwsStateError);
    }
    DriveApiClient.checkDelete('files/a/permissions/p');
  });

  test('close closes owned GoogleTokenManager when ownsTokens is true', () {
    var nonOwnedClosed = false;
    var ownedClosed = false;
    final nonOwnedClient = _SpyCloseClient(() => nonOwnedClosed = true);
    final sharedClient = _SpyCloseClient(() {});

    final nonOwningApi = DriveApiClient(
      tokens: _SpyTokenManager(
        rcloneConfPath: p.join(tmp.path, 'rclone.conf'),
        onClose: () => nonOwnedClosed = true,
      ),
      gate: gate,
      client: nonOwnedClient,
    );
    nonOwningApi.close();
    expect(nonOwnedClosed, isFalse);

    final owningApi = DriveApiClient(
      tokens: _SpyTokenManager(
        rcloneConfPath: p.join(tmp.path, 'rclone.conf'),
        onClose: () => ownedClosed = true,
      ),
      gate: gate,
      client: sharedClient,
      ownsTokens: true,
    );
    owningApi.close();
    expect(ownedClosed, isTrue);
  });
}

class _SpyCloseClient extends http.BaseClient {
  _SpyCloseClient(this._onClose);
  final void Function() _onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      throw UnimplementedError();

  @override
  void close() {
    _onClose();
    super.close();
  }
}

class _SpyTokenManager extends GoogleTokenManager {
  _SpyTokenManager({required super.rcloneConfPath, required this.onClose});
  final void Function() onClose;

  @override
  void close() {
    onClose();
    super.close();
  }
}
