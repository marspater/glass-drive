import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'fake_drive.dart';

const _p2 = 'p2';
const _dsStore = '.DS_Store';
const _dsKey = 'ds';

/// Cleanup lists a folder holding only Finder side files as empty (sync does
/// not index them); Drive must agree, or the cleanup is refused.
void main() {
  late Directory tmp;
  late FakeDrive drive;
  late DriveApiClient api;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_sidecar_');
    drive = FakeDrive()
      ..items[_p2] = FakeItem(
        name: 'P2',
        mimeType: 'application/vnd.google-apps.folder',
      );
    // FakeDrive's listing has no names; add them as Drive returns them.
    api = DriveApiClient(
      tokens: drive.tokens(tmp),
      gate: SpyGate(),
      client: MockClient((req) async {
        final copy = http.Request(req.method, req.url)
          ..headers.addAll(req.headers)
          ..bodyBytes = req.bodyBytes;
        final res = await http.Response.fromStream(
          await drive.client.send(copy),
        );
        if (req.method != 'GET' || !req.url.path.endsWith('/files')) {
          return res;
        }
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        for (final f in body['files'] as List) {
          final item = drive.items[(f as Map)['id']]!;
          f['name'] = item.name;
          f['mimeType'] = item.mimeType;
        }
        return http.Response(jsonEncode(body), 200, headers: res.headers);
      }),
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('a folder holding only side files is empty', () async {
    drive.items[_dsKey] = FakeItem(name: _dsStore, parents: [_p2]);
    drive.items['ad'] = FakeItem(name: '._clip.mp4', parents: [_p2]);
    expect(await api.isFolderEmpty(_p2), isTrue);
  });

  test('a real child after side files is still found', () async {
    drive.items[_dsKey] = FakeItem(name: _dsStore, parents: [_p2]);
    drive.items['ad'] = FakeItem(name: '._clip.mp4', parents: [_p2]);
    drive.items['real'] = FakeItem(name: 'clip.mp4', parents: [_p2]);
    expect(await api.isFolderEmpty(_p2), isFalse);
  });

  test('a folder named like a side file is a real child', () async {
    drive.items['dsdir'] = FakeItem(
      name: _dsStore,
      parents: [_p2],
      mimeType: 'application/vnd.google-apps.folder',
    );
    expect(await api.isFolderEmpty(_p2), isFalse);
  });

  test('side files after the first page are asked for in bulk', () async {
    final sizes = <String>[];
    final bulk = DriveApiClient(
      tokens: drive.tokens(tmp),
      gate: SpyGate(),
      client: MockClient((req) async {
        final copy = http.Request(req.method, req.url)
          ..headers.addAll(req.headers)
          ..bodyBytes = req.bodyBytes;
        final res = await http.Response.fromStream(
          await drive.client.send(copy),
        );
        if (req.method != 'GET' || !req.url.path.endsWith('/files')) {
          return res;
        }
        sizes.add(req.url.queryParameters['pageSize'] ?? '');
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        for (final f in body['files'] as List) {
          final item = drive.items[(f as Map)['id']]!;
          f['name'] = item.name;
          f['mimeType'] = item.mimeType;
        }
        return http.Response(jsonEncode(body), 200, headers: res.headers);
      }),
    );
    // One side file per page: the walk must not ask for one file at a time.
    drive.maxPageSize = 1;
    for (var i = 0; i < 3; i++) {
      drive.items['s$i'] = FakeItem(name: '._f$i', parents: [_p2]);
    }
    expect(await bulk.isFolderEmpty(_p2), isTrue);
    expect(sizes, ['1', '1000', '1000']);
  });

  test('the cleanup trash goes through with a side file inside', () async {
    drive.items[_dsKey] = FakeItem(name: _dsStore, parents: [_p2]);
    final db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    addTearDown(db.close);
    ensureLibrarySchema(db);
    upsertFolders(db, [
      {'id': _p2, 'name': 'P2'},
    ]);
    final j = OperationJournal(db);
    final id = j.record(
      OpKind.trash,
      _p2,
      before: {'trashed': 0},
      after: {'trashed': 1, 'requireEmptyFolder': true},
    );
    expect(await j.execute(id, api.execute), OpState.done);
    expect(drive.items[_p2]!.trashed, isTrue);
  });
}
