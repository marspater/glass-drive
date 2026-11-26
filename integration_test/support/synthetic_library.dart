import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:path/path.dart' as p;

/// Size of the real library's largest folder.
const int kLargeFolderCount = 2074;
const String kLargeFolderId = 'folder_large';
const int _otherFolderCount = 40;
const int _distinctThumbs = 24;

const List<String> _words = <String>[
  'harbor', 'sunset', 'studio', 'drone', 'city', //
  'forest', 'beach', 'night', 'rain', 'market',
];

/// Deterministic synthetic library: 3 root videos, 7 root folders, one of
/// them holding [kLargeFolderCount] videos and the others 40 each.
({List<DriveFolder> folders, List<DriveVideo> videos}) buildSyntheticLibrary() {
  final folders = <DriveFolder>[
    for (var f = 0; f < 7; f++)
      DriveFolder(
        id: f == 0 ? kLargeFolderId : 'folder_$f',
        name: f == 0 ? 'Large Folder' : 'Folder $f',
        parentId: 'root',
        relPath: f == 0 ? 'Large Folder' : 'Folder $f',
        directCount: f == 0 ? kLargeFolderCount : _otherFolderCount,
        totalCount: f == 0 ? kLargeFolderCount : _otherFolderCount,
      ),
  ];
  final videos = <DriveVideo>[
    for (var i = 0; i < 3; i++) _video(i, 'root', ''),
    for (final f in folders)
      for (var i = 0; i < f.directCount; i++) _video(i, f.id, '${f.relPath}/'),
  ];
  return (folders: folders, videos: videos);
}

DriveVideo _video(int i, String parentId, String dir) {
  final portrait = i % 9 == 4;
  final uhd = i % 4 == 0;
  final name =
      '${_words[i % 10]} ${_words[(i * 7) % 10]} '
      '${i.toString().padLeft(4, '0')}.${i % 3 == 0 ? 'mov' : 'mp4'}';
  return DriveVideo(
    id: '${parentId}_v$i',
    name: name,
    parentId: parentId,
    relPath: '$dir$name',
    inMyDrive: true,
    mimeType: i % 3 == 0 ? 'video/quicktime' : 'video/mp4',
    size: 40000000 + (i * 7919) % 1500000000,
    modifiedTime: DateTime.utc(
      2026,
      11,
    ).subtract(Duration(hours: i)).toIso8601String(),
    durationMs: 15000 + (i * 3571) % 1800000,
    width: portrait ? 1080 : (uhd ? 3840 : 1920),
    height: portrait ? 1920 : (uhd ? 2160 : 1080),
    thumbStatus: 'ok',
    lastOpened: 0,
  );
}

/// Writes `<id>.jpg` for every video into a per-version temp dir, reusing it
/// on later runs. Thumbnails are 480x360 JPEGs like the real sync output,
/// encoded with macOS `sips` because dart:ui only encodes PNG.
Future<String> ensureSyntheticThumbs(List<DriveVideo> videos) async {
  final dir = Directory(
    p.join(Directory.systemTemp.path, 'glass_drive_perf_thumbs_v1'),
  );
  final done = File(p.join(dir.path, '.complete-${videos.length}'));
  if (done.existsSync()) return dir.path;
  dir.createSync(recursive: true);

  final bases = <List<int>>[];
  for (var b = 0; b < _distinctThumbs; b++) {
    final png = File(p.join(dir.path, '_base$b.png'));
    final jpg = File(p.join(dir.path, '_base$b.jpg'));
    png.writeAsBytesSync(await _renderPng(b));
    final r = await Process.run('/usr/bin/sips', <String>[
      '-s', 'format', 'jpeg', '-s', 'formatOptions', '70', //
      png.path, '--out', jpg.path,
    ]);
    if (r.exitCode != 0) throw StateError('sips failed: ${r.stderr}');
    bases.add(jpg.readAsBytesSync());
  }
  for (var i = 0; i < videos.length; i++) {
    File(p.join(dir.path, '${videos[i].id}.jpg'))
        .writeAsBytesSync(bases[i % _distinctThumbs]);
  }
  done.writeAsStringSync('ok');
  return dir.path;
}

/// Gradient + shapes + seeded noise so JPEG size lands near the real ~23 KB.
Future<List<int>> _renderPng(int seed) async {
  const w = 480.0, h = 360.0;
  final rnd = math.Random(seed);
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  ui.Color c() => ui.Color.fromARGB(
    255,
    rnd.nextInt(256),
    rnd.nextInt(256),
    rnd.nextInt(256),
  );
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, w, h),
    ui.Paint()
      ..shader = ui.Gradient.linear(
        ui.Offset.zero,
        const ui.Offset(w, h),
        <ui.Color>[c(), c()],
      ),
  );
  for (var k = 0; k < 40; k++) {
    canvas.drawCircle(
      ui.Offset(rnd.nextDouble() * w, rnd.nextDouble() * h),
      8 + rnd.nextDouble() * 60,
      ui.Paint()..color = c().withValues(alpha: 0.5),
    );
  }
  final noise = ui.Paint();
  for (var k = 0; k < 6000; k++) {
    noise.color = c().withValues(alpha: 0.35);
    canvas.drawRect(
      ui.Rect.fromLTWH(rnd.nextDouble() * w, rnd.nextDouble() * h, 2, 2),
      noise,
    );
  }
  final image = await recorder.endRecording().toImage(w.toInt(), h.toInt());
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}
