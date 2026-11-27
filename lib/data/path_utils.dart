import 'dart:io';

import 'package:path/path.dart' as p;

/// Sanitizes a Drive file or folder name to match rclone's POSIX/macOS mapping.
///
/// rclone replaces forward slashes `/` with fullwidth solidus `\uFF0F`.
String rcloneSanitizeName(String name) => name.replaceAll('/', '\uFF0F');

/// A Drive name as one local path segment: no separators, never `.` or `..`.
/// Drive allows `/` and all-dot names; joined raw they leave the target folder.
String localSafeName(String name) {
  final safe = rcloneSanitizeName(name).replaceAll('\x00', '');
  return RegExp(r'^\.*$').hasMatch(safe) ? '_' : safe;
}

/// Escapes SQL LIKE wildcards (`\`, `%`, `_`) for use with `ESCAPE '\'`.
String escapeSqlLike(String value) {
  return value
      .replaceAll('\\', '\\\\')
      .replaceAll('%', '\\%')
      .replaceAll('_', '\\_');
}

/// Validates that [bytes] is a non-truncated JPEG image (`FF D8` start, `FF D9` end, > 200 bytes).
bool isValidJpegBytes(List<int> bytes) {
  if (bytes.length <= 200) return false;
  return bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[bytes.length - 2] == 0xFF &&
      bytes[bytes.length - 1] == 0xD9;
}

/// Resolves a relative Drive path inside [mountDir] with path-traversal protection
/// and case-insensitive fallback in the parent directory.
String? resolveLocalFilePathSync(String mountDir, String relPath) {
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
      if (entity is File &&
          p.basename(entity.path).toLowerCase() == targetLower) {
        return entity.path;
      }
    }
  } on FileSystemException {
    return null;
  }

  return null;
}
