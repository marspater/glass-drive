import 'dart:io';

import 'package:path/path.dart' as p;

/// Sanitizes a Drive file or folder name to match rclone's POSIX/macOS mapping.
///
/// rclone replaces forward slashes `/` with fullwidth solidus `\uFF0F`.
String rcloneSanitizeName(String name) => name.replaceAll('/', '\uFF0F');

/// Escapes SQL LIKE wildcards (`\`, `%`, `_`) for use with `ESCAPE '\'`.
String escapeSqlLike(String value) {
  return value
      .replaceAll('\\', '\\\\')
      .replaceAll('%', '\\%')
      .replaceAll('_', '\\_');
}

/// Resolves a relative Drive path inside [mountDir] with path-traversal protection
/// and case-insensitive fallback in the parent directory.
String? resolveLocalVideoPathSync(String mountDir, String relPath) {
  if (relPath.isEmpty || p.isAbsolute(relPath)) {
    return null;
  }

  final mountAbs = p.normalize(p.absolute(mountDir));
  final candidate = p.normalize(p.join(mountAbs, relPath));

  if (!p.isWithin(mountAbs, candidate)) {
    return null;
  }

  final candidateFile = File(candidate);
  if (candidateFile.existsSync()) {
    return candidateFile.path;
  }

  // Fallback: check parent folder for unicode normalization / case variations.
  final parentDir = Directory(p.dirname(candidate));
  if (!parentDir.existsSync()) {
    return null;
  }

  final targetLower = p.basename(candidate).toLowerCase();
  try {
    for (final entity in parentDir.listSync(followLinks: false)) {
      if (entity is File && p.basename(entity.path).toLowerCase() == targetLower) {
        return entity.path;
      }
    }
  } on FileSystemException {
    return null;
  }

  return null;
}
