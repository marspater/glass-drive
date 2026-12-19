import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/models/drive_models.dart';

enum BulkRenameCaseTransform {
  none('None'),
  lowercase('lowercase'),
  uppercase('UPPERCASE'),
  titleCase('Title Case');

  const BulkRenameCaseTransform(this.label);
  final String label;
}

enum BulkRenameNumberPlacement {
  none('None'),
  prefix('Before Name'),
  suffix('After Name');

  const BulkRenameNumberPlacement(this.label);
  final String label;
}

/// Pure transformation rule for bulk-renaming Drive files.
@immutable
class BulkRenameRule {
  const BulkRenameRule({
    this.find = '',
    this.replace = '',
    this.useRegex = false,
    this.caseSensitive = false,
    this.prefix = '',
    this.suffix = '',
    this.numberPlacement = BulkRenameNumberPlacement.none,
    this.numberStart = 1,
    this.numberPadding = 2,
    this.numberSeparator = '_',
    this.caseTransform = BulkRenameCaseTransform.none,
    this.preserveExtension = true,
  });

  final String find;
  final String replace;
  final bool useRegex;
  final bool caseSensitive;
  final String prefix;
  final String suffix;
  final BulkRenameNumberPlacement numberPlacement;
  final int numberStart;
  final int numberPadding;
  final String numberSeparator;
  final BulkRenameCaseTransform caseTransform;
  final bool preserveExtension;

  BulkRenameRule copyWith({
    String? find,
    String? replace,
    bool? useRegex,
    bool? caseSensitive,
    String? prefix,
    String? suffix,
    BulkRenameNumberPlacement? numberPlacement,
    int? numberStart,
    int? numberPadding,
    String? numberSeparator,
    BulkRenameCaseTransform? caseTransform,
    bool? preserveExtension,
  }) {
    return BulkRenameRule(
      find: find ?? this.find,
      replace: replace ?? this.replace,
      useRegex: useRegex ?? this.useRegex,
      caseSensitive: caseSensitive ?? this.caseSensitive,
      prefix: prefix ?? this.prefix,
      suffix: suffix ?? this.suffix,
      numberPlacement: numberPlacement ?? this.numberPlacement,
      numberStart: numberStart ?? this.numberStart,
      numberPadding: numberPadding ?? this.numberPadding,
      numberSeparator: numberSeparator ?? this.numberSeparator,
      caseTransform: caseTransform ?? this.caseTransform,
      preserveExtension: preserveExtension ?? this.preserveExtension,
    );
  }
}

/// Preview row for a single file in a bulk rename operation.
@immutable
class BulkRenamePreviewItem {
  const BulkRenamePreviewItem({
    required this.file,
    required this.oldName,
    required this.newName,
    this.error,
  });

  final DriveFile file;
  final String oldName;
  final String newName;
  final String? error;

  bool get isValid => error == null;
  bool get hasChanged => oldName != newName;
}

/// Thrown when executing a bulk rename batch fails; carries [completedInverse]
/// so any already-completed Drive renames can still be rolled back/undone.
class BulkRenameException implements Exception {
  const BulkRenameException(
    this.message, {
    this.completedInverse = const <({String fileId, String newName})>[],
  });

  final String message;
  final List<({String fileId, String newName})> completedInverse;

  @override
  String toString() => message;
}

/// Pure Dart preview & validation engine for bulk file renaming.
class BulkRenameEngine {
  static const int maxFileNameLength = 255;

  /// Validates a single proposed filename against Drive/macOS constraints.
  static String? validateFileName(String name) {
    if (name.trim().isEmpty) {
      return 'Name cannot be empty.';
    }
    if (name != name.trim()) {
      return 'Name cannot start or end with whitespace.';
    }
    if (name.contains('/')) {
      return 'Name cannot contain "/".';
    }
    if (name.contains('\x00')) {
      return 'Name cannot contain NUL characters.';
    }
    if (name == '.' || name == '..') {
      return 'Name cannot be "." or "..".';
    }
    if (name.length > maxFileNameLength) {
      return 'Name exceeds $maxFileNameLength characters.';
    }
    return null;
  }

  /// Applies [rule] to [files] and validates names and same-parent collisions.
  static List<BulkRenamePreviewItem> preview(
    List<DriveFile> files,
    BulkRenameRule rule, {
    Map<String, Set<String>>? existingNamesByParent,
    bool existingNamesExcludeBatch = false,
  }) {
    RegExp? pattern;
    String? regexError;
    if (rule.find.isNotEmpty) {
      if (rule.useRegex) {
        try {
          pattern = RegExp(rule.find, caseSensitive: rule.caseSensitive);
        } on FormatException catch (e) {
          regexError = 'Invalid regular expression: ${e.message}';
        }
      } else {
        pattern = RegExp(
          RegExp.escape(rule.find),
          caseSensitive: rule.caseSensitive,
        );
      }
    }

    final proposed = <({DriveFile file, String newName, String? error})>[];
    final padding = rule.numberPadding.clamp(1, 8);

    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      if (regexError != null) {
        proposed.add((file: file, newName: file.name, error: regexError));
        continue;
      }

      final (stem0, ext) = _splitName(
        file.name,
        preserveExtension: rule.preserveExtension,
      );
      var stem = stem0;
      if (pattern != null) {
        stem = rule.useRegex
            ? stem.replaceAllMapped(pattern, (m) => _expand(m, rule.replace))
            : stem.replaceAll(pattern, rule.replace);
      }
      stem = _applyCaseTransform(stem, rule.caseTransform);
      stem = '${rule.prefix}$stem${rule.suffix}';

      if (rule.numberPlacement != BulkRenameNumberPlacement.none) {
        final numStr = (rule.numberStart + i).toString().padLeft(padding, '0');
        final sep = rule.numberSeparator;
        stem = switch (rule.numberPlacement) {
          BulkRenameNumberPlacement.prefix =>
            stem.isEmpty ? numStr : '$numStr$sep$stem',
          BulkRenameNumberPlacement.suffix =>
            stem.isEmpty ? numStr : '$stem$sep$numStr',
          BulkRenameNumberPlacement.none => stem,
        };
      }

      final candidate = '$stem$ext';
      final err = validateFileName(candidate);
      proposed.add((file: file, newName: candidate, error: err));
    }

    // Track duplicates within the same parent folder across the batch.
    final countsByParent = <String, Map<String, int>>{};
    final batchOldNamesByParent = <String, Set<String>>{};
    for (final item in proposed) {
      final parentKey = item.file.parentId ?? '';
      batchOldNamesByParent
          .putIfAbsent(parentKey, () => <String>{})
          .add(item.file.name.toLowerCase());
      if (item.error == null) {
        final nameKey = item.newName.toLowerCase();
        final counts = countsByParent.putIfAbsent(
          parentKey,
          () => <String, int>{},
        );
        counts[nameKey] = (counts[nameKey] ?? 0) + 1;
      }
    }

    return <BulkRenamePreviewItem>[
      for (final item in proposed)
        () {
          final parentKey = item.file.parentId ?? '';
          final nameKey = item.newName.toLowerCase();
          var err = item.error;
          if (err == null) {
            final batchCount = countsByParent[parentKey]?[nameKey] ?? 0;
            if (batchCount > 1) {
              err = 'Duplicate name "${item.newName}" in the same folder.';
            } else if (item.newName != item.file.name &&
                existingNamesByParent != null) {
              final existing =
                  existingNamesByParent[parentKey] ?? const <String>{};
              final batchOld =
                  batchOldNamesByParent[parentKey] ?? const <String>{};
              final collidesWithUnrenamed = existing.any(
                (n) =>
                    n.toLowerCase() == nameKey &&
                    (existingNamesExcludeBatch || !batchOld.contains(nameKey)),
              );
              if (collidesWithUnrenamed) {
                err =
                    'A file named "${item.newName}" already exists in this folder.';
              }
            }
          }
          return BulkRenamePreviewItem(
            file: item.file,
            oldName: item.file.name,
            newName: item.newName,
            error: err,
          );
        }(),
    ];
  }

  /// Validates an explicit list of `(fileId, newName)` pairs against [filesById].
  static String? validateBatchRenames(
    List<({String fileId, String newName})> renames,
    Map<String, DriveFile> filesById,
  ) {
    final seenTargetsByParent = <String, Set<String>>{};
    for (final entry in renames) {
      final nameErr = validateFileName(entry.newName);
      if (nameErr != null) return nameErr;
      final parentKey = filesById[entry.fileId]?.parentId ?? '';
      final targetSet = seenTargetsByParent.putIfAbsent(
        parentKey,
        () => <String>{},
      );
      if (!targetSet.add(entry.newName.toLowerCase())) {
        return 'Duplicate name "${entry.newName}" in the same folder.';
      }
    }
    return null;
  }

  static (String stem, String ext) _splitName(
    String name, {
    required bool preserveExtension,
  }) {
    if (!preserveExtension) return (name, '');
    final ext = p.posix.extension(name);
    if (ext.length <= 1) {
      return (name, '');
    }
    return (name.substring(0, name.length - ext.length), ext);
  }

  static String _applyCaseTransform(
    String input,
    BulkRenameCaseTransform transform,
  ) {
    return switch (transform) {
      BulkRenameCaseTransform.none => input,
      BulkRenameCaseTransform.lowercase => input.toLowerCase(),
      BulkRenameCaseTransform.uppercase => input.toUpperCase(),
      BulkRenameCaseTransform.titleCase => _toTitleCase(input),
    };
  }

  static final RegExp _groupRef = RegExp(r'\$(?:\$|(\d+)|\{(\d+)\})');

  /// [template] with `$1` / `${1}` replaced by [m]'s groups and `$$` by `$`.
  static String _expand(Match m, String template) =>
      template.replaceAllMapped(_groupRef, (r) {
        if (r[0] == r'$$') return r'$';
        final n = int.tryParse(r[1] ?? r[2]!); // null: too long to be a group
        return n != null && n <= m.groupCount ? (m[n] ?? '') : r[0]!;
      });

  static final RegExp _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final RegExp _wordBreak = RegExp(r'[\s_.\-]', unicode: true);

  static String _toTitleCase(String input) {
    final buf = StringBuffer();
    var capNext = true;
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      if (_letterOrDigit.hasMatch(ch)) {
        buf.write(capNext ? ch.toUpperCase() : ch.toLowerCase());
        capNext = false;
      } else {
        buf.write(ch);
        // Other punctuation (an apostrophe, a bracket) keeps the word going.
        if (_wordBreak.hasMatch(ch)) capNext = true;
      }
    }
    return buf.toString();
  }
}
