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

bool _startsWith(List<int> bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

/// A whole thumbnail image as Drive serves one: JPEG, or PNG (images with
/// transparency), GIF or WebP. Each check includes the format's end marker
/// or declared length, so a truncated body is refused. The cache keeps the
/// bytes as they are; image decoders go by content, not the `.jpg` name.
bool isValidThumbnailBytes(List<int> bytes) {
  if (isValidJpegBytes(bytes)) return true;
  final n = bytes.length;
  if (n < 32) return false;
  // PNG: signature, then the IEND chunk and its fixed CRC at the very end.
  if (_startsWith(bytes, const [
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ])) {
    const iend = [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82];
    for (var i = 0; i < 8; i++) {
      if (bytes[n - 8 + i] != iend[i]) return false;
    }
    return true;
  }
  // GIF87a/GIF89a ends with the trailer byte ';'.
  if (_startsWith(bytes, const [0x47, 0x49, 0x46, 0x38])) {
    return bytes[n - 1] == 0x3B;
  }
  // WebP: RIFF <little-endian size> WEBP, the size covering the rest.
  if (_startsWith(bytes, const [0x52, 0x49, 0x46, 0x46]) &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    final size =
        bytes[4] | (bytes[5] << 8) | (bytes[6] << 16) | (bytes[7] << 24);
    return size + 8 == n;
  }
  return false;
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
