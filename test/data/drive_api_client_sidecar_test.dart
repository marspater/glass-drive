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

/// Cleanup lists a folder holding only Finder side files as empty (sync does
/// not index them); Drive must agree, or the cleanup is refused.
void main() {
  late Directory tmp;
  late FakeDrive drive;
  late DriveApiClient api;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_sidecar_');
    drive = FakeDrive()
      ..items['p2'] = FakeItem(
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
    drive.items['ds'] = FakeItem(name: '.DS_Store', parents: ['p2']);
    drive.items['ad'] = FakeItem(name: '._clip.mp4', parents: ['p2']);
    expect(await api.isFolderEmpty('p2'), isTrue);
  });

  test('a real child after side files is still found', () async {
    drive.items['ds'] = FakeItem(name: '.DS_Store', parents: ['p2']);
    drive.items['ad'] = FakeItem(name: '._clip.mp4', parents: ['p2']);
    drive.items['real'] = FakeItem(name: 'clip.mp4', parents: ['p2']);
    expect(await api.isFolderEmpty('p2'), isFalse);
  });

  test('a folder named like a side file is a real child', () async {
    drive.items['dsdir'] = FakeItem(
      name: '.DS_Store',
      parents: ['p2'],
      mimeType: 'application/vnd.google-apps.folder',
    );
    expect(await api.isFolderEmpty('p2'), isFalse);
  });

  test('the cleanup trash goes through with a side file inside', () async {
    drive.items['ds'] = FakeItem(name: '.DS_Store', parents: ['p2']);
    final db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    addTearDown(db.close);
    ensureLibrarySchema(db);
    upsertFolders(db, [
      {'id': 'p2', 'name': 'P2'},
    ]);
    final j = OperationJournal(db);
    final id = j.record(
      OpKind.trash,
      'p2',
      before: {'trashed': 0},
      after: {'trashed': 1, 'requireEmptyFolder': true},
    );
    expect(await j.execute(id, api.execute), OpState.done);
    expect(drive.items['p2']!.trashed, isTrue);
  });
}
