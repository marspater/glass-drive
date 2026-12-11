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

void main() {
  late Directory tmp;
  late LibraryDatabase lib;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_smart_audit_');
    final dbPath = p.join(tmp.path, 'library.db');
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
    lib = LibraryDatabase(
      dbPath: dbPath,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
    )..initialize();
  });

  tearDown(() {
    lib.close();
    tmp.deleteSync(recursive: true);
  });

  const all = FileQuery(scope: LibraryScope.allFiles, recursive: true);
  const shared = FileQuery(scope: LibraryScope.sharedWebOnly);

  List<String> search(String q) => <String>[
    for (final f
        in lib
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
  (List<String>, List<String>) both(_F field, _O op, String value) {
    final g = SmartFolderGroup(
      rules: [SmartFolderRule(field: field, operator: op, value: value)],
    );
    final c = SmartFolderSqlCompiler.compile(g);
    final sql = <String>[
      for (final r in lib.database.select(
        'SELECT f.id FROM files f LEFT JOIN file_local l ON l.file_id = f.id '
        'WHERE ${c.whereClause}',
        c.args,
      ))
        r['id'] as String,
    ]..sort();
    // Every row: All files leaves out files outside My Drive.
    final files = {
      for (final q in [all, shared])
        for (final f in lib.queryFiles(q).files) f.id: f,
    }.values;
    final mem = <String>[
      for (final f in files)
        if (matchesSmartFolderGroup(f, g)) f.id,
    ]..sort();
    return (sql, mem);
  }

  void expectBoth(_F field, _O op, String value, List<String> want) {
    final (sql, mem) = both(field, op, value);
    final why = '${field.apiKey} ${op.apiKey} "$value"';
    expect(sql, want, reason: 'sql $why');
    expect(mem, want, reason: 'memory $why');
  }

  group('S8 folder path is the parent folder', () {
    test('rule compares against the parent path, not the file name', () {
      expectBoth(_F.path, _O.equals, 'Trips/2026', ['beach']);
      expectBoth(_F.path, _O.contains, 'beach', []);
      expectBoth(_F.path, _O.endsWith, '2026', ['beach']);
      // Root-level My Drive files only, not files outside My Drive.
      expectBoth(_F.path, _O.isEmpty, '', ['uhd']);
      expectBoth(_F.path, _O.isNotEmpty, '', ['beach', 'inoil']);
    });

    test('whitespace-only parent folder is not the root', () {
      lib.database.execute(
        "INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time, trashed) "
        "VALUES ('ws', ' ', 'root', ' ', 1, '2026-01-01T00:00:00Z', 0)",
      );
      lib.database.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, trashed, width, height, duration_ms) "
        "VALUES ('wsclip', 'clip.mp4', 'ws', ' /clip.mp4', 1, 'video/mp4', 10, '2026-11-20T10:00:00Z', 0, 0, 0, 0)",
      );
      expectBoth(_F.path, _O.isEmpty, '', ['uhd']);
    });

    test('in: matches folders, not the file name', () {
      expect(search('in:beach'), isEmpty);
      expect(search('in:2026'), ['beach']);
    });
  });

  group('S9 resolution keywords respect the operator', () {
    test('is / is not use the exact tier, at least stays open', () {
      expectBoth(_F.resolution, _O.equals, '1080p', ['beach']);
      expectBoth(_F.resolution, _O.notEquals, '1080p', [
        'inoil',
        'shared',
        'uhd',
      ]);
      expectBoth(_F.resolution, _O.greaterOrEqual, '1080p', ['beach', 'uhd']);
      expectBoth(_F.resolution, _O.equals, '720p', ['inoil']);
      expectBoth(_F.resolution, _O.equals, '4k', ['uhd']);
    });
  });

  group('S15 case folding is Unicode-aware', () {
    test('name and path rules fold non-ASCII letters in SQL and memory', () {
      expectBoth(_F.name, _O.contains, 'öl', ['uhd']);
      expectBoth(_F.name, _O.equals, 'ölwechsel.mp4', ['uhd']);
      expectBoth(_F.name, _O.startsWith, 'Öl', ['uhd']);
      expectBoth(_F.name, _O.notContains, 'öl', ['beach', 'inoil', 'shared']);
      expectBoth(_F.path, _O.equals, 'ölwechsel', ['inoil']);
    });

    test('LIKE wildcards in the value stay literal', () {
      expectBoth(_F.name, _O.contains, '%', []);
      expectBoth(_F.name, _O.contains, '_', []);
    });

    test('tag rules fold non-ASCII letters', () {
      lib.database.execute("INSERT INTO tags(id, name) VALUES(1, 'Ärger')");
      lib.database.execute(
        "INSERT INTO file_tags(file_id, tag_id) VALUES('beach', 1)",
      );
      for (final op in [_O.equals, _O.contains, _O.startsWith]) {
        final c = SmartFolderSqlCompiler.compile(
          SmartFolderGroup(
            rules: [SmartFolderRule(field: _F.tag, operator: op, value: 'ä')],
          ),
        );
        final rows = lib.database.select(
          'SELECT f.id FROM files f WHERE ${c.whereClause}',
          c.args,
        );
        expect(
          rows.map((r) => r['id']).toList(),
          op == _O.equals ? isEmpty : ['beach'],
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
        lib.database
            .select('SELECT f.id FROM files f WHERE ${c.whereClause}', c.args)
            .map((r) => r['id']),
        ['beach'],
      );
    });

    test('search phrases, negations and in: fold non-ASCII letters', () {
      expect(search('"ölwechsel"'), ['inoil', 'uhd']);
      expect(search('-ölwechsel'), ['beach', 'shared']);
      expect(search('in:ölwechsel'), ['inoil']);
    });
  });

  group('S31 formatBytes rounds before picking the unit', () {
    test('values that round up to the next unit move up', () {
      expect(formatBytes(1048575), '1.0 MB');
      expect(formatBytes((99.97 * 1024).round()), '100 KB');
      expect(formatBytes(1023), '1023 B');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(500 * _mb), '500 MB');
    });
  });

  group('S32 huge sizes do not throw', () {
    test('rules report the value as invalid', () {
      final huge = '9' * 400;
      final rule = SmartFolderRule(
        field: _F.sizeBytes,
        operator: _O.greaterThan,
        value: '${huge}tb',
      );
      expect(SmartFolderSqlCompiler.validateRule(rule), isNotNull);
      expectBoth(_F.sizeBytes, _O.greaterThan, '${huge}tb', []);
      expectBoth(_F.sizeBytes, _O.greaterThan, '99999999999tb', []);
    });

    test('search skips the token', () {
      final huge = '9' * 400;
      final parsed = SmartSearchParser.parse('>${huge}gb <${huge}m');
      expect(parsed.minSizeBytes, isNull);
      expect(parsed.maxDurationMs, isNull);
    });
  });

  group('S33 equals on size and duration uses the typed precision', () {
    test('size equals covers the range that displays as the value', () {
      expectBoth(_F.sizeBytes, _O.equals, '500mb', ['beach']);
      expectBoth(_F.sizeBytes, _O.equals, '1mb', ['uhd']);
      expectBoth(_F.sizeBytes, _O.equals, '10', ['inoil', 'shared']);
      expectBoth(_F.sizeBytes, _O.notEquals, '500mb', [
        'inoil',
        'shared',
        'uhd',
      ]);
    });

    test('duration equals covers the whole typed unit', () {
      expectBoth(_F.durationMs, _O.equals, '10m', ['beach']);
      expectBoth(_F.durationMs, _O.equals, '1.5m', ['uhd']);
      expectBoth(_F.durationMs, _O.equals, '1:30', ['uhd']);
      expectBoth(_F.durationMs, _O.equals, '1s', ['inoil']);
      expectBoth(_F.durationMs, _O.notEquals, '10m', [
        'inoil',
        'shared',
        'uhd',
      ]);
    });
  });
}
