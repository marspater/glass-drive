import 'package:flutter/foundation.dart';

import '../core/models/drive_models.dart';
import 'path_utils.dart';

enum SmartRuleCombinator {
  and('and', 'All (AND)'),
  or('or', 'Any (OR)');

  const SmartRuleCombinator(this.apiKey, this.label);
  final String apiKey;
  final String label;

  static SmartRuleCombinator fromApiKey(String? key) {
    for (final value in SmartRuleCombinator.values) {
      if (value.apiKey == key) return value;
    }
    return SmartRuleCombinator.and;
  }
}

enum SmartRuleField {
  name('name', 'Name'),
  path('path', 'Folder Path'),
  mimeType('mime_type', 'File Type'),
  extension('extension', 'Extension'),
  sizeBytes('size', 'File Size'),
  durationMs('duration_ms', 'Duration'),
  resolution('resolution', 'Resolution'),
  starred('starred', 'Favorited'),
  rating('rating', 'Rating'),
  colorLabel('color_label', 'Color Label'),
  tag('tag', 'Tag'),
  watched('watched', 'Watched'),
  modifiedTime('modified_time', 'Date Modified'),
  createdTime('created_time', 'Date Created'),
  inMyDrive('in_my_drive', 'In My Drive');

  const SmartRuleField(this.apiKey, this.label);
  final String apiKey;
  final String label;

  static SmartRuleField fromApiKey(String? key) {
    for (final value in SmartRuleField.values) {
      if (value.apiKey == key) return value;
    }
    return SmartRuleField.name;
  }
}

enum SmartRuleOperator {
  contains('contains', 'contains'),
  notContains('not_contains', 'does not contain'),
  equals('equals', 'is'),
  notEquals('not_equals', 'is not'),
  startsWith('starts_with', 'starts with'),
  endsWith('ends_with', 'ends with'),
  greaterThan('gt', 'is greater than'),
  greaterOrEqual('gte', 'is at least'),
  lessThan('lt', 'is less than'),
  lessOrEqual('lte', 'is at most'),
  isTrue('is_true', 'is yes'),
  isFalse('is_false', 'is no'),
  isEmpty('is_empty', 'is empty'),
  isNotEmpty('is_not_empty', 'is not empty'),
  inLastDays('in_last_days', 'in the last (days)');

  const SmartRuleOperator(this.apiKey, this.label);
  final String apiKey;
  final String label;

  static SmartRuleOperator fromApiKey(String? key) {
    for (final value in SmartRuleOperator.values) {
      if (value.apiKey == key) return value;
    }
    return SmartRuleOperator.contains;
  }
}

/// Single predicate rule inside a [SmartFolderGroup].
@immutable
class SmartFolderRule {
  const SmartFolderRule({
    required this.field,
    required this.operator,
    this.value = '',
  });

  factory SmartFolderRule.fromJson(Map<String, dynamic> json) {
    return SmartFolderRule(
      field: SmartRuleField.fromApiKey(json['field'] as String?),
      operator: SmartRuleOperator.fromApiKey(json['operator'] as String?),
      value: (json['value'] as String?) ?? '',
    );
  }

  final SmartRuleField field;
  final SmartRuleOperator operator;
  final String value;

  SmartFolderRule copyWith({
    SmartRuleField? field,
    SmartRuleOperator? operator,
    String? value,
  }) {
    return SmartFolderRule(
      field: field ?? this.field,
      operator: operator ?? this.operator,
      value: value ?? this.value,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'field': field.apiKey,
    'operator': operator.apiKey,
    'value': value,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SmartFolderRule &&
            other.field == field &&
            other.operator == operator &&
            other.value == value);
  }

  @override
  int get hashCode => Object.hash(field, operator, value);
}

/// Boolean AND/OR rule group supporting up to 1 level of nested sub-groups.
@immutable
class SmartFolderGroup {
  const SmartFolderGroup({
    this.combinator = SmartRuleCombinator.and,
    this.rules = const <SmartFolderRule>[],
    this.groups = const <SmartFolderGroup>[],
  });

  factory SmartFolderGroup.fromJson(Map<String, dynamic> json) {
    final rawRules = json['rules'];
    final rawGroups = json['groups'];
    return SmartFolderGroup(
      combinator: SmartRuleCombinator.fromApiKey(json['combinator'] as String?),
      rules: rawRules is List
          ? rawRules
                .whereType<Map<String, dynamic>>()
                .map(SmartFolderRule.fromJson)
                .toList()
          : const <SmartFolderRule>[],
      groups: rawGroups is List
          ? rawGroups
                .whereType<Map<String, dynamic>>()
                .map(SmartFolderGroup.fromJson)
                .toList()
          : const <SmartFolderGroup>[],
    );
  }

  final SmartRuleCombinator combinator;
  final List<SmartFolderRule> rules;
  final List<SmartFolderGroup> groups;

  bool get isEmpty => rules.isEmpty && groups.every((g) => g.isEmpty);

  /// True when nesting does not exceed 1 sub-group level.
  bool get isValidDepth => groups.every((g) => g.groups.isEmpty);

  SmartFolderGroup copyWith({
    SmartRuleCombinator? combinator,
    List<SmartFolderRule>? rules,
    List<SmartFolderGroup>? groups,
  }) {
    return SmartFolderGroup(
      combinator: combinator ?? this.combinator,
      rules: rules ?? this.rules,
      groups: groups ?? this.groups,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'combinator': combinator.apiKey,
    'rules': <Map<String, dynamic>>[for (final r in rules) r.toJson()],
    'groups': <Map<String, dynamic>>[for (final g in groups) g.toJson()],
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SmartFolderGroup &&
            other.combinator == combinator &&
            listEquals(other.rules, rules) &&
            listEquals(other.groups, groups));
  }

  @override
  int get hashCode =>
      Object.hash(combinator, Object.hashAll(rules), Object.hashAll(groups));
}

/// Persisted Smart Folder definition backed by SQLite `smart_folders`.
@immutable
class SmartFolder {
  const SmartFolder({
    this.id,
    required this.name,
    required this.rules,
    this.sort = VideoSort.modifiedDesc,
    this.createdAt = 0,
  });

  factory SmartFolder.fromJson(Map<String, dynamic> json) {
    final rawRules = json['rules'];
    return SmartFolder(
      id: (json['id'] as num?)?.toInt(),
      name: (json['name'] as String?) ?? '',
      rules: rawRules is Map<String, dynamic>
          ? SmartFolderGroup.fromJson(rawRules)
          : const SmartFolderGroup(),
      sort: VideoSort.fromApiKey(json['sort'] as String?),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }

  final int? id;
  final String name;
  final SmartFolderGroup rules;
  final VideoSort sort;
  final int createdAt;

  SmartFolder copyWith({
    int? id,
    bool clearId = false,
    String? name,
    SmartFolderGroup? rules,
    VideoSort? sort,
    int? createdAt,
  }) {
    return SmartFolder(
      id: clearId ? null : (id ?? this.id),
      name: name ?? this.name,
      rules: rules ?? this.rules,
      sort: sort ?? this.sort,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (id != null) 'id': id,
    'name': name,
    'rules': rules.toJson(),
    'sort': sort.apiKey,
    'createdAt': createdAt,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SmartFolder &&
            other.id == id &&
            other.name == name &&
            other.rules == rules &&
            other.sort == sort &&
            other.createdAt == createdAt);
  }

  @override
  int get hashCode => Object.hash(id, name, rules, sort, createdAt);
}

/// Parameterized SQL `WHERE` clause compiled from a [SmartFolderGroup].
class CompiledSmartFolderSql {
  const CompiledSmartFolderSql({required this.whereClause, required this.args});

  final String whereClause;
  final List<Object?> args;
}

/// Compiles [SmartFolderGroup] rules into parameterized SQLite `WHERE` clauses
/// over `files f`, `file_local l`, and `file_tags`/`tags`.
class SmartFolderSqlCompiler {
  /// Why [rule] cannot be evaluated, or null when it can. The editor should
  /// refuse to save such a rule: an unparsable one makes its group match
  /// nothing, and one left empty is ignored.
  static String? validateRule(SmartFolderRule rule) {
    final args = <Object?>[];
    if (_compileRule(rule, args: args, nowUtc: DateTime.now().toUtc()) !=
        null) {
      return null;
    }
    final what = '${rule.field.label} ${rule.operator.label}';
    return switch (rule.field) {
      _ when rule.operator == SmartRuleOperator.inLastDays =>
        '$what: enter a number of days.',
      SmartRuleField.sizeBytes => '$what: enter a size such as 500mb or 2gb.',
      SmartRuleField.durationMs =>
        '$what: enter a duration such as 90s, 10m or 1:30:00.',
      SmartRuleField.rating => '$what: enter a rating from 0 to 5.',
      SmartRuleField.resolution =>
        '$what: enter 4k, 1080p, 720p, portrait, landscape or a pixel count.',
      SmartRuleField.modifiedTime ||
      SmartRuleField.createdTime => '$what: enter a date as YYYY-MM-DD.',
      _ => '$what: enter a value.',
    };
  }

  static CompiledSmartFolderSql compile(
    SmartFolderGroup group, {
    DateTime? nowUtc,
  }) {
    final args = <Object?>[];
    final clause = _compileGroup(
      group,
      depth: 0,
      args: args,
      nowUtc: (nowUtc ?? DateTime.now()).toUtc(),
    );
    return CompiledSmartFolderSql(
      // No rules is the whole library; only blank ones is nothing.
      whereClause: clause ?? (group.isEmpty ? '1=1' : '0'),
      args: args,
    );
  }

  static String? _compileGroup(
    SmartFolderGroup group, {
    required int depth,
    required List<Object?> args,
    required DateTime nowUtc,
  }) {
    if (depth > 1) {
      throw ArgumentError('SmartFolderGroup supports at most 1 nesting level.');
    }

    final parts = <String>[];
    for (final rule in group.rules) {
      final compiled = _compileRule(rule, args: args, nowUtc: nowUtc);
      if (compiled != null) {
        parts.add(compiled);
      } else if (rule.value.trim().isNotEmpty) {
        parts.add('0'); // unparsable: match nothing, never the whole library
      }
    }
    for (final child in group.groups) {
      final compiledChild = _compileGroup(
        child,
        depth: depth + 1,
        args: args,
        nowUtc: nowUtc,
      );
      if (compiledChild != null) {
        parts.add(compiledChild);
      }
    }

    if (parts.isEmpty) return null;
    if (parts.length == 1) return parts.first;
    final joiner = group.combinator == SmartRuleCombinator.or
        ? ' OR '
        : ' AND ';
    return '(${parts.join(joiner)})';
  }

  static String? _compileRule(
    SmartFolderRule rule, {
    required List<Object?> args,
    required DateTime nowUtc,
  }) {
    final raw = rule.value.trim();
    final lower = raw.toLowerCase();

    switch (rule.field) {
      case SmartRuleField.name:
        return _compileTextExpr('f.name', rule.operator, raw, args);
      case SmartRuleField.path:
        return _compileTextExpr(
          "COALESCE(f.rel_path, '')",
          rule.operator,
          raw,
          args,
        );
      case SmartRuleField.mimeType:
        return _compileMimeRule(rule.operator, lower, args);
      case SmartRuleField.extension:
        final ext = lower.replaceFirst(RegExp(r'^\.'), '');
        if (ext.isEmpty) return null;
        final pat = '%.${escapeSqlLike(ext)}';
        if (rule.operator == SmartRuleOperator.notEquals ||
            rule.operator == SmartRuleOperator.notContains) {
          args.add(pat);
          return "LOWER(f.name) NOT LIKE ? ESCAPE '\\'";
        }
        args.add(pat);
        return "LOWER(f.name) LIKE ? ESCAPE '\\'";
      case SmartRuleField.sizeBytes:
        final bytes = _parseSizeBytes(raw);
        if (bytes == null) return null;
        return _compileNumericExpr(
          'COALESCE(f.size, 0)',
          rule.operator,
          bytes,
          args,
        );
      case SmartRuleField.durationMs:
        final ms = _parseDurationMs(raw);
        if (ms == null) return null;
        return _compileNumericExpr(
          'COALESCE(f.duration_ms, 0)',
          rule.operator,
          ms,
          args,
        );
      case SmartRuleField.resolution:
        return _compileResolutionRule(rule.operator, lower, args);
      case SmartRuleField.starred:
        return _compileBoolExpr('f.starred', rule.operator, lower) ??
            'f.starred = 1';
      case SmartRuleField.rating:
        final stars = int.tryParse(raw);
        if (stars == null) return null;
        return _compileNumericExpr(
          'COALESCE(l.rating, 0)',
          rule.operator,
          stars.clamp(0, 5),
          args,
        );
      case SmartRuleField.colorLabel:
        return _compileTextExpr(
          "COALESCE(l.color_label, '')",
          rule.operator,
          raw,
          args,
        );
      case SmartRuleField.tag:
        return _compileTagRule(rule.operator, raw, args);
      case SmartRuleField.watched:
        final wantWatched = _wantTrue(rule.operator, lower);
        return wantWatched
            ? 'COALESCE(l.last_opened, 0) > 0'
            : 'COALESCE(l.last_opened, 0) = 0';
      case SmartRuleField.modifiedTime:
        return _compileDateExpr(
          "COALESCE(f.modified_time, '')",
          rule.operator,
          raw,
          args,
          nowUtc,
        );
      case SmartRuleField.createdTime:
        return _compileDateExpr(
          "COALESCE(f.created_time, f.modified_time, '')",
          rule.operator,
          raw,
          args,
          nowUtc,
        );
      case SmartRuleField.inMyDrive:
        return _compileBoolExpr('f.in_my_drive', rule.operator, lower) ??
            'f.in_my_drive = 1';
    }
  }

  static String? _compileTextExpr(
    String col,
    SmartRuleOperator op,
    String raw,
    List<Object?> args,
  ) {
    switch (op) {
      case SmartRuleOperator.isEmpty:
        return "TRIM($col) = ''";
      case SmartRuleOperator.isNotEmpty:
        return "TRIM($col) != ''";
      case SmartRuleOperator.equals:
        args.add(raw);
        return '$col = ? COLLATE NOCASE';
      case SmartRuleOperator.notEquals:
        args.add(raw);
        return '$col != ? COLLATE NOCASE';
      case SmartRuleOperator.startsWith:
        args.add('${escapeSqlLike(raw)}%');
        return "$col LIKE ? ESCAPE '\\' COLLATE NOCASE";
      case SmartRuleOperator.endsWith:
        args.add('%${escapeSqlLike(raw)}');
        return "$col LIKE ? ESCAPE '\\' COLLATE NOCASE";
      case SmartRuleOperator.notContains:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(raw)}%');
        return "$col NOT LIKE ? ESCAPE '\\' COLLATE NOCASE";
      case SmartRuleOperator.contains:
      default:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(raw)}%');
        return "$col LIKE ? ESCAPE '\\' COLLATE NOCASE";
    }
  }

  static String? _compileMimeRule(
    SmartRuleOperator op,
    String lower,
    List<Object?> args,
  ) {
    if (op == SmartRuleOperator.isEmpty) {
      return "TRIM(COALESCE(f.mime_type, '')) = ''";
    }
    if (op == SmartRuleOperator.isNotEmpty) {
      return "TRIM(COALESCE(f.mime_type, '')) != ''";
    }
    if (lower.isEmpty) return null;

    if ((op == SmartRuleOperator.equals || op == SmartRuleOperator.notEquals) &&
        !lower.contains('/')) {
      final neg = op == SmartRuleOperator.notEquals;
      final prefixPattern = switch (lower) {
        'video' || 'videos' => 'video/%',
        'image' || 'images' || 'photo' || 'photos' => 'image/%',
        'audio' => 'audio/%',
        'pdf' => 'application/pdf',
        'folder' => 'application/vnd.google-apps.folder',
        'document' || 'doc' || 'docs' => '%document%',
        _ => null,
      };
      if (prefixPattern != null) {
        args.add(prefixPattern);
        return neg
            ? "LOWER(COALESCE(f.mime_type, '')) NOT LIKE ? ESCAPE '\\'"
            : "LOWER(COALESCE(f.mime_type, '')) LIKE ? ESCAPE '\\'";
      }
    }

    return _compileTextExpr("COALESCE(f.mime_type, '')", op, lower, args);
  }

  static String? _compileResolutionRule(
    SmartRuleOperator op,
    String lower,
    List<Object?> args,
  ) {
    if (lower.isEmpty) return null;
    final neg =
        op == SmartRuleOperator.notEquals ||
        op == SmartRuleOperator.notContains;
    final expr = switch (lower) {
      '4k' =>
        '(MAX(f.width, f.height) >= 3840 OR MIN(f.width, f.height) >= 2160)',
      '1080p' =>
        '(MAX(f.width, f.height) >= 1920 OR MIN(f.width, f.height) >= 1080)',
      '720p' =>
        '(MAX(f.width, f.height) >= 1280 OR MIN(f.width, f.height) >= 720)',
      'hd' =>
        '(MAX(f.width, f.height) >= 1280 OR MIN(f.width, f.height) >= 720)',
      'portrait' || 'vertical' => '(f.height > f.width AND f.width > 0)',
      'landscape' => '(f.width >= f.height AND f.width > 0)',
      _ => null,
    };
    if (expr != null) {
      return neg ? 'NOT $expr' : expr;
    }
    final px = int.tryParse(lower);
    if (px == null) return null;
    return _compileNumericExpr('MAX(f.width, f.height)', op, px, args);
  }

  static String _compileNumericExpr(
    String col,
    SmartRuleOperator op,
    int value,
    List<Object?> args,
  ) {
    args.add(value);
    return switch (op) {
      SmartRuleOperator.equals => '$col = ?',
      SmartRuleOperator.notEquals => '$col != ?',
      SmartRuleOperator.greaterThan => '$col > ?',
      SmartRuleOperator.greaterOrEqual => '$col >= ?',
      SmartRuleOperator.lessThan => '$col < ?',
      SmartRuleOperator.lessOrEqual => '$col <= ?',
      _ => '$col = ?',
    };
  }

  static String? _compileBoolExpr(
    String col,
    SmartRuleOperator op,
    String lower,
  ) {
    final want = _wantTrue(op, lower);
    return want ? '$col = 1' : '$col = 0';
  }

  static bool _wantTrue(SmartRuleOperator op, String lower) {
    if (op == SmartRuleOperator.isFalse) return false;
    if (op == SmartRuleOperator.isTrue) return true;
    if (lower == 'false' || lower == '0' || lower == 'no') {
      return op == SmartRuleOperator.notEquals;
    }
    return op != SmartRuleOperator.notEquals;
  }

  static String? _compileTagRule(
    SmartRuleOperator op,
    String raw,
    List<Object?> args,
  ) {
    switch (op) {
      case SmartRuleOperator.isEmpty:
        return 'NOT EXISTS (SELECT 1 FROM file_tags ft WHERE ft.file_id = f.id)';
      case SmartRuleOperator.isNotEmpty:
        return 'EXISTS (SELECT 1 FROM file_tags ft WHERE ft.file_id = f.id)';
      case SmartRuleOperator.notEquals:
        if (raw.isEmpty) return null;
        args.add(raw);
        return 'NOT EXISTS (SELECT 1 FROM file_tags ft JOIN tags t ON t.id = ft.tag_id '
            'WHERE ft.file_id = f.id AND t.name = ? COLLATE NOCASE)';
      case SmartRuleOperator.notContains:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(raw)}%');
        return 'NOT EXISTS (SELECT 1 FROM file_tags ft JOIN tags t ON t.id = ft.tag_id '
            "WHERE ft.file_id = f.id AND t.name LIKE ? ESCAPE '\\' COLLATE NOCASE)";
      case SmartRuleOperator.contains:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(raw)}%');
        return 'EXISTS (SELECT 1 FROM file_tags ft JOIN tags t ON t.id = ft.tag_id '
            "WHERE ft.file_id = f.id AND t.name LIKE ? ESCAPE '\\' COLLATE NOCASE)";
      case SmartRuleOperator.startsWith:
        if (raw.isEmpty) return null;
        args.add('${escapeSqlLike(raw)}%');
        return 'EXISTS (SELECT 1 FROM file_tags ft JOIN tags t ON t.id = ft.tag_id '
            "WHERE ft.file_id = f.id AND t.name LIKE ? ESCAPE '\\' COLLATE NOCASE)";
      case SmartRuleOperator.endsWith:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(raw)}');
        return 'EXISTS (SELECT 1 FROM file_tags ft JOIN tags t ON t.id = ft.tag_id '
            "WHERE ft.file_id = f.id AND t.name LIKE ? ESCAPE '\\' COLLATE NOCASE)";
      case SmartRuleOperator.equals:
      default:
        if (raw.isEmpty) return null;
        args.add(raw);
        return 'EXISTS (SELECT 1 FROM file_tags ft JOIN tags t ON t.id = ft.tag_id '
            'WHERE ft.file_id = f.id AND t.name = ? COLLATE NOCASE)';
    }
  }

  static String? _compileDateExpr(
    String col,
    SmartRuleOperator op,
    String raw,
    List<Object?> args,
    DateTime nowUtc,
  ) {
    if (op == SmartRuleOperator.inLastDays) {
      final days = int.tryParse(raw);
      if (days == null || days < 0) return null;
      final cutoff = nowUtc.subtract(Duration(days: days)).toIso8601String();
      args.add(cutoff);
      return '$col >= ?';
    }
    if (!_dayOperators.contains(op)) {
      return _compileTextExpr(col, op, raw, args);
    }
    final bounds = _localDayBounds(raw);
    if (bounds == null) return null;
    final (start, end) = bounds;
    switch (op) {
      case SmartRuleOperator.equals:
        args.addAll([start, end]);
        return '($col >= ? AND $col < ?)';
      case SmartRuleOperator.notEquals:
        args.addAll([start, end]);
        return 'NOT ($col >= ? AND $col < ?)';
      case SmartRuleOperator.greaterThan:
        args.add(end);
        return '$col >= ?';
      case SmartRuleOperator.greaterOrEqual:
        args.add(start);
        return '$col >= ?';
      case SmartRuleOperator.lessThan:
        args.add(start);
        return "($col != '' AND $col < ?)";
      default: // lessOrEqual
        args.add(end);
        return "($col != '' AND $col < ?)";
    }
  }
}

/// In-memory evaluator matching [SmartFolderSqlCompiler] semantics for tests/fakes.
bool matchesSmartFolderGroup(
  DriveFile file,
  SmartFolderGroup group, {
  DateTime? nowUtc,
}) {
  final refNow = (nowUtc ?? DateTime.now()).toUtc();
  return _evalGroup(file, group, depth: 0, nowUtc: refNow) ?? group.isEmpty;
}

/// Null when no rule in [group] counts, as the SQL compiler drops it.
bool? _evalGroup(
  DriveFile file,
  SmartFolderGroup group, {
  required int depth,
  required DateTime nowUtc,
}) {
  if (depth > 1) {
    throw ArgumentError('SmartFolderGroup supports at most 1 nesting level.');
  }
  final results = <bool>[];
  for (final r in group.rules) {
    final res = _evalRule(file, r, nowUtc: nowUtc);
    if (res != null) {
      results.add(res);
    } else if (r.value.trim().isNotEmpty) {
      results.add(false);
    }
  }
  for (final g in group.groups) {
    final res = _evalGroup(file, g, depth: depth + 1, nowUtc: nowUtc);
    if (res != null) results.add(res);
  }
  if (results.isEmpty) return null;
  return group.combinator == SmartRuleCombinator.or
      ? results.any((v) => v)
      : results.every((v) => v);
}

bool? _evalRule(
  DriveFile file,
  SmartFolderRule rule, {
  required DateTime nowUtc,
}) {
  final raw = rule.value.trim();
  final lower = raw.toLowerCase();

  switch (rule.field) {
    case SmartRuleField.name:
      return _evalText(file.name, rule.operator, raw);
    case SmartRuleField.path:
      return _evalText(file.relPath, rule.operator, raw);
    case SmartRuleField.mimeType:
      if (lower.isEmpty &&
          rule.operator != SmartRuleOperator.isEmpty &&
          rule.operator != SmartRuleOperator.isNotEmpty) {
        return null;
      }
      if ((rule.operator == SmartRuleOperator.equals ||
              rule.operator == SmartRuleOperator.notEquals) &&
          !lower.contains('/')) {
        final mime = file.mimeType.toLowerCase();
        final matched = switch (lower) {
          'video' || 'videos' => mime.startsWith('video/'),
          'image' ||
          'images' ||
          'photo' ||
          'photos' => mime.startsWith('image/'),
          'audio' => mime.startsWith('audio/'),
          'pdf' => mime == 'application/pdf',
          'folder' => mime == 'application/vnd.google-apps.folder',
          'document' || 'doc' || 'docs' => mime.contains('document'),
          _ => mime == lower,
        };
        return rule.operator == SmartRuleOperator.notEquals
            ? !matched
            : matched;
      }
      return _evalText(file.mimeType, rule.operator, raw);
    case SmartRuleField.extension:
      final ext = lower.replaceFirst(RegExp(r'^\.'), '');
      if (ext.isEmpty) return null;
      final ends = file.name.toLowerCase().endsWith('.$ext');
      return (rule.operator == SmartRuleOperator.notEquals ||
              rule.operator == SmartRuleOperator.notContains)
          ? !ends
          : ends;
    case SmartRuleField.sizeBytes:
      final bytes = _parseSizeBytes(raw);
      if (bytes == null) return null;
      return _evalNum(file.size, rule.operator, bytes);
    case SmartRuleField.durationMs:
      final ms = _parseDurationMs(raw);
      if (ms == null) return null;
      return _evalNum(file.durationMs, rule.operator, ms);
    case SmartRuleField.resolution:
      if (lower.isEmpty) return null;
      final maxD = file.width > file.height ? file.width : file.height;
      final minD = file.width < file.height ? file.width : file.height;
      final matched = switch (lower) {
        '4k' => maxD >= 3840 || minD >= 2160,
        '1080p' => maxD >= 1920 || minD >= 1080,
        '720p' || 'hd' => maxD >= 1280 || minD >= 720,
        'portrait' || 'vertical' => file.isPortrait,
        'landscape' => file.width >= file.height && file.width > 0,
        _ => null,
      };
      if (matched != null) {
        final neg =
            rule.operator == SmartRuleOperator.notEquals ||
            rule.operator == SmartRuleOperator.notContains;
        return neg ? !matched : matched;
      }
      final px = int.tryParse(lower);
      if (px == null) return null;
      return _evalNum(maxD, rule.operator, px);
    case SmartRuleField.starred:
      return file.starred ==
          SmartFolderSqlCompiler._wantTrue(rule.operator, lower);
    case SmartRuleField.rating:
      final stars = int.tryParse(raw);
      if (stars == null) return null;
      return _evalNum(file.rating, rule.operator, stars.clamp(0, 5));
    case SmartRuleField.colorLabel:
      return _evalText(file.colorLabel ?? '', rule.operator, raw);
    case SmartRuleField.tag:
      if (rule.operator == SmartRuleOperator.isEmpty) return file.tags.isEmpty;
      if (rule.operator == SmartRuleOperator.isNotEmpty) {
        return file.tags.isNotEmpty;
      }
      if (raw.isEmpty) return null;
      bool matchesAny(bool Function(String t) pred) => file.tags.any(pred);
      return switch (rule.operator) {
        SmartRuleOperator.notEquals => !matchesAny(
          (t) => t.toLowerCase() == lower,
        ),
        SmartRuleOperator.notContains => !matchesAny(
          (t) => t.toLowerCase().contains(lower),
        ),
        SmartRuleOperator.contains => matchesAny(
          (t) => t.toLowerCase().contains(lower),
        ),
        SmartRuleOperator.startsWith => matchesAny(
          (t) => t.toLowerCase().startsWith(lower),
        ),
        SmartRuleOperator.endsWith => matchesAny(
          (t) => t.toLowerCase().endsWith(lower),
        ),
        _ => matchesAny((t) => t.toLowerCase() == lower),
      };
    case SmartRuleField.watched:
      return (file.lastOpened > 0) ==
          SmartFolderSqlCompiler._wantTrue(rule.operator, lower);
    case SmartRuleField.modifiedTime:
      return _evalDate(file.modifiedTime, rule.operator, raw, nowUtc);
    case SmartRuleField.createdTime:
      return _evalDate(
        file.createdTime ?? file.modifiedTime,
        rule.operator,
        raw,
        nowUtc,
      );
    case SmartRuleField.inMyDrive:
      return file.inMyDrive ==
          SmartFolderSqlCompiler._wantTrue(rule.operator, lower);
  }
}

bool? _evalText(String actual, SmartRuleOperator op, String raw) {
  final actualLower = actual.toLowerCase();
  final rawLower = raw.toLowerCase();
  switch (op) {
    case SmartRuleOperator.isEmpty:
      return actual.trim().isEmpty;
    case SmartRuleOperator.isNotEmpty:
      return actual.trim().isNotEmpty;
    case SmartRuleOperator.equals:
      return actualLower == rawLower;
    case SmartRuleOperator.notEquals:
      return actualLower != rawLower;
    case SmartRuleOperator.startsWith:
      return actualLower.startsWith(rawLower);
    case SmartRuleOperator.endsWith:
      return actualLower.endsWith(rawLower);
    case SmartRuleOperator.notContains:
      return raw.isEmpty ? null : !actualLower.contains(rawLower);
    case SmartRuleOperator.contains:
    default:
      return raw.isEmpty ? null : actualLower.contains(rawLower);
  }
}

bool _evalNum(int actual, SmartRuleOperator op, int target) {
  return switch (op) {
    SmartRuleOperator.equals => actual == target,
    SmartRuleOperator.notEquals => actual != target,
    SmartRuleOperator.greaterThan => actual > target,
    SmartRuleOperator.greaterOrEqual => actual >= target,
    SmartRuleOperator.lessThan => actual < target,
    SmartRuleOperator.lessOrEqual => actual <= target,
    _ => actual == target,
  };
}

bool? _evalDate(
  String actual,
  SmartRuleOperator op,
  String raw,
  DateTime nowUtc,
) {
  if (op == SmartRuleOperator.inLastDays) {
    final days = int.tryParse(raw);
    if (days == null || days < 0) return null;
    final cutoff = nowUtc.subtract(Duration(days: days)).toIso8601String();
    return actual.compareTo(cutoff) >= 0;
  }
  if (!_dayOperators.contains(op)) return _evalText(actual, op, raw);
  final bounds = _localDayBounds(raw);
  if (bounds == null) return null;
  final (start, end) = bounds;
  final inDay = actual.compareTo(start) >= 0 && actual.compareTo(end) < 0;
  return switch (op) {
    SmartRuleOperator.equals => inDay,
    SmartRuleOperator.notEquals => !inDay,
    SmartRuleOperator.greaterThan => actual.compareTo(end) >= 0,
    SmartRuleOperator.greaterOrEqual => actual.compareTo(start) >= 0,
    SmartRuleOperator.lessThan =>
      actual.isNotEmpty && actual.compareTo(start) < 0,
    _ => actual.isNotEmpty && actual.compareTo(end) < 0, // lessOrEqual
  };
}

const _dayOperators = <SmartRuleOperator>{
  SmartRuleOperator.equals,
  SmartRuleOperator.notEquals,
  SmartRuleOperator.greaterThan,
  SmartRuleOperator.greaterOrEqual,
  SmartRuleOperator.lessThan,
  SmartRuleOperator.lessOrEqual,
};

final _dayRegex = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

/// `[start, end)` of the local day [raw] (`YYYY-MM-DD`) as UTC RFC 3339
/// strings, comparable with Drive's timestamps; null if [raw] is no date.
(String, String)? _localDayBounds(String raw) {
  final m = _dayRegex.firstMatch(raw);
  if (m == null) return null;
  final (y, mo, d) = (int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  final start = DateTime(y, mo, d);
  if (start.month != mo || start.day != d) return null; // e.g. 2026-02-31
  return (
    start.toUtc().toIso8601String(),
    DateTime(y, mo, d + 1).toUtc().toIso8601String(), // not +24h: DST
  );
}

int? _parseSizeBytes(String raw) {
  final match = RegExp(
    r'^\s*(\d+(?:\.\d+)?)\s*(b|kb|mb|gb|tb)?\s*$',
    caseSensitive: false,
  ).firstMatch(raw);
  if (match == null) return null;
  final numVal = double.tryParse(match.group(1)!);
  if (numVal == null) return null;
  final unit = (match.group(2) ?? 'b').toLowerCase();
  final mult = switch (unit) {
    'kb' => 1024,
    'mb' => 1024 * 1024,
    'gb' => 1024 * 1024 * 1024,
    'tb' => 1024 * 1024 * 1024 * 1024,
    _ => 1,
  };
  return (numVal * mult).round();
}

final _clockRegex = RegExp(r'^\s*(\d+):([0-5]?\d)(?::([0-5]?\d))?\s*$');

const _maxDurationMs = 0x7FFFFFFFFFFFFFFF;
const _maxDurationSeconds = _maxDurationMs ~/ 1000;

int? _parseDurationMs(String raw) {
  // h:mm:ss, or m:ss with two parts.
  final clock = _clockRegex.firstMatch(raw);
  if (clock != null) {
    final a = int.tryParse(clock[1]!);
    final b = int.tryParse(clock[2]!);
    if (a == null || b == null) return null;
    final cRaw = clock[3];
    if (cRaw == null) {
      if (a > (_maxDurationSeconds - b) ~/ 60) return null;
      return (a * 60 + b) * 1000;
    }
    final c = int.tryParse(cRaw);
    if (c == null || a > (_maxDurationSeconds - b * 60 - c) ~/ 3600) {
      return null;
    }
    return ((a * 60 + b) * 60 + c) * 1000;
  }
  final match = RegExp(
    r'^\s*(\d+(?:\.\d+)?)\s*(ms|s|m|h)?\s*$',
    caseSensitive: false,
  ).firstMatch(raw);
  if (match == null) return null;
  final numVal = double.tryParse(match.group(1)!);
  if (numVal == null || !numVal.isFinite) return null;
  final unit = (match.group(2) ?? 'ms').toLowerCase();
  final mult = switch (unit) {
    's' => 1000,
    'm' => 60 * 1000,
    'h' => 3600 * 1000,
    _ => 1,
  };
  final ms = numVal * mult;
  if (!ms.isFinite || ms > _maxDurationMs.toDouble()) return null;
  return ms.round();
}
