import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/models/drive_models.dart';
import 'library_database.dart';
import 'path_utils.dart';
import 'rclone_config.dart';

class _SyncIsolateArgs {
  const _SyncIsolateArgs({
    required this.sendPort,
    required this.dbPath,
    required this.thumbsDirPath,
    required this.rcloneConfPath,
    required this.retryFailed,
  });

  final SendPort sendPort;
  final String dbPath;
  final String thumbsDirPath;
  final String rcloneConfPath;
  final bool retryFailed;
}

/// Runs incremental Google Drive v3 metadata & thumbnail sync in a background Isolate.
Future<void> runDriveSyncInIsolate({
  required String dbPath,
  required String thumbsDirPath,
  required String rcloneConfPath,
  required bool retryFailed,
  required void Function(SyncStatus status) onStatus,
}) async {
  final receivePort = ReceivePort();
  final doneCompleter = Completer<void>();

  late final StreamSubscription<dynamic> sub;
  sub = receivePort.listen((message) {
    if (message is Map<String, dynamic>) {
      final status = _statusFromMap(message);
      onStatus(status);
      if (!status.running) {
        if (!doneCompleter.isCompleted) {
          doneCompleter.complete();
        }
      }
    } else if (message == null) {
      if (!doneCompleter.isCompleted) {
        doneCompleter.complete();
      }
    }
  });

  await Isolate.spawn(
    _syncIsolateEntry,
    _SyncIsolateArgs(
      sendPort: receivePort.sendPort,
      dbPath: dbPath,
      thumbsDirPath: thumbsDirPath,
      rcloneConfPath: rcloneConfPath,
      retryFailed: retryFailed,
    ),
    onExit: receivePort.sendPort,
  );

  await doneCompleter.future;
  await sub.cancel();
  receivePort.close();
}

Map<String, dynamic> _statusToMap(SyncStatus s) => {
      'running': s.running,
      'phase': s.phase.index,
      'message': s.message,
      'totalToFetch': s.totalToFetch,
      'fetched': s.fetched,
      'failed': s.failed,
      'error': s.error,
    };

SyncStatus _statusFromMap(Map<String, dynamic> m) => SyncStatus(
      running: m['running'] as bool? ?? false,
      phase: SyncPhase.values[(m['phase'] as int?) ?? 0],
      message: m['message'] as String? ?? '',
      totalToFetch: m['totalToFetch'] as int? ?? 0,
      fetched: m['fetched'] as int? ?? 0,
      failed: m['failed'] as int? ?? 0,
      error: m['error'] as String?,
    );

Future<void> _syncIsolateEntry(_SyncIsolateArgs args) async {
  void emit(SyncStatus status) {
    args.sendPort.send(_statusToMap(status));
  }

  final client = http.Client();
  final tokenMgr = GoogleTokenManager(
    rcloneConfPath: args.rcloneConfPath,
    httpClient: client,
  );
  Database? db;

  try {
    emit(const SyncStatus(
      running: true,
      phase: SyncPhase.listing,
      message: 'Fetching folder & video list from Google Drive...',
    ));

    final thumbsDir = Directory(args.thumbsDirPath);
    if (!thumbsDir.existsSync()) {
      thumbsDir.createSync(recursive: true);
    }

    db = openLibraryDatabase(args.dbPath);
    ensureLibrarySchema(db);

    final root = await _driveApiGet(
      client,
      tokenMgr,
      'files/root',
      const {'fields': 'id,name'},
    );
    final rootId = root['id'] as String;

    emit(const SyncStatus(
      running: true,
      phase: SyncPhase.listing,
      message: 'Indexing folders...',
    ));

    final rawFolders = await _listAllDriveItems(
      client,
      tokenMgr,
      "mimeType = 'application/vnd.google-apps.folder' and trashed = false",
      'id,name,parents,modifiedTime',
    );

    emit(SyncStatus(
      running: true,
      phase: SyncPhase.listing,
      message:
          'Found ${_formatInt(rawFolders.length)} folders. Indexing videos...',
    ));

    final rawVideos = await _listAllDriveItems(
      client,
      tokenMgr,
      "mimeType contains 'video/' and trashed = false",
      'id,name,parents,mimeType,size,modifiedTime,thumbnailLink,videoMediaMetadata',
    );

    final folderMap = <String, _RawFolder>{};
    for (final f in rawFolders) {
      final parents = (f['parents'] as List<dynamic>?)?.cast<String>() ?? const [];
      folderMap[f['id'] as String] = _RawFolder(
        id: f['id'] as String,
        name: (f['name'] as String?) ?? 'Untitled',
        parentId: parents.isNotEmpty ? parents.first : null,
        modifiedTime: (f['modifiedTime'] as String?) ?? '',
      );
    }

    final pathCache = <String, (bool, String)>{rootId: (true, '')};

    (bool, String) resolveFolder(String? fid) {
      if (fid == null || fid.isEmpty) return const (false, '');
      final cached = pathCache[fid];
      if (cached != null) return cached;

      final visited = <String>{};
      final chain = <String>[];
      String? cur = fid;

      while (cur != null && !pathCache.containsKey(cur)) {
        if (!visited.add(cur)) {
          for (final node in chain) {
            pathCache[node] = const (false, '');
          }
          return const (false, '');
        }
        final info = folderMap[cur];
        if (info == null) {
          for (final node in chain) {
            pathCache[node] = const (false, '');
          }
          return const (false, '');
        }
        chain.add(cur);
        cur = info.parentId;
      }

      var (inMd, currPath) =
          (cur != null && pathCache.containsKey(cur))
              ? pathCache[cur]!
              : const (false, '');

      for (final node in chain.reversed) {
        if (inMd) {
          final seg = rcloneSanitizeName(folderMap[node]!.name);
          currPath = currPath.isNotEmpty ? '$currPath/$seg' : seg;
          pathCache[node] = (true, currPath);
        } else {
          pathCache[node] = const (false, '');
        }
      }
      return pathCache[fid] ?? const (false, '');
    }

    final folderRows = <_FolderRow>[];
    for (final entry in folderMap.entries) {
      final (inMd, relPath) = resolveFolder(entry.key);
      folderRows.add(_FolderRow(
        id: entry.key,
        name: entry.value.name,
        parentId: entry.value.parentId,
        relPath: relPath,
        inMyDrive: inMd ? 1 : 0,
        modifiedTime: entry.value.modifiedTime,
      ));
    }

    final existingVideos = <String, (String, String, int)>{};
    for (final row in db.select(
      'SELECT id, thumb_status, thumb_modified, last_opened FROM videos',
    )) {
      existingVideos[row['id'] as String] = (
        (row['thumb_status'] as String?) ?? 'pending',
        (row['thumb_modified'] as String?) ?? '',
        (row['last_opened'] as int?) ?? 0,
      );
    }

    final videoRows = <_VideoRow>[];
    final toDownload = <_ThumbTask>[];
    final seenVideoIds = <String>{};

    for (final v in rawVideos) {
      final vid = v['id'] as String;
      seenVideoIds.add(vid);
      final parents = (v['parents'] as List<dynamic>?)?.cast<String>() ?? const [];
      final parentId = parents.isNotEmpty ? parents.first : null;
      final (inMd, parentPath) = resolveFolder(parentId);
      final name = (v['name'] as String?) ?? 'Untitled';
      final sanitized = rcloneSanitizeName(name);
      final relPath = inMd
          ? (parentPath.isNotEmpty ? '$parentPath/$sanitized' : sanitized)
          : '';

      final vmeta = (v['videoMediaMetadata'] as Map<String, dynamic>?) ?? const {};
      final size = int.tryParse('${v['size'] ?? 0}') ?? 0;
      final durationMs = int.tryParse('${vmeta['durationMillis'] ?? 0}') ?? 0;
      final width = (vmeta['width'] as num?)?.toInt() ?? 0;
      final height = (vmeta['height'] as num?)?.toInt() ?? 0;
      final modTime = (v['modifiedTime'] as String?) ?? '';
      final thumbLink = (v['thumbnailLink'] as String?) ?? '';

      final prev = existingVideos[vid] ?? const ('pending', '', 0);
      final prevStatus = prev.$1;
      final prevMod = prev.$2;
      final lastOpened = prev.$3;

      final thumbFile = File(p.join(args.thumbsDirPath, '$vid.jpg'));
      final hasLocal = thumbFile.existsSync() && thumbFile.lengthSync() > 200;

      String thumbStatus;
      if (hasLocal && prevMod == modTime) {
        thumbStatus = 'ok';
      } else if (hasLocal && thumbLink.isEmpty) {
        thumbStatus = 'ok';
      } else if (thumbLink.isNotEmpty) {
        if (!hasLocal ||
            prevMod != modTime ||
            (args.retryFailed && prevStatus != 'ok')) {
          toDownload.add(_ThumbTask(vid, thumbLink, modTime));
          thumbStatus = hasLocal ? 'ok' : 'pending';
        } else {
          thumbStatus = prevStatus;
        }
      } else {
        thumbStatus = 'none';
      }

      videoRows.add(_VideoRow(
        id: vid,
        name: name,
        parentId: parentId,
        relPath: relPath,
        inMyDrive: inMd ? 1 : 0,
        mimeType: (v['mimeType'] as String?) ?? '',
        size: size,
        modifiedTime: modTime,
        durationMs: durationMs,
        width: width,
        height: height,
        thumbStatus: thumbStatus,
        thumbModified: hasLocal ? prevMod : '',
        lastOpened: lastOpened,
      ));
    }

    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES('root_id', ?)",
        [rootId],
      );
      db.execute('DELETE FROM folders;');
      final fStmt = db.prepare(
        'INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time) '
        'VALUES(?,?,?,?,?,?)',
      );
      try {
        for (final f in folderRows) {
          fStmt.execute([
            f.id,
            f.name,
            f.parentId,
            f.relPath,
            f.inMyDrive,
            f.modifiedTime,
          ]);
        }
      } finally {
        fStmt.close();
      }

      db.execute('DELETE FROM videos;');
      final vStmt = db.prepare('''
        INSERT INTO videos(
          id, name, parent_id, rel_path, in_my_drive, mime_type,
          size, modified_time, duration_ms, width, height,
          thumb_status, thumb_modified, last_opened
        ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      ''');
      try {
        for (final v in videoRows) {
          vStmt.execute([
            v.id,
            v.name,
            v.parentId,
            v.relPath,
            v.inMyDrive,
            v.mimeType,
            v.size,
            v.modifiedTime,
            v.durationMs,
            v.width,
            v.height,
            v.thumbStatus,
            v.thumbModified,
            v.lastOpened,
          ]);
        }
      } finally {
        vStmt.close();
      }
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }

    // Prune orphaned thumbnails for videos removed/trashed from Drive.
    try {
      for (final entity in thumbsDir.listSync(followLinks: false)) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (name.endsWith('.jpg') && !name.startsWith('.')) {
            final stem = name.substring(0, name.length - 4);
            if (!seenVideoIds.contains(stem)) {
              try {
                entity.deleteSync();
              } on FileSystemException {
                // Ignore unlink errors.
              }
            }
          }
        }
      }
    } on FileSystemException {
      // Ignore directory scan errors.
    }

    final totalToFetch = toDownload.length;
    var fetched = 0;
    var failed = 0;

    emit(SyncStatus(
      running: true,
      phase: SyncPhase.downloading,
      totalToFetch: totalToFetch,
      message: totalToFetch > 0
          ? 'Downloading ${_formatInt(totalToFetch)} new thumbnails (0 video bytes)...'
          : 'All thumbnails are already cached permanently!',
    ));

    if (toDownload.isNotEmpty) {
      final batchUpdates = <(String, String, String)>[];

      void flushUpdates() {
        if (batchUpdates.isEmpty) return;
        db!.execute('BEGIN IMMEDIATE;');
        final stmt = db.prepare(
          'UPDATE videos SET thumb_status = ?, thumb_modified = ? WHERE id = ?',
        );
        try {
          for (final u in batchUpdates) {
            stmt.execute([u.$1, u.$2, u.$3]);
          }
          db.execute('COMMIT;');
        } catch (_) {
          db.execute('ROLLBACK;');
          rethrow;
        } finally {
          stmt.close();
          batchUpdates.clear();
        }
      }

      var cursor = 0;
      Future<void> worker() async {
        while (true) {
          if (cursor >= toDownload.length) return;
          final task = toDownload[cursor++];
          final ok = await _downloadThumbnail(
            client: client,
            tokenMgr: tokenMgr,
            thumbsDirPath: args.thumbsDirPath,
            fileId: task.id,
            thumbnailLink: task.link,
          );
          if (ok) {
            batchUpdates.add(('ok', task.modTime, task.id));
            fetched++;
          } else {
            batchUpdates.add(('failed', '', task.id));
            failed++;
          }
          if (batchUpdates.length >= 50) {
            flushUpdates();
            final done = fetched + failed;
            emit(SyncStatus(
              running: true,
              phase: SyncPhase.downloading,
              totalToFetch: totalToFetch,
              fetched: fetched,
              failed: failed,
              message:
                  'Cached ${_formatInt(done)} / ${_formatInt(totalToFetch)} thumbnails...',
            ));
          }
        }
      }

      final concurrency = toDownload.length < 16 ? toDownload.length : 16;
      await Future.wait([
        for (var i = 0; i < concurrency; i++) worker(),
      ]);
      flushUpdates();
    }

    final now = DateTime.now();
    final nowIso = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}';

    db.execute(
      "INSERT OR REPLACE INTO meta(key, value) VALUES('last_sync', ?)",
      [nowIso],
    );

    final totalVideosStr = _formatInt(rawVideos.length);
    final finalMsg = fetched > 0
        ? 'Synced $totalVideosStr videos (${_formatInt(fetched)} new thumbnails saved).'
        : 'Up to date — $totalVideosStr videos indexed (no new thumbnails needed).';

    emit(SyncStatus(
      running: false,
      phase: SyncPhase.done,
      totalToFetch: totalToFetch,
      fetched: fetched,
      failed: failed,
      message: finalMsg,
    ));
  } catch (e) {
    emit(SyncStatus(
      running: false,
      phase: SyncPhase.error,
      error: e.toString(),
      message: 'Sync error: $e',
    ));
  } finally {
    db?.close();
    client.close();
  }
}

Future<Map<String, dynamic>> _driveApiGet(
  http.Client client,
  GoogleTokenManager tokenMgr,
  String path,
  Map<String, String> params,
) async {
  final uri = Uri.https('www.googleapis.com', '/drive/v3/$path', params);
  for (var attempt = 0; attempt < 2; attempt++) {
    final token = await tokenMgr.getToken(forceRefresh: attempt > 0);
    final resp = await client.get(
      uri,
      headers: {'Authorization': 'Bearer $token'},
    ).timeout(const Duration(seconds: 30));

    if (resp.statusCode == 401 && attempt == 0) {
      continue;
    }
    if (resp.statusCode != 200) {
      throw HttpException(
        'Drive API $path failed (${resp.statusCode}): ${resp.body}',
      );
    }
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }
  throw StateError('Unreachable');
}

Future<List<Map<String, dynamic>>> _listAllDriveItems(
  http.Client client,
  GoogleTokenManager tokenMgr,
  String query,
  String fields,
) async {
  final items = <Map<String, dynamic>>[];
  String? pageToken;

  while (true) {
    final params = <String, String>{
      'q': query,
      'pageSize': '1000',
      'fields': 'nextPageToken,files($fields)',
      'supportsAllDrives': 'true',
      'includeItemsFromAllDrives': 'true',
    };
    if (pageToken != null && pageToken.isNotEmpty) {
      params['pageToken'] = pageToken;
    }
    final data = await _driveApiGet(client, tokenMgr, 'files', params);
    final files = (data['files'] as List<dynamic>?) ?? const [];
    for (final f in files) {
      if (f is Map<String, dynamic>) {
        items.add(f);
      }
    }
    pageToken = data['nextPageToken'] as String?;
    if (pageToken == null || pageToken.isEmpty) {
      break;
    }
  }
  return items;
}

Future<bool> _downloadThumbnail({
  required http.Client client,
  required GoogleTokenManager tokenMgr,
  required String thumbsDirPath,
  required String fileId,
  required String thumbnailLink,
}) async {
  final dest = File(p.join(thumbsDirPath, '$fileId.jpg'));
  final tmp = File(p.join(thumbsDirPath, '.$fileId.jpg.tmp'));

  final hiLink = thumbnailLink.replaceFirst(RegExp(r'=s\d+$'), '=s480');
  final urls = hiLink == thumbnailLink ? [hiLink] : [hiLink, thumbnailLink];

  for (final url in urls) {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final token = await tokenMgr.getToken(forceRefresh: attempt == 1);
        final resp = await client.get(
          Uri.parse(url),
          headers: {
            'Authorization': 'Bearer $token',
            'User-Agent': 'DriveGallery/1.0',
          },
        ).timeout(const Duration(seconds: 20));

        if (resp.statusCode == 200) {
          final bytes = resp.bodyBytes;
          if (bytes.length < 200) {
            break;
          }
          await tmp.writeAsBytes(bytes, flush: true);
          await tmp.rename(dest.path);
          return true;
        }

        if (resp.statusCode == 401 && attempt == 0) {
          continue;
        }
        if ((resp.statusCode == 429 ||
                resp.statusCode == 500 ||
                resp.statusCode == 502 ||
                resp.statusCode == 503 ||
                resp.statusCode == 504) &&
            attempt < 2) {
          await Future<void>.delayed(
            Duration(milliseconds: 600 * (attempt + 1)),
          );
          continue;
        }
        break;
      } catch (_) {
        if (attempt < 2) {
          await Future<void>.delayed(
            Duration(milliseconds: 500 * (attempt + 1)),
          );
          continue;
        }
        break;
      }
    }
  }

  try {
    if (tmp.existsSync()) {
      tmp.deleteSync();
    }
  } on FileSystemException {
    // Ignore cleanup error.
  }
  return false;
}

String _formatInt(int value) {
  final s = value.toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) {
      buf.write(',');
    }
    buf.write(s[i]);
  }
  return buf.toString();
}

class _RawFolder {
  const _RawFolder({
    required this.id,
    required this.name,
    required this.parentId,
    required this.modifiedTime,
  });

  final String id;
  final String name;
  final String? parentId;
  final String modifiedTime;
}

class _FolderRow {
  const _FolderRow({
    required this.id,
    required this.name,
    required this.parentId,
    required this.relPath,
    required this.inMyDrive,
    required this.modifiedTime,
  });

  final String id;
  final String name;
  final String? parentId;
  final String relPath;
  final int inMyDrive;
  final String modifiedTime;
}

class _ThumbTask {
  const _ThumbTask(this.id, this.link, this.modTime);

  final String id;
  final String link;
  final String modTime;
}

class _VideoRow {
  const _VideoRow({
    required this.id,
    required this.name,
    required this.parentId,
    required this.relPath,
    required this.inMyDrive,
    required this.mimeType,
    required this.size,
    required this.modifiedTime,
    required this.durationMs,
    required this.width,
    required this.height,
    required this.thumbStatus,
    required this.thumbModified,
    required this.lastOpened,
  });

  final String id;
  final String name;
  final String? parentId;
  final String relPath;
  final int inMyDrive;
  final String mimeType;
  final int size;
  final String modifiedTime;
  final int durationMs;
  final int width;
  final int height;
  final String thumbStatus;
  final String thumbModified;
  final int lastOpened;
}
