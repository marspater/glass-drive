import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';

const List<String> _months = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Formats integers with thousand separators (e.g. 3694 -> "3,694").
String formatIntWithCommas(int value) {
  final negative = value < 0;
  final digits = value.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    final posFromRight = digits.length - i;
    if (i > 0 && posFromRight % 3 == 0) {
      buf.write(',');
    }
    buf.write(digits[i]);
  }
  return negative ? '-${buf.toString()}' : buf.toString();
}

/// Formats an ISO-8601 timestamp into a concise Apple-style date (e.g. "Nov 26, 2026").
String formatIsoDate(String iso) {
  if (iso.isEmpty) return '';
  final dt = DateTime.tryParse(iso)?.toLocal();
  if (dt == null) return '';
  return '${_months[dt.month - 1]} ${dt.day}, ${dt.year}';
}

/// Formats an ISO-8601 timestamp with date and time for sync/metadata displays.
String formatIsoDateTime(String? iso) {
  if (iso == null || iso.isEmpty) return 'Never';
  final dt = DateTime.tryParse(iso)?.toLocal();
  if (dt == null) return iso;
  final hour = dt.hour.toString().padLeft(2, '0');
  final minute = dt.minute.toString().padLeft(2, '0');
  return '${_months[dt.month - 1]} ${dt.day}, ${dt.year} $hour:$minute';
}

/// Formats transfer speed in MB/s or KB/s.
String formatSpeed(double bytesPerSec) {
  if (bytesPerSec <= 0) return '—';
  return '${formatBytes(bytesPerSec.round())}/s';
}

/// Formats remaining ETA seconds concisely (e.g. "1h 04m", "2m 15s", "14s").
String formatEta(int? etaSeconds) {
  if (etaSeconds == null || etaSeconds < 0) return '';
  if (etaSeconds < 60) return '${etaSeconds}s';
  final hours = etaSeconds ~/ 3600;
  final minutes = (etaSeconds % 3600) ~/ 60;
  final seconds = etaSeconds % 60;
  if (hours > 0) {
    return '${hours}h ${minutes.toString().padLeft(2, '0')}m';
  }
  return '${minutes}m ${seconds.toString().padLeft(2, '0')}s';
}

/// Returns parent folder path for display under search/global cards.
String parentFolderLabel(String relPath) {
  if (relPath.isEmpty) return 'My Drive';
  final idx = relPath.lastIndexOf('/');
  if (idx <= 0) return 'My Drive';
  return relPath.substring(0, idx);
}

/// Human-friendly display title for a [LibraryScope].
String scopeDisplayName(LibraryScope scope) {
  return switch (scope) {
    LibraryScope.myDrive => 'Home',
    LibraryScope.allVideos => 'Videos',
    LibraryScope.recentlyWatched => 'Recent',
    LibraryScope.sharedWebOnly => 'Shared',
    LibraryScope.allFiles => 'All files',
    LibraryScope.favorites => 'Favorites',
    LibraryScope.trash => 'Trash',
  };
}

/// Sidebar icon for a [LibraryScope].
IconData scopeIcon(LibraryScope scope) {
  return switch (scope) {
    LibraryScope.myDrive => Icons.home_rounded,
    LibraryScope.allVideos => Icons.video_library_rounded,
    LibraryScope.recentlyWatched => Icons.history_rounded,
    LibraryScope.sharedWebOnly => Icons.people_alt_rounded,
    LibraryScope.allFiles => Icons.description_rounded,
    LibraryScope.favorites => Icons.favorite_rounded,
    LibraryScope.trash => Icons.delete_rounded,
  };
}

/// Scopes that list videos only; the others show every file type.
bool isVideoScope(LibraryScope scope) =>
    scope == LibraryScope.myDrive ||
    scope == LibraryScope.allVideos ||
    scope == LibraryScope.recentlyWatched;

/// Library scopes in sidebar order; the menu shortcut is ⌃⌘ + (index + 1).
const List<LibraryScope> sidebarScopes = <LibraryScope>[
  LibraryScope.myDrive,
  LibraryScope.allVideos,
  LibraryScope.allFiles,
  LibraryScope.recentlyWatched,
  LibraryScope.favorites,
  LibraryScope.sharedWebOnly,
  LibraryScope.trash,
];

/// Type glyph for non-video files, picked by mime type.
IconData fileTypeIcon(String mime) {
  final m = mime.toLowerCase();
  if (m.contains('pdf')) return Icons.picture_as_pdf_rounded;
  if (m.contains('spreadsheet') || m.contains('excel') || m == 'text/csv') {
    return Icons.table_chart_rounded;
  }
  if (m.contains('presentation') || m.contains('powerpoint')) {
    return Icons.slideshow_rounded;
  }
  if (m.contains('zip') ||
      m.contains('compressed') ||
      m.contains('tar') ||
      m.contains('archive')) {
    return Icons.folder_zip_rounded;
  }
  if (m.startsWith('audio/')) return Icons.audiotrack_rounded;
  if (m.contains('document') || m.contains('word') || m.startsWith('text/')) {
    return Icons.description_rounded;
  }
  return Icons.insert_drive_file_rounded;
}
