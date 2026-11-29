import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:drive_glass/data/library_database.dart';

void main() {
  late Database db;
  setUp(() => db = sqlite3.openInMemory()..execute('CREATE TABLE t(v)'));
  tearDown(() => db.close());

  test('commits on return and rolls back on throw', () {
    expect(
      inImmediateTransaction(db, () {
        db.execute('INSERT INTO t VALUES (1)');
        return 7;
      }),
      7,
    );
    expect(
      () => inImmediateTransaction<void>(db, () {
        db.execute('INSERT INTO t VALUES (2)');
        throw StateError('boom');
      }),
      throwsStateError,
    );
    expect(db.select('SELECT v FROM t').map((r) => r['v']), [1]);
    expect(db.autocommit, isTrue);
  });

  test('the original error survives a transaction SQLite already ended', () {
    expect(
      () => inImmediateTransaction<void>(db, () {
        db.execute('ROLLBACK;'); // what SQLite does itself on SQLITE_FULL
        throw StateError('original');
      }),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', 'original'),
      ),
    );
  });
}
