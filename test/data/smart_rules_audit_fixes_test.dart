import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/smart_search_parser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef _F = SmartRuleField;
typedef _O = SmartRuleOperator;

const _mb = 1024 * 1024;
const _uhd = 'uhd';
const _beach = 'beach';
const _inoil = 'inoil';
const _sharedId = 'shared';
const _p1080 = '1080p';
const _idCol = 'id';

late Directory _tmp;
late LibraryDatabase _lib;

const _all = FileQuery(scope: LibraryScope.allFiles, recursive: true);
const _shared = FileQuery(scope: LibraryScope.sharedWebOnly);

List<String> _search(String q) => <String>[
  for (final f
      in _lib
          .queryFiles(
            FileQuery(
              scope: LibraryScope.allFiles,
              recursive: true,
              searchQuery: q,
              searchAllDrive: true,
            ),
          )
          .files)
    f.id,
]..sort();

// Same group through the real connection and the in-memory evaluator.
(List<String>, List<String>) _both(_F field, _O op, String value) {
  final g = SmartFolderGroup(
    rules: [SmartFolderRule(field: field, operator: op, value: value)],
  );
  final c = SmartFolderSqlCompiler.compile(g);
  final sql = <String>[
    for (final r in _lib.database.select(
      'SELECT f.id FROM files f LEFT JOIN file_local l ON l.file_id = f.id '
      'WHERE ${c.whereClause}',
      c.args,
    ))
      r[_idCol] as String,
  ]..sort();
  // Every row: All files leaves out files outside My Drive.
  final files = {
    for (final q in [_all, _shared])
      for (final f in _lib.queryFiles(q).files) f.id: f,
  }.values;
  final mem = <String>[
    for (final f in files)
      if (matchesSmartFolderGroup(f, g)) f.id,
  ]..sort();
  return (sql, mem);
}

void _expectBoth(_F field, _O op, String value, List<String> want) {
  final (sql, mem) = _both(field, op, value);
  final why = '${field.apiKey} ${op.apiKey} "$value"';
  expect(sql, want, reason: 'sql $why');
  expect(mem, want, reason: 'memory $why');
}

void _groupS8() {
  group('S8 folder path is the parent folder', () {
    test('rule compares against the parent path, not the file name', () {
      _expectBoth(_F.path, _O.equals, 'Trips/2026', [_beach]);
      _expectBoth(_F.path, _O.contains, _beach, []);
      _expectBoth(_F.path, _O.endsWith, '2026', [_beach]);
      // Root-level My Drive files only, not files outside My Drive.
      _expectBoth(_F.path, _O.isEmpty, '', [_uhd]);
      _expectBoth(_F.path, _O.isNotEmpty, '', [_beach, _inoil]);
    });

    test('whitespace-only parent folder is not the root', () {
      _lib.database.execute(
        "INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time, trashed) "
        "VALUES ('ws', ' ', 'root', ' ', 1, '2026-01-01T00:00:00Z', 0)",
      );
      _lib.database.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed, width, height, duration_ms) "
        "VALUES ('wsclip', 'clip.mp4', 'ws', ' /clip.mp4', 1, 'video/mp4', 10, '2026-11-20T10:00:00Z', 0, 0, 0, 0)",
      );
      _expectBoth(_F.path, _O.isEmpty, '', [_uhd]);
    });

    test('in: matches folders, not the file name', () {
      expect(_search('in:beach'), isEmpty);
      expect(_search('in:2026'), [_beach]);
    });
  });
}

void _groupS9() {
  group('S9 resolution keywords respect the operator', () {
    test('is / is not use the exact tier, at least stays open', () {
      _expectBoth(_F.resolution, _O.equals, _p1080, [_beach]);
      _expectBoth(_F.resolution, _O.notEquals, _p1080, [
        _inoil,
        _sharedId,
        _uhd,
      ]);
      _expectBoth(_F.resolution, _O.greaterOrEqual, _p1080, [_beach, _uhd]);
      _expectBoth(_F.resolution, _O.equals, '720p', [_inoil]);
      _expectBoth(_F.resolution, _O.equals, '4k', [_uhd]);
    });
  });
}

void _groupS15() {
  group('S15 case folding is Unicode-aware', () {
    test('name and path rules fold non-ASCII letters in SQL and memory', () {
      _expectBoth(_F.name, _O.contains, 'öl', [_uhd]);
      _expectBoth(_F.name, _O.equals, 'ölwechsel.mp4', [_uhd]);
      _expectBoth(_F.name, _O.startsWith, 'Öl', [_uhd]);
      _expectBoth(_F.name, _O.notContains, 'öl', [_beach, _inoil, _sharedId]);
      _expectBoth(_F.path, _O.equals, 'ölwechsel', [_inoil]);
    });

    test('LIKE wildcards in the value stay literal', () {
      _expectBoth(_F.name, _O.contains, '%', []);
      _expectBoth(_F.name, _O.contains, '_', []);
    });

    test('tag rules fold non-ASCII letters', () {
      _lib.database.execute("INSERT INTO tags(id, name) VALUES(1, 'Ärger')");
      _lib.database.execute(
        "INSERT INTO file_tags(file_id, tag_id) VALUES('beach', 1)",
      );
      for (final op in [_O.equals, _O.contains, _O.startsWith]) {
        final c = SmartFolderSqlCompiler.compile(
          SmartFolderGroup(
            rules: [SmartFolderRule(field: _F.tag, operator: op, value: 'ä')],
          ),
        );
        final rows = _lib.database.select(
          'SELECT f.id FROM files f WHERE ${c.whereClause}',
          c.args,
        );
        expect(
          rows.map((r) => r[_idCol]).toList(),
          op == _O.equals ? isEmpty : [_beach],
          reason: op.apiKey,
        );
      }
      final c = SmartFolderSqlCompiler.compile(
        const SmartFolderGroup(
          rules: [
            SmartFolderRule(field: _F.tag, operator: _O.equals, value: 'ärger'),
          ],
        ),
      );
      expect(
        _lib.database
            .select('SELECT f.id FROM files f WHERE ${c.whereClause}', c.args)
            .map((r) => r[_idCol]),
        [_beach],
      );
    });

    test('search phrases, negations and in: fold non-ASCII letters', () {
      expect(_search('"ölwechsel"'), [_inoil, _uhd]);
      expect(_search('-ölwechsel'), [_beach, _sharedId]);
      expect(_search('in:ölwechsel'), [_inoil]);
    });
  });
}

void _groupS31() {
  group('S31 formatBytes rounds before picking the unit', () {
    test('values that round up to the next unit move up', () {
      expect(formatBytes(1048575), '1.0 MB');
      expect(formatBytes((99.97 * 1024).round()), '100 KB');
      expect(formatBytes(1023), '1023 B');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(500 * _mb), '500 MB');
    });
  });
}

void _groupS32() {
  group('S32 huge sizes do not throw', () {
    test('rules report the value as invalid', () {
      final huge = '9' * 400;
      final rule = SmartFolderRule(
        field: _F.sizeBytes,
        operator: _O.greaterThan,
        value: '${huge}tb',
      );
      expect(SmartFolderSqlCompiler.validateRule(rule), isNotNull);
      _expectBoth(_F.sizeBytes, _O.greaterThan, '${huge}tb', []);
      _expectBoth(_F.sizeBytes, _O.greaterThan, '99999999999tb', []);
    });

    test('search skips the token', () {
      final huge = '9' * 400;
      final parsed = SmartSearchParser.parse('size:>${huge}gb <${huge}m');
      expect(parsed.minSizeBytes, isNull);
      expect(parsed.maxDurationMs, isNull);
      expect(SmartSearchParser.parse('size:>1gb').minSizeBytes, 1073741824);
    });
  });
}

void _groupS33() {
  group('S33 equals on size and duration uses the typed precision', () {
    test('size equals covers the range that displays as the value', () {
      _expectBoth(_F.sizeBytes, _O.equals, '500mb', [_beach]);
      _expectBoth(_F.sizeBytes, _O.equals, '1mb', [_uhd]);
      _expectBoth(_F.sizeBytes, _O.equals, '10', [_inoil, _sharedId]);
      _expectBoth(_F.sizeBytes, _O.notEquals, '500mb', [
        _inoil,
        _sharedId,
        _uhd,
      ]);
    });

    test(
      'a typed fraction of a byte or millisecond matches no whole count',
      () {
        _expectBoth(_F.sizeBytes, _O.equals, '10.5b', []);
        _expectBoth(_F.sizeBytes, _O.notEquals, '10.5b', [
          _beach,
          _inoil,
          _sharedId,
          _uhd,
        ]);
        _expectBoth(_F.durationMs, _O.equals, '1000.4', []);
        _expectBoth(_F.durationMs, _O.equals, '1000.0', [_inoil]);
        // Trailing zeros are no extra precision.
        _expectBoth(_F.durationMs, _O.equals, '1000.000000ms', [_inoil]);
        _expectBoth(_F.durationMs, _O.equals, '1000.400000', []);
      },
    );

    test('duration equals covers the whole typed unit', () {
      _expectBoth(_F.durationMs, _O.equals, '10m', [_beach]);
      _expectBoth(_F.durationMs, _O.equals, '1.5m', [_uhd]);
      _expectBoth(_F.durationMs, _O.equals, '1:30', [_uhd]);
      _expectBoth(_F.durationMs, _O.equals, '1s', [_inoil]);
      _expectBoth(_F.durationMs, _O.notEquals, '10m', [
        _inoil,
        _sharedId,
        _uhd,
      ]);
    });

    test(
      'an operator a number has no meaning for is refused, not compared',
      () {
        const rule = SmartFolderRule(
          field: _F.sizeBytes,
          operator: _O.contains,
          value: '5mb',
        );
        expect(SmartFolderSqlCompiler.validateRule(rule), isNotNull);
        const group = SmartFolderGroup(rules: [rule]);
        expect(SmartFolderSqlCompiler.compile(group).whereClause, '0');
        final files = {
          for (final q in [_all, _shared])
            for (final f in _lib.queryFiles(q).files) f.id: f,
        }.values;
        expect(files.where((f) => matchesSmartFolderGroup(f, group)), isEmpty);
      },
    );

    test(
      'a refused rule leaves no argument to shift the rest of the group',
      () {
        // Refused alone, but in an OR group it must not take the name's `?`.
        const group = SmartFolderGroup(
          combinator: SmartRuleCombinator.or,
          rules: [
            SmartFolderRule(
              field: _F.sizeBytes,
              operator: _O.contains,
              value: '5mb',
            ),
            SmartFolderRule(
              field: _F.name,
              operator: _O.equals,
              value: 'beach.mp4',
            ),
          ],
        );
        final c = SmartFolderSqlCompiler.compile(group);
        final rows = _lib.database.select(
          'SELECT f.id FROM files f LEFT JOIN file_local l ON l.file_id = f.id '
          'WHERE ${c.whereClause}',
          c.args,
        );
        expect(rows.map((r) => r[_idCol]), [_beach]);
      },
    );
  });
}

void main() {
  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('dg_smart_audit_');
    final dbPath = p.join(_tmp.path, 'library.db');
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root')");
    db.execute('''
      INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time, trashed) VALUES
      ('trips', 'Trips', 'root', 'Trips', 1, '2026-01-01T00:00:00Z', 0),
      ('y2026', '2026', 'trips', 'Trips/2026', 1, '2026-01-01T00:00:00Z', 0),
      ('autos', 'Ölwechsel', 'root', 'Ölwechsel', 1, '2026-01-01T00:00:00Z', 0)
    ''');
    db.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed, width, height, duration_ms) VALUES
      ('beach', 'beach.mp4', 'y2026', 'Trips/2026/beach.mp4', 1, 'video/mp4', ${500 * _mb}, '2026-11-20T10:00:00Z', 0, 1920, 1080, ${10 * 60000 + 30000}),
      ('uhd', 'ÖLWECHSEL.mp4', 'root', 'ÖLWECHSEL.mp4', 1, 'video/mp4', ${_mb - 1}, '2026-11-20T10:00:00Z', 0, 3840, 2160, 90000),
      ('inoil', 'clip.mp4', 'autos', 'Ölwechsel/clip.mp4', 1, 'video/mp4', 10, '2026-11-20T10:00:00Z', 0, 1280, 720, 1000),
      ('shared', 'shared.mp4', NULL, '', 0, 'video/mp4', 10, '2026-11-20T10:00:00Z', 0, 0, 0, 0)
    ''');
    db.close();
    _lib = LibraryDatabase(
      dbPath: dbPath,
      thumbsDirPath: p.join(_tmp.path, 'thumbs'),
    )..initialize();
  });

  tearDown(() {
    _lib.close();
    _tmp.deleteSync(recursive: true);
  });

  _groupS8();
  _groupS9();
  _groupS15();
  _groupS31();
  _groupS32();
  _groupS33();
}
