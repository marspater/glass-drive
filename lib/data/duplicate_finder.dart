import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../core/models/drive_models.dart';
import '../core/tasks/task_models.dart';
import 'library_database.dart';
import 'drive_api_client.dart';
import 'task_centre.dart';

const String contentHashKind = 'content_hash';
const String localHashMetaPrefix = 'verified_revision_hash:';

String contentHashKey(List<String> fileIds) {
  final sorted = <String>[...fileIds]..sort();
  return 'content_hash:${sorted.join(',')}';
}

/// Queues opt-in Stage 3 byte-level content hash verification on [TaskCentre].
TaskRecord enqueueContentHashVerification(
  TaskCentre centre,
  List<String> fileIds, {
  TaskClass cls = TaskClass.maintenance,
  int priority = 0,
}) {
  final sorted = <String>[...fileIds.toSet()]..sort();
  return centre.enqueue(
    contentHashKind,
    key: contentHashKey(sorted),
    cls: cls,
    priority: priority,
    persistent: false,
    args: <String, Object?>{'fileIds': sorted},
  );
}

/// Staged duplicate detection over the local SQLite library index.
///
/// Never triggers Drive network calls or downloads file content during [scan].
class DuplicateFinder {
  DuplicateFinder(this._db);

  final Database _db;

  static final Uint8List _popcountByte = _buildPopcountTable();

  static Uint8List _buildPopcountTable() {
    final table = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      var v = i;
      var c = 0;
      while (v != 0) {
        c += v & 1;
        v >>= 1;
      }
      table[i] = c;
    }
    return table;
  }

  /// Hamming distance between two 64-bit perceptual hashes.
  static int hammingDistance(int a, int b) {
    var x = a ^ b;
    var dist = 0;
    for (var i = 0; i < 8; i++) {
      dist += _popcountByte[x & 0xFF];
      x >>>= 8;
    }
    return dist;
  }

  /// Runs Stages 1, 2, and 4 on the shared SQLite index in `< 2 s` for 5k files.
  DuplicateScanResult scan({
    bool includeVisuallySimilar = true,
    int maxHammingDistance = 10,
  }) {
    final sw = Stopwatch()..start();
    return withSqliteBusyRetry(() {
      final lastSyncRows = _db.select(
        "SELECT value FROM meta WHERE key = 'last_sync'",
      );
      final lastSync = lastSyncRows.isEmpty
          ? null
          : lastSyncRows.first['value'] as String?;

      final tagCounts = <String, int>{};
      for (final r in _db.select(
        'SELECT file_id, COUNT(*) AS cnt FROM file_tags GROUP BY file_id',
      )) {
        tagCounts[r['file_id'] as String] = (r['cnt'] as int?) ?? 0;
      }

      final localHashes = <String, _LocalHashRecord>{};
      for (final r in _db.select(
        'SELECT key, value FROM meta WHERE substr(key, 1, ?) = ?',
        [localHashMetaPrefix.length, localHashMetaPrefix],
      )) {
        final key = r['key'] as String;
        final fileId = key.substring(localHashMetaPrefix.length);
        final parsed = _LocalHashRecord.tryParse(r['value'] as String?);
        if (parsed != null) {
          localHashes[fileId] = parsed;
        }
      }

      final rows = _db.select('''
        SELECT f.id, f.name, f.parent_id, f.rel_path, f.in_my_drive,
               f.mime_type, f.size, f.created_time, f.modified_time,
               f.duration_ms, f.width, f.height, f.starred, f.trashed,
               f.md5, f.sha1, f.sha256, f.owner_email, f.shared, f.drive_id, f.version,
               COALESCE(l.thumb_status, 'pending') AS thumb_status,
               COALESCE(l.last_opened, 0) AS last_opened,
               l.thumb_score, l.phash
        FROM files f
        LEFT JOIN file_local l ON l.file_id = f.id
        WHERE f.trashed = 0 AND (f.size > 0 OR l.phash IS NOT NULL)
          -- Only the user's own files: a copy someone shared, or one in a
          -- shared drive, is neither safe to keep nor theirs to trash.
          AND NOT (f.owned_by_me = 0
                   AND (f.shared = 1 OR COALESCE(f.drive_id, '') != ''))
      ''');

      final candidates = <_Candidate>[];
      final sizeBuckets = <int, List<_Candidate>>{};

      for (final r in rows) {
        final id = r['id'] as String;
        final size = (r['size'] as int?) ?? 0;
        final modTime = (r['modified_time'] as String?) ?? '';
        final file = DriveFile(
          id: id,
          name: r['name'] as String,
          parentId: r['parent_id'] as String?,
          relPath: (r['rel_path'] as String?) ?? '',
          inMyDrive: ((r['in_my_drive'] as int?) ?? 0) == 1,
          mimeType: (r['mime_type'] as String?) ?? '',
          size: size,
          modifiedTime: modTime,
          durationMs: (r['duration_ms'] as int?) ?? 0,
          width: (r['width'] as int?) ?? 0,
          height: (r['height'] as int?) ?? 0,
          thumbStatus: (r['thumb_status'] as String?) ?? 'pending',
          lastOpened: (r['last_opened'] as int?) ?? 0,
          createdTime: r['created_time'] as String?,
          starred: ((r['starred'] as int?) ?? 0) == 1,
          md5: r['md5'] as String?,
          sha1: r['sha1'] as String?,
          sha256: r['sha256'] as String?,
          ownerEmail: r['owner_email'] as String?,
          shared: ((r['shared'] as int?) ?? 0) == 1,
          driveId: r['drive_id'] as String?,
          thumbScore: (r['thumb_score'] as num?)?.toDouble(),
          phash: r['phash'] as int?,
        );
        final lh = localHashes[id];
        final validLocal =
            lh != null &&
                lh.size == size &&
                lh.modifiedTime == modTime &&
                (r['version'] == null || lh.version == r['version'].toString())
            ? lh
            : null;
        final c = _Candidate(
          file: file,
          tagCount: tagCounts[id] ?? 0,
          localSha256: validLocal?.sha256,
          localMd5: validLocal?.md5,
          normalizedName: _normalizeName(file.name),
          createdSortKey: _dateSortKey(file.createdTime, file.modifiedTime),
        );
        candidates.add(c);
        if (size > 0) {
          sizeBuckets.putIfAbsent(size, () => <_Candidate>[]).add(c);
        }
      }

      final assignedIds = <String>{};
      final groups = <DuplicateGroup>[];

      // Stage 2: Provider checksum & verified Stage 3 local hash match.
      for (final bucket in sizeBuckets.values) {
        if (bucket.length < 2) continue;

        final remaining = List<_Candidate>.of(bucket);
        void groupByHash(
          String? Function(_Candidate c) extractor,
          String reason,
        ) {
          final byHash = <String, List<_Candidate>>{};
          for (final c in remaining) {
            if (assignedIds.contains(c.file.id)) continue;
            final h = extractor(c)?.trim().toLowerCase();
            if (h == null || h.isEmpty) continue;
            byHash.putIfAbsent(h, () => <_Candidate>[]).add(c);
          }
          for (final entry in byHash.entries) {
            if (entry.value.length < 2) continue;
            groups.add(
              _buildGroup(
                id: 'confirmed_${entry.key}',
                confidence: DuplicateConfidence.confirmedIdentical,
                members: entry.value,
                matchReason: reason,
                checksumVerified: true,
              ),
            );
            for (final m in entry.value) {
              assignedIds.add(m.file.id);
            }
          }
        }

        groupByHash((c) => c.file.sha256, 'Matching SHA-256 checksum');
        groupByHash((c) => c.file.sha1, 'Matching SHA-1 checksum');
        groupByHash((c) => c.file.md5, 'Matching MD5 checksum');
        groupByHash((c) => c.localSha256, 'Verified local SHA-256 hash');
        groupByHash((c) => c.localMd5, 'Verified local MD5 hash');
      }

      // Stage 4a: Probable duplicates (same size + duration/res + similar name).
      for (final bucket in sizeBuckets.values) {
        final pool = <_Candidate>[
          for (final c in bucket)
            if (!assignedIds.contains(c.file.id)) c,
        ];
        if (pool.length < 2) continue;

        final n = pool.length;
        final uf = _UnionFind(n);
        for (var i = 0; i < n; i++) {
          for (var j = i + 1; j < n; j++) {
            if (_areProbableMatch(pool[i], pool[j])) {
              uf.union(i, j);
            }
          }
        }
        for (final component in uf.components()) {
          if (component.length < 2) continue;
          final members = <_Candidate>[for (final idx in component) pool[idx]];
          final sortedIds = members.map((m) => m.file.id).toList()..sort();
          groups.add(
            _buildGroup(
              id: 'probable_${sortedIds.first}',
              confidence: DuplicateConfidence.probable,
              members: members,
              matchReason: 'Same size, media specs & similar name',
            ),
          );
          for (final m in members) {
            assignedIds.add(m.file.id);
          }
        }
      }

      // Stage 4b: Visually similar (Hamming distance <= maxHammingDistance on phash).
      if (includeVisuallySimilar) {
        // A near-uniform frame (dark, white) hashes to almost all 0 or 1 bits
        // and would chain unrelated videos together.
        bool informative(int h) {
          final ones = hammingDistance(h, 0);
          return ones > 2 && ones < 62;
        }

        final visualPool = <_Candidate>[
          for (final c in candidates)
            if (!assignedIds.contains(c.file.id) &&
                c.file.phash != null &&
                informative(c.file.phash!))
              c,
        ];
        if (visualPool.length >= 2) {
          final n = visualPool.length;
          final uf = _UnionFind(n);
          final minDistForComponent = <int, int>{};

          if (maxHammingDistance <= 10) {
            // Pigeonhole multi-index hashing: 11 bands across 64 bits
            // guarantees >= 1 exact 6-bit (or 4-bit) band match for d <= 10.
            final bands = List<Map<int, List<int>>>.generate(
              11,
              (_) => <int, List<int>>{},
            );
            for (var i = 0; i < n; i++) {
              final h = visualPool[i].file.phash!;
              for (var b = 0; b < 11; b++) {
                final chunk = _bandChunk(h, b);
                bands[b].putIfAbsent(chunk, () => <int>[]).add(i);
              }
            }
            final checkedPairs = <int>{};
            for (var i = 0; i < n; i++) {
              final h1 = visualPool[i].file.phash!;
              for (var b = 0; b < 11; b++) {
                final bucket = bands[b][_bandChunk(h1, b)];
                if (bucket == null || bucket.length < 2) continue;
                for (final j in bucket) {
                  if (j <= i) continue;
                  final pairKey = (i << 20) | j;
                  if (!checkedPairs.add(pairKey)) continue;
                  final d = hammingDistance(h1, visualPool[j].file.phash!);
                  if (d <= maxHammingDistance) {
                    uf.union(i, j);
                    final root = uf.find(i);
                    final prev = minDistForComponent[root];
                    if (prev == null || d < prev) {
                      minDistForComponent[root] = d;
                    }
                  }
                }
              }
            }
          } else {
            for (var i = 0; i < n; i++) {
              final h1 = visualPool[i].file.phash!;
              for (var j = i + 1; j < n; j++) {
                final d = hammingDistance(h1, visualPool[j].file.phash!);
                if (d <= maxHammingDistance) {
                  uf.union(i, j);
                }
              }
            }
          }

          for (final component in uf.components()) {
            if (component.length < 2) continue;
            final members = <_Candidate>[
              for (final idx in component) visualPool[idx],
            ];
            var minDist = maxHammingDistance;
            for (var i = 0; i < members.length; i++) {
              for (var j = i + 1; j < members.length; j++) {
                final d = hammingDistance(
                  members[i].file.phash!,
                  members[j].file.phash!,
                );
                if (d < minDist) minDist = d;
              }
            }
            final sortedIds = members.map((m) => m.file.id).toList()..sort();
            groups.add(
              _buildGroup(
                id: 'visual_${sortedIds.first}',
                confidence: DuplicateConfidence.visuallySimilar,
                members: members,
                matchReason: 'Visually similar (Hamming distance $minDist)',
                hammingDistance: minDist,
              ),
            );
          }
        }
      }

      groups.sort((a, b) {
        final confCmp = a.confidence.index.compareTo(b.confidence.index);
        if (confCmp != 0) return confCmp;
        return b.reclaimableBytes.compareTo(a.reclaimableBytes);
      });

      var totalReclaimable = 0;
      for (final g in groups) {
        totalReclaimable += g.reclaimableBytes;
      }

      sw.stop();
      return DuplicateScanResult(
        groups: groups,
        totalReclaimableBytes: totalReclaimable,
        scannedFiles: candidates.length,
        elapsedMs: sw.elapsedMilliseconds,
        lastSync: lastSync,
      );
    });
  }

  static int _bandChunk(int hash, int bandIndex) {
    final shift = bandIndex * 6;
    final mask = bandIndex == 10 ? 0xF : 0x3F;
    return (hash >>> shift) & mask;
  }

  static bool _areProbableMatch(_Candidate a, _Candidate b) {
    if (_haveConflictingHashes(a, b)) return false;

    final fa = a.file;
    final fb = b.file;
    if (fa.durationMs > 0 &&
        fb.durationMs > 0 &&
        (fa.durationMs - fb.durationMs).abs() > 1000) {
      return false;
    }
    if (fa.width > 0 &&
        fa.height > 0 &&
        fb.width > 0 &&
        fb.height > 0 &&
        (fa.width != fb.width || fa.height != fb.height)) {
      return false;
    }
    if (a.normalizedName.isEmpty || b.normalizedName.isEmpty) {
      return false;
    }
    if (a.normalizedName == b.normalizedName) return true;
    return _nameSimilarity(a.normalizedName, b.normalizedName) >= 0.72;
  }

  static bool _haveConflictingHashes(_Candidate a, _Candidate b) {
    bool differs(String? x, String? y) =>
        x != null &&
        x.isNotEmpty &&
        y != null &&
        y.isNotEmpty &&
        x.toLowerCase() != y.toLowerCase();

    return differs(a.file.sha256, b.file.sha256) ||
        differs(a.file.sha1, b.file.sha1) ||
        differs(a.file.md5, b.file.md5) ||
        differs(a.localSha256, b.localSha256);
  }

  static DuplicateGroup _buildGroup({
    required String id,
    required DuplicateConfidence confidence,
    required List<_Candidate> members,
    required String matchReason,
    bool checksumVerified = false,
    int? hammingDistance,
  }) {
    final sorted = List<_Candidate>.of(members)..sort(_compareKeeperPriority);
    final keeper = sorted.first;
    final runnerUp = sorted[1];
    final keeperReason = _explainKeeper(keeper, runnerUp);

    var reclaimable = 0;
    for (var i = 1; i < sorted.length; i++) {
      reclaimable += sorted[i].file.size;
    }

    return DuplicateGroup(
      id: id,
      confidence: confidence,
      files: <DriveFile>[for (final m in sorted) m.file],
      recommendedKeeperId: keeper.file.id,
      keeperReason: keeperReason,
      reclaimableBytes: reclaimable,
      matchReason: matchReason,
      checksumVerified: checksumVerified,
      hammingDistance: hammingDistance,
    );
  }

  /// Priority: shared > starred > tagged > oldest > inMyDrive > id.
  static int _compareKeeperPriority(_Candidate a, _Candidate b) {
    if (a.file.shared != b.file.shared) return a.file.shared ? -1 : 1;
    if (a.file.starred != b.file.starred) return a.file.starred ? -1 : 1;
    final aTagged = a.tagCount > 0;
    final bTagged = b.tagCount > 0;
    if (aTagged != bTagged) return aTagged ? -1 : 1;
    if (a.tagCount != b.tagCount) return b.tagCount.compareTo(a.tagCount);
    final dateCmp = a.createdSortKey.compareTo(b.createdSortKey);
    if (dateCmp != 0) return dateCmp;
    if (a.file.inMyDrive != b.file.inMyDrive) {
      return a.file.inMyDrive ? -1 : 1;
    }
    return a.file.id.compareTo(b.file.id);
  }

  static String _explainKeeper(_Candidate keeper, _Candidate runnerUp) {
    if (keeper.file.shared && !runnerUp.file.shared) {
      return 'Shared with others';
    }
    if (keeper.file.starred && !runnerUp.file.starred) {
      return 'Starred favorite';
    }
    if (keeper.tagCount > 0 && runnerUp.tagCount == 0) {
      return 'Tagged (${keeper.tagCount})';
    }
    if (keeper.tagCount > runnerUp.tagCount) {
      return 'Most tagged (${keeper.tagCount})';
    }
    if (keeper.createdSortKey.compareTo(runnerUp.createdSortKey) < 0) {
      return 'Oldest copy';
    }
    if (keeper.file.inMyDrive && !runnerUp.file.inMyDrive) {
      return 'In My Drive';
    }
    return 'Primary copy';
  }

  static String _dateSortKey(String? createdTime, String modifiedTime) {
    final c = (createdTime ?? '').trim();
    if (c.isNotEmpty) return c;
    final m = modifiedTime.trim();
    return m.isNotEmpty ? m : '9999-99-99T99:99:99Z';
  }

  static String _normalizeName(String raw) {
    var s = raw.trim().toLowerCase();
    final dot = s.lastIndexOf('.');
    if (dot > 0) {
      s = s.substring(0, dot);
    }
    s = s.replaceFirst(RegExp(r'^copy of\s+'), '');
    s = s.replaceAll(RegExp(r'\s*\(\d+\)\s*$'), '');
    s = s.replaceAll(RegExp(r'[\s_-]+copy(\s+\d+)?$'), '');
    s = s.replaceAll(RegExp(r'[_\-.]+'), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s;
  }

  static double _nameSimilarity(String a, String b) {
    if (a == b) return 1.0;
    final maxLen = math.max(a.length, b.length);
    if (maxLen == 0) return 1.0;
    final dist = _levenshtein(a, b);
    return 1.0 - (dist / maxLen);
  }

  static int _levenshtein(String a, String b) {
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    var curr = List<int>.filled(b.length + 1, 0);
    for (var i = 0; i < a.length; i++) {
      curr[0] = i + 1;
      for (var j = 0; j < b.length; j++) {
        final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
        curr[j + 1] = math.min(
          math.min(curr[j] + 1, prev[j + 1] + 1),
          prev[j] + cost,
        );
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }
    return prev[b.length];
  }
}

class _Candidate {
  const _Candidate({
    required this.file,
    required this.tagCount,
    required this.localSha256,
    required this.localMd5,
    required this.normalizedName,
    required this.createdSortKey,
  });

  final DriveFile file;
  final int tagCount;
  final String? localSha256;
  final String? localMd5;
  final String normalizedName;
  final String createdSortKey;
}

class _LocalHashRecord {
  const _LocalHashRecord({
    required this.size,
    required this.modifiedTime,
    required this.sha256,
    required this.md5,
    required this.version,
  });

  static _LocalHashRecord? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final size = (decoded['size'] as num?)?.toInt();
      final modTime = decoded['modifiedTime'] as String?;
      final sha256 = decoded['sha256'] as String?;
      final md5 = decoded['md5'] as String?;
      if (size == null || modTime == null || sha256 == null) return null;
      return _LocalHashRecord(
        size: size,
        modifiedTime: modTime,
        sha256: sha256,
        md5: md5 ?? '',
        version: decoded['version'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  final int size;
  final String modifiedTime;
  final String sha256;
  final String md5;
  final String? version;
}

class _UnionFind {
  _UnionFind(int n) : _parent = List<int>.generate(n, (i) => i);

  final List<int> _parent;

  int find(int x) {
    var r = x;
    while (_parent[r] != r) {
      _parent[r] = _parent[_parent[r]];
      r = _parent[r];
    }
    return r;
  }

  void union(int a, int b) {
    final ra = find(a);
    final rb = find(b);
    if (ra != rb) {
      _parent[rb] = ra;
    }
  }

  List<List<int>> components() {
    final map = <int, List<int>>{};
    for (var i = 0; i < _parent.length; i++) {
      map.putIfAbsent(find(i), () => <int>[]).add(i);
    }
    return map.values.toList();
  }
}

/// Runs opt-in Stage 3 content hash verification tasks on [TaskCentre].
class ContentHashRunner implements TaskRunner {
  ContentHashRunner({
    required this.dbPath,
    required this.mountDir,
    this.resolveLocalPath,
    this.driveClient,
    this.onCompleted,
    this.hashWorkerEntry,
  });

  final void Function(SendPort)? hashWorkerEntry;
  final String dbPath;
  final String Function() mountDir;
  final DriveApiClient? Function()? driveClient;
  final Future<String?> Function(String fileId, String relPath)?
  resolveLocalPath;

  /// Invoked after hashing finishes with the verified `fileIds`.
  void Function(List<String> fileIds)? onCompleted;

  Database? _db;
  bool _closed = false;

  @override
  String get kind => contentHashKind;

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    final rawIds = t.args['fileIds'];
    if (rawIds is! List) return;
    final fileIds = rawIds.whereType<String>().toList();
    if (fileIds.isEmpty) return;

    final db = _conn();
    final doneIds = <String>[];

    for (var i = 0; i < fileIds.length; i++) {
      if (ctx.isCancelled) {
        throw const TaskError('Cancelled');
      }
      final fileId = fileIds[i];
      final row = withSqliteBusyRetry(
        () => db.select(
          'SELECT rel_path, size, modified_time, version FROM files WHERE id = ? AND trashed = 0',
          [fileId],
        ),
      ).firstOrNull;
      if (row == null) throw const TaskError('File no longer indexed');

      final relPath = (row['rel_path'] as String?) ?? '';
      final size = (row['size'] as int?) ?? 0;
      final modTime = (row['modified_time'] as String?) ?? '';
      final indexedVersion = row['version']?.toString();
      final api = driveClient?.call();
      final resolver = resolveLocalPath;
      ({String version, int size, String modifiedTime})? before;
      final ({String sha256, String md5}) hashes;
      if (resolver != null) {
        // Explicit trusted fixture resolver, never the default mount path.
        final path = await resolver(fileId, relPath);
        if (path == null || path.isEmpty) {
          throw const TaskError('File unavailable');
        }
        hashes = await _hashLocalFileInIsolate(path, size, ctx);
      } else {
        if (api == null) {
          throw const TaskError(
            'Drive content verification unavailable',
            retryable: true,
          );
        }
        before = await api.contentRevision(fileId);
        if (before == null ||
            before.size != size ||
            (indexedVersion != null && before.version != indexedVersion) ||
            DateTime.tryParse(before.modifiedTime) !=
                DateTime.tryParse(modTime) ||
            DateTime.tryParse(modTime) == null) {
          throw const TaskError(
            'File changed; sync before verifying',
            retryable: true,
          );
        }
        hashes = await _hashContent(api.fileContent(fileId), size, ctx);
      }
      if (before != null && await api!.contentRevision(fileId) != before) {
        throw const TaskError(
          'File changed during verification',
          retryable: true,
        );
      }
      final current = db.select(
        'SELECT size, modified_time, version FROM files WHERE id = ? AND trashed = 0',
        [fileId],
      ).firstOrNull;
      if (current == null ||
          current['size'] != size ||
          current['modified_time'] != modTime ||
          current['version']?.toString() != indexedVersion) {
        throw const TaskError(
          'Indexed file changed during verification',
          retryable: true,
        );
      }

      final payload = jsonEncode(<String, Object?>{
        'size': size,
        'modifiedTime': modTime,
        'version': before?.version ?? indexedVersion,
        'sha256': hashes.sha256,
        'md5': hashes.md5,
      });
      withSqliteBusyRetry(() {
        db.execute('INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?)', [
          '$localHashMetaPrefix$fileId',
          payload,
        ]);
      });
      doneIds.add(fileId);
      ctx.progress((i + 1) / fileIds.length);
    }

    if (doneIds.isNotEmpty) {
      onCompleted?.call(doneIds);
    }
  }

  Future<({String sha256, String md5})> _hashLocalFileInIsolate(
    String path,
    int expectedSize,
    TaskContext ctx,
  ) async {
    if (ctx.isCancelled) throw const TaskError('Cancelled');
    final result = await Isolate.run(() {
      final sha = Sha256Digest();
      final md5 = Md5Digest();
      var bytes = 0;
      final raf = File(path).openSync();
      try {
        final buffer = Uint8List(256 * 1024);
        while (true) {
          final read = raf.readIntoSync(buffer);
          if (read <= 0) break;
          bytes += read;
          if (bytes > expectedSize) {
            return (status: 'oversize', sha256: '', md5: '');
          }
          sha.add(buffer, 0, read);
          md5.add(buffer, 0, read);
        }
      } finally {
        raf.closeSync();
      }
      if (bytes != expectedSize) {
        return (status: 'incomplete', sha256: '', md5: '');
      }
      return (status: 'ok', sha256: sha.finishHex(), md5: md5.finishHex());
    });
    if (ctx.isCancelled) throw const TaskError('Cancelled');
    if (result.status == 'oversize') {
      throw const TaskError('File size changed', retryable: true);
    }
    if (result.status == 'incomplete') {
      throw const TaskError('Incomplete file content', retryable: true);
    }
    return (sha256: result.sha256, md5: result.md5);
  }

  Future<({String sha256, String md5})> _hashContent(
    Stream<List<int>> content,
    int expectedSize,
    TaskContext ctx,
  ) async {
    final replyPort = ReceivePort();
    Isolate? isolate;
    final events = StreamIterator<Object?>(replyPort);
    try {
      isolate = await Isolate.spawn(
        hashWorkerEntry ?? _hashWorkerEntry,
        replyPort.sendPort,
        onError: replyPort.sendPort,
        onExit: replyPort.sendPort,
      );
      if (!await events.moveNext() || events.current is! SendPort) {
        throw const TaskError('Hash worker failed to start', retryable: true);
      }
      final workerSend = events.current! as SendPort;
      var bytes = 0;
      await for (final chunk in content) {
        if (ctx.isCancelled) throw const TaskError('Cancelled');
        bytes += chunk.length;
        if (bytes > expectedSize) {
          throw const TaskError('File size changed', retryable: true);
        }
        final data = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
        workerSend.send(TransferableTypedData.fromList(<Uint8List>[data]));
        if (!await events.moveNext() || events.current != true) {
          throw const TaskError('Hash worker aborted', retryable: true);
        }
      }
      if (ctx.isCancelled) throw const TaskError('Cancelled');
      if (bytes != expectedSize) {
        throw const TaskError('Incomplete file content', retryable: true);
      }
      workerSend.send(null);
      if (!await events.moveNext() ||
          events.current is! ({String sha256, String md5})) {
        throw const TaskError('Hash worker failed', retryable: true);
      }
      return events.current! as ({String sha256, String md5});
    } finally {
      await events.cancel();
      replyPort.close();
      isolate?.kill(priority: Isolate.immediate);
    }
  }

  Database _conn() {
    if (_closed) throw const TaskError('Closed');
    return _db ??= openLibraryDatabase(dbPath);
  }

  @override
  Future<void> cancel(TaskRecord t) async {}

  @override
  Future<TaskState> reattach(TaskRecord t) async => TaskState.cancelled;

  void close() {
    _closed = true;
    _db?.close();
    _db = null;
  }
}

/// Pure-Dart streaming SHA-256 (FIPS 180-4) with zero external dependencies.
class Sha256Digest {
  static const List<int> _k = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  final Uint32List _h = Uint32List.fromList(<int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ]);
  final Uint8List _block = Uint8List(64);
  final Uint32List _w = Uint32List(64);
  int _blockLen = 0;
  int _totalBytes = 0;

  void add(List<int> data, [int start = 0, int? length]) {
    final len = length ?? (data.length - start);
    _totalBytes += len;
    var offset = start;
    var remaining = len;
    while (remaining > 0) {
      final take = math.min(64 - _blockLen, remaining);
      for (var i = 0; i < take; i++) {
        _block[_blockLen + i] = data[offset + i];
      }
      _blockLen += take;
      offset += take;
      remaining -= take;
      if (_blockLen == 64) {
        _processBlock(_block);
        _blockLen = 0;
      }
    }
  }

  String finishHex() {
    final totalBits = _totalBytes * 8;
    _block[_blockLen++] = 0x80;
    if (_blockLen > 56) {
      for (var i = _blockLen; i < 64; i++) {
        _block[i] = 0;
      }
      _processBlock(_block);
      _blockLen = 0;
    }
    for (var i = _blockLen; i < 56; i++) {
      _block[i] = 0;
    }
    final high = (totalBits >>> 32) & 0xFFFFFFFF;
    final low = totalBits & 0xFFFFFFFF;
    _block[56] = (high >> 24) & 0xFF;
    _block[57] = (high >> 16) & 0xFF;
    _block[58] = (high >> 8) & 0xFF;
    _block[59] = high & 0xFF;
    _block[60] = (low >> 24) & 0xFF;
    _block[61] = (low >> 16) & 0xFF;
    _block[62] = (low >> 8) & 0xFF;
    _block[63] = low & 0xFF;
    _processBlock(_block);

    final sb = StringBuffer();
    for (var i = 0; i < 8; i++) {
      sb.write(_h[i].toRadixString(16).padLeft(8, '0'));
    }
    return sb.toString();
  }

  static int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xFFFFFFFF;

  void _processBlock(Uint8List b) {
    for (var i = 0; i < 16; i++) {
      final j = i * 4;
      _w[i] = (b[j] << 24) | (b[j + 1] << 16) | (b[j + 2] << 8) | b[j + 3];
    }
    for (var i = 16; i < 64; i++) {
      final s0 =
          _rotr(_w[i - 15], 7) ^ _rotr(_w[i - 15], 18) ^ (_w[i - 15] >>> 3);
      final s1 =
          _rotr(_w[i - 2], 17) ^ _rotr(_w[i - 2], 19) ^ (_w[i - 2] >>> 10);
      _w[i] = (_w[i - 16] + s0 + _w[i - 7] + s1) & 0xFFFFFFFF;
    }
    var a = _h[0];
    var bb = _h[1];
    var c = _h[2];
    var d = _h[3];
    var e = _h[4];
    var f = _h[5];
    var g = _h[6];
    var h = _h[7];

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
      final temp1 = (h + s1 + ch + _k[i] + _w[i]) & 0xFFFFFFFF;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & bb) ^ (a & c) ^ (bb & c);
      final temp2 = (s0 + maj) & 0xFFFFFFFF;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xFFFFFFFF;
      d = c;
      c = bb;
      bb = a;
      a = (temp1 + temp2) & 0xFFFFFFFF;
    }

    _h[0] = (_h[0] + a) & 0xFFFFFFFF;
    _h[1] = (_h[1] + bb) & 0xFFFFFFFF;
    _h[2] = (_h[2] + c) & 0xFFFFFFFF;
    _h[3] = (_h[3] + d) & 0xFFFFFFFF;
    _h[4] = (_h[4] + e) & 0xFFFFFFFF;
    _h[5] = (_h[5] + f) & 0xFFFFFFFF;
    _h[6] = (_h[6] + g) & 0xFFFFFFFF;
    _h[7] = (_h[7] + h) & 0xFFFFFFFF;
  }
}

/// Pure-Dart streaming MD5 (RFC 1321) with zero external dependencies.
class Md5Digest {
  static const List<int> _s = <int>[
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
  ];
  static const List<int> _k = <int>[
    0xd76aa478,
    0xe8c7b756,
    0x242070db,
    0xc1bdceee,
    0xf57c0faf,
    0x4787c62a,
    0xa8304613,
    0xfd469501,
    0x698098d8,
    0x8b44f7af,
    0xffff5bb1,
    0x895cd7be,
    0x6b901122,
    0xfd987193,
    0xa679438e,
    0x49b40821,
    0xf61e2562,
    0xc040b340,
    0x265e5a51,
    0xe9b6c7aa,
    0xd62f105d,
    0x02441453,
    0xd8a1e681,
    0xe7d3fbc8,
    0x21e1cde6,
    0xc33707d6,
    0xf4d50d87,
    0x455a14ed,
    0xa9e3e905,
    0xfcefa3f8,
    0x676f02d9,
    0x8d2a4c8a,
    0xfffa3942,
    0x8771f681,
    0x6d9d6122,
    0xfde5380c,
    0xa4beea44,
    0x4bdecfa9,
    0xf6bb4b60,
    0xbebfbc70,
    0x289b7ec6,
    0xeaa127fa,
    0xd4ef3085,
    0x04881d05,
    0xd9d4d039,
    0xe6db99e5,
    0x1fa27cf8,
    0xc4ac5665,
    0xf4292244,
    0x432aff97,
    0xab9423a7,
    0xfc93a039,
    0x655b59c3,
    0x8f0ccc92,
    0xffeff47d,
    0x85845dd1,
    0x6fa87e4f,
    0xfe2ce6e0,
    0xa3014314,
    0x4e0811a1,
    0xf7537e82,
    0xbd3af235,
    0x2ad7d2bb,
    0xeb86d391,
  ];

  final Uint32List _h = Uint32List.fromList(<int>[
    0x67452301,
    0xefcdab89,
    0x98badcfe,
    0x10325476,
  ]);
  final Uint8List _block = Uint8List(64);
  final Uint32List _m = Uint32List(16);
  int _blockLen = 0;
  int _totalBytes = 0;

  void add(List<int> data, [int start = 0, int? length]) {
    final len = length ?? (data.length - start);
    _totalBytes += len;
    var offset = start;
    var remaining = len;
    while (remaining > 0) {
      final take = math.min(64 - _blockLen, remaining);
      for (var i = 0; i < take; i++) {
        _block[_blockLen + i] = data[offset + i];
      }
      _blockLen += take;
      offset += take;
      remaining -= take;
      if (_blockLen == 64) {
        _processBlock(_block);
        _blockLen = 0;
      }
    }
  }

  String finishHex() {
    final totalBits = _totalBytes * 8;
    _block[_blockLen++] = 0x80;
    if (_blockLen > 56) {
      for (var i = _blockLen; i < 64; i++) {
        _block[i] = 0;
      }
      _processBlock(_block);
      _blockLen = 0;
    }
    for (var i = _blockLen; i < 56; i++) {
      _block[i] = 0;
    }
    final low = totalBits & 0xFFFFFFFF;
    final high = (totalBits >>> 32) & 0xFFFFFFFF;
    for (var i = 0; i < 4; i++) {
      _block[56 + i] = (low >> (i * 8)) & 0xFF;
      _block[60 + i] = (high >> (i * 8)) & 0xFF;
    }
    _processBlock(_block);

    final sb = StringBuffer();
    for (var i = 0; i < 4; i++) {
      final v = _h[i];
      for (var j = 0; j < 4; j++) {
        sb.write(((v >> (j * 8)) & 0xFF).toRadixString(16).padLeft(2, '0'));
      }
    }
    return sb.toString();
  }

  static int _rotl(int x, int n) => ((x << n) | (x >>> (32 - n))) & 0xFFFFFFFF;

  void _processBlock(Uint8List b) {
    for (var i = 0; i < 16; i++) {
      final j = i * 4;
      _m[i] = b[j] | (b[j + 1] << 8) | (b[j + 2] << 16) | (b[j + 3] << 24);
    }
    var a = _h[0];
    var bb = _h[1];
    var c = _h[2];
    var d = _h[3];

    for (var i = 0; i < 64; i++) {
      int f, g;
      if (i < 16) {
        f = (bb & c) | ((~bb & 0xFFFFFFFF) & d);
        g = i;
      } else if (i < 32) {
        f = (d & bb) | ((~d & 0xFFFFFFFF) & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = bb ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (bb | (~d & 0xFFFFFFFF));
        g = (7 * i) % 16;
      }
      f = (f + a + _k[i] + _m[g]) & 0xFFFFFFFF;
      a = d;
      d = c;
      c = bb;
      bb = (bb + _rotl(f, _s[i])) & 0xFFFFFFFF;
    }

    _h[0] = (_h[0] + a) & 0xFFFFFFFF;
    _h[1] = (_h[1] + bb) & 0xFFFFFFFF;
    _h[2] = (_h[2] + c) & 0xFFFFFFFF;
    _h[3] = (_h[3] + d) & 0xFFFFFFFF;
  }
}

void _hashWorkerEntry(SendPort mainPort) {
  final port = ReceivePort();
  mainPort.send(port.sendPort);
  final sha = Sha256Digest();
  final md5 = Md5Digest();
  late final StreamSubscription<Object?> sub;
  sub = port.listen((msg) {
    if (msg == null) {
      unawaited(sub.cancel());
      port.close();
      mainPort.send((sha256: sha.finishHex(), md5: md5.finishHex()));
      return;
    }
    if (msg is TransferableTypedData) {
      final bytes = msg.materialize().asUint8List();
      sha.add(bytes);
      md5.add(bytes);
      mainPort.send(true);
    }
  });
}
