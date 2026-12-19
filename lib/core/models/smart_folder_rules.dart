import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'drive_models.dart';
import '../platform/path_utils.dart';

/// Logical combinator joining predicates inside a [SmartFolderGroup].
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

/// Library column or attribute targeted by a [SmartFolderRule].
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

/// Comparison operator applied by a [SmartFolderRule].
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
    this.sort = VideoSort.createdDesc,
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

/// SQL function every library connection registers as Dart's `toLowerCase`,
/// so SQL folds non-ASCII letters exactly like [matchesSmartFolderGroup].
const sqlFoldFunction = 'dart_lower';

/// [expr] case-folded by [sqlFoldFunction]; compare it with a lowercased value.
String sqlFold(String expr) => '$sqlFoldFunction($expr)';

/// Folder path of the file `f` ('' at the root and outside My Drive).
// rtrim by the path's own non-'/' characters strips its last segment.
const sqlParentPath =
    "RTRIM(RTRIM(COALESCE(f.rel_path, ''), "
    "REPLACE(COALESCE(f.rel_path, ''), '/', '')), '/')";

/// [relPath] without its last segment, as [sqlParentPath] computes it.
String parentRelPath(String relPath) {
  final i = relPath.lastIndexOf('/');
  return i < 0 ? '' : relPath.substring(0, i);
}

const _nameColumn = 'f.name';
const _maxDim = 'MAX(COALESCE(f.width, 0), COALESCE(f.height, 0))';
const _minDim = 'MIN(COALESCE(f.width, 0), COALESCE(f.height, 0))';
const _resolutionTierSql =
    '(CASE WHEN $_maxDim >= 3840 OR $_minDim >= 2160 THEN 3 '
    'WHEN $_maxDim >= 1920 OR $_minDim >= 1080 THEN 2 '
    'WHEN $_maxDim >= 1280 OR $_minDim >= 720 THEN 1 ELSE 0 END)';

int _resolutionTier(int width, int height) {
  final maxD = width > height ? width : height;
  final minD = width < height ? width : height;
  if (maxD >= 3840 || minD >= 2160) return 3;
  if (maxD >= 1920 || minD >= 1080) return 2;
  if (maxD >= 1280 || minD >= 720) return 1;
  return 0;
}

int? _resolutionLevel(String keyword) => switch (keyword) {
  '4k' => 3,
  '1080p' => 2,
  '720p' || 'hd' => 1,
  _ => null,
};

/// SQL matching files in the [keyword] (4k, 1080p, 720p, hd) tier, or that
/// tier and above when not [exact]; 'hd' always means HD or better.
String? resolutionTierSql(String keyword, {required bool exact}) {
  final level = _resolutionLevel(keyword);
  if (level == null) return null;
  return exact && keyword != 'hd'
      ? '$_resolutionTierSql = $level'
      : '$_resolutionTierSql >= $level';
}

/// Compiles [SmartFolderGroup] rules into parameterized SQLite `WHERE` clauses
/// over `files f`, `file_local l`, and `file_tags`/`tags`.
// A tag on the file whose name matches the LIKE pattern bound as `?`.
const _tagNameLike =
    'EXISTS (SELECT 1 FROM file_tags ft JOIN tags t ON t.id = ft.tag_id '
    "WHERE ft.file_id = f.id AND $sqlFoldFunction(t.name) LIKE ? ESCAPE '\\')";
const _tagNameEquals =
    'EXISTS (SELECT 1 FROM file_tags ft JOIN tags t ON t.id = ft.tag_id '
    'WHERE ft.file_id = f.id AND $sqlFoldFunction(t.name) = ?)';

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
        return _compileTextExpr(_nameColumn, rule.operator, raw, args);
      case SmartRuleField.path:
        if (rule.operator == SmartRuleOperator.isEmpty) {
          // A root-level file, not one outside My Drive (which has no path).
          return "(COALESCE(f.rel_path, '') != '' AND $sqlParentPath = '')";
        }
        return _compileTextExpr(sqlParentPath, rule.operator, raw, args);
      case SmartRuleField.mimeType:
        return _compileMimeRule(rule.operator, lower, args);
      case SmartRuleField.extension:
        return _compileExtensionRule(rule.operator, lower, args);
      case SmartRuleField.sizeBytes:
        final size = _parseSizeBytes(raw);
        if (size == null) return null;
        return _compileNumericExpr(
          'COALESCE(f.size, 0)',
          rule.operator,
          size.$1,
          args,
          size.$2,
        );
      case SmartRuleField.durationMs:
        final duration = _parseDurationMs(raw);
        if (duration == null) return null;
        return _compileNumericExpr(
          'COALESCE(f.duration_ms, 0)',
          rule.operator,
          duration.$1,
          args,
          duration.$2,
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

  static String? _compileExtensionRule(
    SmartRuleOperator op,
    String lower,
    List<Object?> args,
  ) {
    final ext = lower.replaceFirst(RegExp(r'^\.'), '');
    if (ext.isEmpty) return null;
    final pat = '%.${escapeSqlLike(ext)}';
    args.add(pat);
    if (op == SmartRuleOperator.notEquals ||
        op == SmartRuleOperator.notContains) {
      return "${sqlFold(_nameColumn)} NOT LIKE ? ESCAPE '\\'";
    }
    return "${sqlFold(_nameColumn)} LIKE ? ESCAPE '\\'";
  }

  static String? _compileTextExpr(
    String col,
    SmartRuleOperator op,
    String raw,
    List<Object?> args,
  ) {
    final folded = sqlFold(col);
    final lower = raw.toLowerCase();
    switch (op) {
      case SmartRuleOperator.isEmpty:
        return "TRIM($col) = ''";
      case SmartRuleOperator.isNotEmpty:
        return "TRIM($col) != ''";
      case SmartRuleOperator.equals:
        args.add(lower);
        return '$folded = ?';
      case SmartRuleOperator.notEquals:
        args.add(lower);
        return '$folded != ?';
      case SmartRuleOperator.startsWith:
        args.add('${escapeSqlLike(lower)}%');
        return "$folded LIKE ? ESCAPE '\\'";
      case SmartRuleOperator.endsWith:
        args.add('%${escapeSqlLike(lower)}');
        return "$folded LIKE ? ESCAPE '\\'";
      case SmartRuleOperator.notContains:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(lower)}%');
        return "$folded NOT LIKE ? ESCAPE '\\'";
      case SmartRuleOperator.contains:
      case SmartRuleOperator.greaterThan:
      case SmartRuleOperator.greaterOrEqual:
      case SmartRuleOperator.lessThan:
      case SmartRuleOperator.lessOrEqual:
      case SmartRuleOperator.isTrue:
      case SmartRuleOperator.isFalse:
      case SmartRuleOperator.inLastDays:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(lower)}%');
        return "$folded LIKE ? ESCAPE '\\'";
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
    final exact =
        op == SmartRuleOperator.equals || op == SmartRuleOperator.notEquals;
    final expr =
        resolutionTierSql(lower, exact: exact) ??
        switch (lower) {
          'portrait' || 'vertical' => '(f.height > f.width AND f.width > 0)',
          'landscape' => '(f.width >= f.height AND f.width > 0)',
          _ => null,
        };
    if (expr != null) {
      return neg ? 'NOT ($expr)' : expr;
    }
    final px = int.tryParse(lower);
    if (px == null) return null;
    return _compileNumericExpr('MAX(f.width, f.height)', op, px, args);
  }

  /// A comparison on [col], or null for an operator a number has no meaning
  /// for: the editor then reports the rule instead of comparing for equality.
  static String? _compileNumericExpr(
    String col,
    SmartRuleOperator op,
    int value,
    List<Object?> args, [
    _Range? range,
  ]) {
    if (range != null &&
        (op == SmartRuleOperator.equals || op == SmartRuleOperator.notEquals)) {
      args.addAll([range.lo, range.hi]);
      final inRange = '($col >= ? AND $col < ?)';
      return op == SmartRuleOperator.equals ? inRange : 'NOT $inRange';
    }
    final expr = switch (op) {
      SmartRuleOperator.equals => '$col = ?',
      SmartRuleOperator.notEquals => '$col != ?',
      SmartRuleOperator.greaterThan => '$col > ?',
      SmartRuleOperator.greaterOrEqual => '$col >= ?',
      SmartRuleOperator.lessThan => '$col < ?',
      SmartRuleOperator.lessOrEqual => '$col <= ?',
      SmartRuleOperator.isEmpty ||
      SmartRuleOperator.isNotEmpty ||
      SmartRuleOperator.contains ||
      SmartRuleOperator.notContains ||
      SmartRuleOperator.startsWith ||
      SmartRuleOperator.endsWith ||
      SmartRuleOperator.isTrue ||
      SmartRuleOperator.isFalse ||
      SmartRuleOperator.inLastDays => null,
    };
    // A refused operator leaves no argument behind to shift the rest.
    if (expr != null) args.add(value);
    return expr;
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
    final lower = raw.toLowerCase();
    switch (op) {
      case SmartRuleOperator.isEmpty:
        return 'NOT EXISTS (SELECT 1 FROM file_tags ft WHERE ft.file_id = f.id)';
      case SmartRuleOperator.isNotEmpty:
        return 'EXISTS (SELECT 1 FROM file_tags ft WHERE ft.file_id = f.id)';
      case SmartRuleOperator.notEquals:
        if (raw.isEmpty) return null;
        args.add(lower);
        return 'NOT $_tagNameEquals';
      case SmartRuleOperator.notContains:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(lower)}%');
        return 'NOT $_tagNameLike';
      case SmartRuleOperator.contains:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(lower)}%');
        return _tagNameLike;
      case SmartRuleOperator.startsWith:
        if (raw.isEmpty) return null;
        args.add('${escapeSqlLike(lower)}%');
        return _tagNameLike;
      case SmartRuleOperator.endsWith:
        if (raw.isEmpty) return null;
        args.add('%${escapeSqlLike(lower)}');
        return _tagNameLike;
      case SmartRuleOperator.equals:
      case SmartRuleOperator.greaterThan:
      case SmartRuleOperator.greaterOrEqual:
      case SmartRuleOperator.lessThan:
      case SmartRuleOperator.lessOrEqual:
      case SmartRuleOperator.isTrue:
      case SmartRuleOperator.isFalse:
      case SmartRuleOperator.inLastDays:
        if (raw.isEmpty) return null;
        args.add(lower);
        return _tagNameEquals;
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
      final parent = parentRelPath(file.relPath);
      if (rule.operator == SmartRuleOperator.isEmpty) {
        return file.relPath.isNotEmpty && parent.isEmpty;
      }
      return _evalText(parent, rule.operator, raw);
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
      final size = _parseSizeBytes(raw);
      if (size == null) return null;
      return _evalNum(file.size, rule.operator, size.$1, size.$2);
    case SmartRuleField.durationMs:
      final duration = _parseDurationMs(raw);
      if (duration == null) return null;
      return _evalNum(file.durationMs, rule.operator, duration.$1, duration.$2);
    case SmartRuleField.resolution:
      if (lower.isEmpty) return null;
      final maxD = file.width > file.height ? file.width : file.height;
      final level = _resolutionLevel(lower);
      final tier = _resolutionTier(file.width, file.height);
      final exact =
          lower != 'hd' &&
          (rule.operator == SmartRuleOperator.equals ||
              rule.operator == SmartRuleOperator.notEquals);
      final bool? matched;
      if (level == null) {
        matched = switch (lower) {
          'portrait' || 'vertical' => file.isPortrait,
          'landscape' => file.width >= file.height && file.width > 0,
          _ => null,
        };
      } else {
        matched = exact ? tier == level : tier >= level;
      }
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
    case SmartRuleOperator.greaterThan:
    case SmartRuleOperator.greaterOrEqual:
    case SmartRuleOperator.lessThan:
    case SmartRuleOperator.lessOrEqual:
    case SmartRuleOperator.isTrue:
    case SmartRuleOperator.isFalse:
    case SmartRuleOperator.inLastDays:
      return raw.isEmpty ? null : actualLower.contains(rawLower);
  }
}

/// A comparison of two numbers, or null for an operator a number has no
/// meaning for: the compiler rejects those, so nothing may match them here.
bool? _evalNum(int actual, SmartRuleOperator op, int target, [_Range? range]) {
  if (range != null &&
      (op == SmartRuleOperator.equals || op == SmartRuleOperator.notEquals)) {
    final inRange = actual >= range.lo && actual < range.hi;
    return op == SmartRuleOperator.equals ? inRange : !inRange;
  }
  return switch (op) {
    SmartRuleOperator.equals => actual == target,
    SmartRuleOperator.notEquals => actual != target,
    SmartRuleOperator.greaterThan => actual > target,
    SmartRuleOperator.greaterOrEqual => actual >= target,
    SmartRuleOperator.lessThan => actual < target,
    SmartRuleOperator.lessOrEqual => actual <= target,
    _ => null,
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

/// `[lo, hi)` an equals rule accepts: the precision the user typed.
typedef _Range = ({int lo, int hi});

const _maxInt = 0x7FFFFFFFFFFFFFFF;

/// Digits after the decimal point of [digits], e.g. 1 for "1.5".
int _decimals(String digits) {
  final dot = digits.indexOf('.');
  return dot < 0 ? 0 : digits.length - dot - 1;
}

/// Bytes, and the range that rounds to the typed value ("500mb": 499.5–500.5 MB).
(int, _Range)? _parseSizeBytes(String raw) {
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
  final bytes = numVal * mult;
  final half = mult * 0.5 / math.pow(10, _decimals(match[1]!));
  if (!(bytes + half).isFinite || bytes + half >= _maxInt.toDouble()) {
    return null;
  }
  return (
    bytes.round(),
    (lo: (bytes - half).ceil(), hi: (bytes + half).ceil()),
  );
}

final _clockRegex = RegExp(r'^\s*(\d+):([0-5]?\d)(?::([0-5]?\d))?\s*$');

const _maxDurationMs = _maxInt;
// One second of headroom so the clock forms' range end cannot overflow.
const _maxDurationSeconds = _maxDurationMs ~/ 1000 - 1;

/// The h:mm:ss, or m:ss with two parts, form; null when it would overflow.
(int, _Range)? _parseClockMs(RegExpMatch clock) {
  final a = int.tryParse(clock[1]!);
  final b = int.tryParse(clock[2]!);
  if (a == null || b == null) return null;
  final cRaw = clock[3];
  final int ms;
  if (cRaw == null) {
    if (a > (_maxDurationSeconds - b) ~/ 60) return null;
    ms = (a * 60 + b) * 1000;
  } else {
    final c = int.tryParse(cRaw);
    if (c == null || a > (_maxDurationSeconds - b * 60 - c) ~/ 3600) {
      return null;
    }
    ms = ((a * 60 + b) * 60 + c) * 1000;
  }
  return (ms, (lo: ms, hi: ms + 1000));
}

/// Milliseconds, and the whole typed unit from there ("10m": 10:00–10:59).
(int, _Range)? _parseDurationMs(String raw) {
  final clock = _clockRegex.firstMatch(raw);
  if (clock != null) return _parseClockMs(clock);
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
  // Trailing zeros add no precision; counting them would shrink the step
  // down to the epsilon below and cancel the interval of "1000.000000ms".
  final typed = match[1]!;
  final significant = typed.contains('.')
      ? typed.replaceFirst(RegExp(r'\.?0+$'), '')
      : typed;
  final step = mult / math.pow(10, _decimals(significant));
  if (!(ms + step).isFinite || ms + step >= _maxDurationMs.toDouble()) {
    return null;
  }
  // The epsilon absorbs float noise (1.1 * 1000), so whole values stay whole.
  int ceil(double x) => (x - 1e-6).ceil();
  return (ms.round(), (lo: ceil(ms), hi: ceil(ms + step)));
}
