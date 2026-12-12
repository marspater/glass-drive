// Upload temporaries and other in-flight artifacts that a client leaves on
// Drive next to the file it was writing: `name.temp.mp4`, `name.partial`,
// `name.crdownload`, an Office lock file `~$report.docx`.
//
// They are not library items. A zero-byte artifact is the usual shape of one
// (an upload abandoned before any content landed), but the size is never the
// signal: `notes.txt` and `__init__.py` are legitimately empty and stay.

/// Suffixes a writer appends to the name it is still filling in.
///
/// `.partial` is rclone's `--partial-suffix` (local and mount writes), `.part`
/// is Firefox and wget, `.crdownload`/`.download` are Chromium and Safari, and
/// `.temp`/`.tmp` are the generic pair used by archivers and download helpers.
const List<String> transientArtifactSuffixes = <String>[
  '.temp',
  '.tmp',
  '.partial',
  '.part',
  '.crdownload',
  '.download',
];

/// Whether [name] is a transient artifact rather than a file the library shows.
///
/// The check is on the name alone, so an empty file the user really has is
/// untouched. `<stem>.temp.<ext>` puts the marker before the extension, the
/// way upload clients that stage a replacement write it; everything else
/// appends its marker to the whole name.
bool isTransientArtifactName(String name) {
  if (name.isEmpty) return false;
  if (name.startsWith(r'~$')) return true; // Office/Bridge lock file
  final lower = name.toLowerCase();
  if (lower.contains('.temp.')) return true;
  for (final suffix in transientArtifactSuffixes) {
    if (lower.endsWith(suffix)) return true;
  }
  return false;
}
