import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/tasks/task_models.dart';
import 'library_database.dart';
import 'drive_api_client.dart';
import 'smart_search_parser.dart';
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

  static final Uint8List _popcount16 = _buildPopcount16Table();

  static const Set<String> _archivePathTokens = <String>{
    'archive',
    'archives',
    'backup',
    'backups',
    'bak',
    'copy',
    'copies',
    'downloads',
    'dup',
    'dups',
    'duplicate',
    'duplicates',
    'inbox',
    'old',
    'temp',
    'tmp',
    'trash',
  };

  static const Map<String, String> _extensionAliases = <String, String>{
    'jpeg': 'jpg',
    'tiff': 'tif',
    'mpeg': 'mpg',
    'htm': 'html',
  };

  static const Set<String> _videoExtensions = <String>{
    'mp4',
    'mov',
    'mkv',
    'avi',
    'webm',
    'm4v',
    'mpg',
    'mpeg',
    'wmv',
    'flv',
    'ts',
    'm2ts',
    '3gp',
  };

  static const Set<String> _imageExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
    'heic',
    'heif',
    'gif',
    'bmp',
    'tif',
    'tiff',
    'raw',
    'dng',
    'cr2',
    'nef',
    'arw',
    'avif',
  };

  static const Set<String> _audioExtensions = <String>{
    'mp3',
    'aac',
    'm4a',
    'flac',
    'wav',
    'ogg',
    'opus',
    'wma',
    'aiff',
  };

  static const Map<String, String> _codecTokenMap = <String, String>{
    'x264': 'h264',
    'h264': 'h264',
    'avc': 'h264',
    'x265': 'h265',
    'h265': 'h265',
    'hevc': 'h265',
    'av1': 'av1',
    'vp9': 'vp9',
    'vp8': 'vp8',
    'prores': 'prores',
    'dnxhd': 'dnxhd',
    'dnxhr': 'dnxhr',
    'mjpeg': 'mjpeg',
    'aac': 'aac',
    'ac3': 'ac3',
    'eac3': 'eac3',
    'dts': 'dts',
    'flac': 'flac',
    'mp3': 'mp3',
    'opus': 'opus',
    'pcm': 'pcm',
    '4k': '2160p',
    'uhd': '2160p',
    '2160p': '2160p',
    '1440p': '1440p',
    'qhd': '1440p',
    '1080p': '1080p',
    'fhd': '1080p',
    '720p': '720p',
    'hd': '720p',
    '480p': '480p',
    '360p': '360p',
    'hdr': 'hdr',
    'sdr': 'sdr',
    'raw': 'raw',
  };

  static Uint8List _buildPopcount16Table() {
    final table = Uint8List(65536);
    for (var i = 1; i < 65536; i++) {
      table[i] = table[i >> 1] + (i & 1);
    }
    return table;
  }

  /// Hamming distance between two 64-bit perceptual hashes.
  static int hammingDistance(int a, int b) {
    final x = a ^ b;
    if (x == 0) return 0;
    return _popcount16[x & 0xFFFF] +
        _popcount16[(x >>> 16) & 0xFFFF] +
        _popcount16[(x >>> 32) & 0xFFFF] +
        _popcount16[(x >>> 48) & 0xFFFF];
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
               l.thumb_score, l.phash,
               COALESCE(l.rating, 0) AS rating, l.color_label
        FROM files f
        LEFT JOIN file_local l ON l.file_id = f.id
        WHERE COALESCE(f.trashed, 0) = 0
          AND COALESCE(f.mime_type, '') != 'application/vnd.google-apps.folder'
          AND (f.size > 0 OR l.phash IS NOT NULL)
          -- Only the user's own files: a copy someone shared, or one in a
          -- shared drive, is neither safe to keep nor theirs to trash.
          AND NOT (COALESCE(f.owned_by_me, 0) = 0
                   AND (COALESCE(f.shared, 0) = 1 OR COALESCE(f.drive_id, '') != ''))
      ''');

      final candidates = <_Candidate>[];
      final sizeBuckets = <int, List<_Candidate>>{};

      for (final r in rows) {
        final id = r['id'] as String;
        final size = (r['size'] as int?) ?? 0;
        final modTime = (r['modified_time'] as String?) ?? '';
        final file = driveFileFromRow(r);
        final lh = localHashes[id];
        final validLocal =
            lh != null &&
                size > 0 &&
                lh.size == size &&
                lh.modifiedTime == modTime &&
                (r['version'] == null || lh.version == r['version'].toString())
            ? lh
            : null;
        final candidate = _buildCandidate(
          file: file,
          tagCount: tagCounts[id] ?? 0,
          localHash: validLocal,
        );
        candidates.add(candidate);
        if (size > 0) {
          sizeBuckets.putIfAbsent(size, () => <_Candidate>[]).add(candidate);
        }
      }

      final assignedIds = <String>{};
      final groups = <DuplicateGroup>[];

      // Stage 2: Provider checksum & verified Stage 3 local hash match.
      _findConfirmedDuplicates(
        sizeBuckets: sizeBuckets,
        assignedIds: assignedIds,
        groups: groups,
      );

      // Stage 4a: Probable duplicates (same size + specs + compatible format + similar name).
      _findProbableDuplicates(
        sizeBuckets: sizeBuckets,
        assignedIds: assignedIds,
        groups: groups,
      );

      // Stage 4b: Visually similar (complete-linkage Hamming <= maxHammingDistance).
      if (includeVisuallySimilar && maxHammingDistance >= 0) {
        _findVisuallySimilarDuplicates(
          candidates: candidates,
          assignedIds: assignedIds,
          groups: groups,
          maxHammingDistance: maxHammingDistance,
        );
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

  static _Candidate _buildCandidate({
    required DriveFile file,
    required int tagCount,
    required _LocalHashRecord? localHash,
  }) {
    final remoteSha256 = _normHash(file.sha256);
    final remoteSha1 = _normHash(file.sha1);
    final remoteMd5 = _normHash(file.md5);

    var localSha256 = _normHash(localHash?.sha256);
    var localMd5 = _normHash(localHash?.md5);
    // A cached record describes one download, so a single contradiction with
    // the provider invalidates both of its digests: the other one came from
    // the same file and is no longer trustworthy either.
    final contradictingLocal =
        (remoteSha256 != null &&
            localSha256 != null &&
            remoteSha256 != localSha256) ||
        (remoteMd5 != null && localMd5 != null && remoteMd5 != localMd5);
    if (contradictingLocal) {
      localSha256 = null;
      localMd5 = null;
    }

    final parsedName = _parseNameInfo(file.name);
    final ext = _normalizedExtension(file.name);
    final category = _mediaCategory(file.mimeType, ext);
    final pathPenalty = _computePathPenalty(
      file.relPath,
      hadCopyMarker: parsedName.hadCopyMarker,
    );
    final metadataScore =
        (file.width > 0 && file.height > 0 ? 1 : 0) +
        (file.durationMs > 0 ? 1 : 0) +
        (file.thumbScore != null ? 1 : 0) +
        ((file.createdTime ?? '').trim().isNotEmpty ? 1 : 0);

    return _Candidate(
      file: file,
      tagCount: tagCount,
      sha256: remoteSha256,
      sha1: remoteSha1,
      md5: remoteMd5,
      localSha256: localSha256,
      localMd5: localMd5,
      effectiveSha256: remoteSha256 ?? localSha256,
      effectiveMd5: remoteMd5 ?? localMd5,
      normalizedName: parsedName.normalized,
      numericSignature: parsedName.numericSignature,
      codecSignature: parsedName.codecSignature,
      normalizedExt: ext,
      mediaCategory: category,
      resolutionPixels: file.width > 0 && file.height > 0
          ? file.width * file.height
          : 0,
      bitrate: file.durationMs > 0 ? file.size / file.durationMs : 0.0,
      pathPenalty: pathPenalty,
      metadataScore: metadataScore,
      createdSortKey: _dateSortKey(file.createdTime, file.modifiedTime),
    );
  }

  static String? _normHash(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim().toLowerCase();
    return trimmed.isEmpty ? null : trimmed;
  }

  static void _findConfirmedDuplicates({
    required Map<int, List<_Candidate>> sizeBuckets,
    required Set<String> assignedIds,
    required List<DuplicateGroup> groups,
  }) {
    for (final bucket in sizeBuckets.values) {
      if (bucket.length < 2) continue;

      final n = bucket.length;
      final uf = _UnionFind(n);

      void unionByHash(String? Function(_Candidate c) extractor) {
        final byHash = <String, List<int>>{};
        for (var i = 0; i < n; i++) {
          final h = extractor(bucket[i]);
          if (h == null) continue;
          byHash.putIfAbsent(h, () => <int>[]).add(i);
        }
        for (final indices in byHash.values) {
          if (indices.length < 2) continue;
          final first = indices.first;
          for (var k = 1; k < indices.length; k++) {
            uf.union(first, indices[k]);
          }
        }
      }

      unionByHash((c) => c.effectiveSha256);
      unionByHash((c) => c.sha1);
      unionByHash((c) => c.effectiveMd5);

      for (final component in uf.components()) {
        if (component.length < 2) continue;
        final rawMembers = <_Candidate>[
          for (final idx in component) bucket[idx],
        ];
        // Split any component with conflicting hashes (corrupt metadata/collisions).
        final cleanSubgroups = _splitConflictingHashSubgroups(rawMembers);
        for (final members in cleanSubgroups) {
          if (members.length < 2) continue;
          final matchMeta = _describeConfirmedMatch(members);
          // Two subgroups of one checksum must not share an id: the shell
          // keys its cards by it.
          final sortedIds = members.map((m) => m.file.id).toList()..sort();
          groups.add(
            _buildGroup(
              id: 'confirmed_${sortedIds.first}',
              confidence: DuplicateConfidence.confirmedIdentical,
              members: members,
              matchReason: matchMeta.reason,
              checksumVerified: true,
            ),
          );
          for (final m in members) {
            assignedIds.add(m.file.id);
          }
        }
      }
    }
  }

  static List<List<_Candidate>> _splitConflictingHashSubgroups(
    List<_Candidate> members,
  ) {
    if (_hasNoHashConflict(members)) return <List<_Candidate>>[members];

    // Partition into maximal conflict-free cliques starting from highest priority.
    final ordered = List<_Candidate>.of(members)..sort(_compareKeeperPriority);
    final subgroups = <List<_Candidate>>[];
    for (final c in ordered) {
      var placed = false;
      for (final sub in subgroups) {
        final compatible = sub.every(
          (other) =>
              !_haveConflictingHashes(c, other) && _shareAnyHash(c, other),
        );
        if (compatible) {
          sub.add(c);
          placed = true;
          break;
        }
      }
      if (!placed) {
        subgroups.add(<_Candidate>[c]);
      }
    }
    return subgroups;
  }

  static bool _shareAnyHash(_Candidate a, _Candidate b) {
    return (a.effectiveSha256 != null &&
            a.effectiveSha256 == b.effectiveSha256) ||
        (a.sha1 != null && a.sha1 == b.sha1) ||
        (a.effectiveMd5 != null && a.effectiveMd5 == b.effectiveMd5);
  }

  static ({String key, String reason}) _describeConfirmedMatch(
    List<_Candidate> members,
  ) {
    final sha256Counts = <String, int>{};
    final sha1Counts = <String, int>{};
    final md5Counts = <String, int>{};
    var usedLocalSha256 = false;
    var usedLocalMd5 = false;

    for (final m in members) {
      if (m.effectiveSha256 case final s?) {
        sha256Counts[s] = (sha256Counts[s] ?? 0) + 1;
        if (m.sha256 == null && m.localSha256 != null) usedLocalSha256 = true;
      }
      if (m.sha1 case final s?) {
        sha1Counts[s] = (sha1Counts[s] ?? 0) + 1;
      }
      if (m.effectiveMd5 case final s?) {
        md5Counts[s] = (md5Counts[s] ?? 0) + 1;
        if (m.md5 == null && m.localMd5 != null) usedLocalMd5 = true;
      }
    }

    for (final MapEntry(:key, :value) in sha256Counts.entries) {
      if (value >= 2) {
        return (
          key: key,
          reason: usedLocalSha256
              ? 'Verified local SHA-256 hash'
              : 'Matching SHA-256 checksum',
        );
      }
    }
    for (final MapEntry(:key, :value) in sha1Counts.entries) {
      if (value >= 2) {
        return (key: key, reason: 'Matching SHA-1 checksum');
      }
    }
    for (final MapEntry(:key, :value) in md5Counts.entries) {
      if (value >= 2) {
        return (
          key: key,
          reason: usedLocalMd5
              ? 'Verified local MD5 hash'
              : 'Matching MD5 checksum',
        );
      }
    }
    final ids = members.map((m) => m.file.id).toList()..sort();
    return (key: ids.first, reason: 'Matching checksum');
  }

  static void _findProbableDuplicates({
    required Map<int, List<_Candidate>> sizeBuckets,
    required Set<String> assignedIds,
    required List<DuplicateGroup> groups,
  }) {
    for (final bucket in sizeBuckets.values) {
      final pool = <_Candidate>[
        for (final c in bucket)
          if (!assignedIds.contains(c.file.id) && c.normalizedName.isNotEmpty)
            c,
      ];
      if (pool.length < 2) continue;

      final n = pool.length;
      final edges = <_WeightedEdge>[];

      // Group by normalized name first so exact matches take O(N) without Levenshtein.
      final byName = <String, List<int>>{};
      for (var i = 0; i < n; i++) {
        byName.putIfAbsent(pool[i].normalizedName, () => <int>[]).add(i);
      }

      for (final indices in byName.values) {
        if (indices.length < 2) continue;
        // Fully compatible identical-name buckets need no pair graph at all.
        if (_isFullyProbable(pool, indices)) {
          _addSpanningNameEdges(indices, edges);
          continue;
        }
        // Sub-bucket very large identical-name groups by extension/resolution to avoid O(N^2).
        if (indices.length > 64) {
          final sub = <String, List<int>>{};
          for (final idx in indices) {
            final c = pool[idx];
            final key = '${c.normalizedExt}|${c.file.width}x${c.file.height}';
            sub.putIfAbsent(key, () => <int>[]).add(idx);
          }
          for (final sIndices in sub.values) {
            _collectExactNameEdges(pool, sIndices, edges);
          }
          // Still check wildcard-ext/0x0 items against named sub-buckets if any exist.
          final wildcards = <int>[
            for (final idx in indices)
              if (pool[idx].normalizedExt.isEmpty ||
                  pool[idx].file.width == 0 ||
                  pool[idx].file.height == 0)
                idx,
          ];
          if (wildcards.length == indices.length) {
            // Every row is a wildcard, so the sub-bucket keys cannot pair them:
            // link the distinct sub-buckets against each other instead.
            _collectWildcardNameEdges(pool, sub.values, edges);
          } else if (wildcards.isNotEmpty) {
            for (final w in wildcards) {
              for (final other in indices) {
                if (w == other) continue;
                final a = w < other ? w : other;
                final b = w < other ? other : w;
                if (_areProbableMatch(pool[a], pool[b])) {
                  edges.add(_WeightedEdge(a, b, 0));
                }
              }
            }
          }
        } else {
          _collectExactNameEdges(pool, indices, edges);
        }
      }

      // Fuzzy name matching across distinct normalized names in the same size bucket.
      if (byName.length >= 2) {
        _collectFuzzyNameEdges(pool, byName, edges);
      }

      if (edges.isEmpty) continue;

      // Sort edges deterministically: exact names (dist 0) first, then highest similarity.
      edges.sort((a, b) {
        final dCmp = a.weight.compareTo(b.weight);
        if (dCmp != 0) return dCmp;
        final idA = pool[a.u].file.id;
        final idB = pool[b.u].file.id;
        final c1 = idA.compareTo(idB);
        if (c1 != 0) return c1;
        return pool[a.v].file.id.compareTo(pool[b.v].file.id);
      });

      final clusters = _completeLinkageCluster(
        nodeCount: n,
        edges: edges,
        canMerge: (clusterA, clusterB) {
          for (final x in clusterA) {
            for (final y in clusterB) {
              if (!_areProbableMatch(pool[x], pool[y])) return false;
            }
          }
          return true;
        },
      );

      for (final component in clusters) {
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
  }

  /// True when every pair of [indices] passes [_areProbableMatch], so the
  /// group links completely without comparing every pair.
  static bool _isFullyProbable(List<_Candidate> pool, List<int> indices) {
    if (!_hasNoHashConflict(indices.map((i) => pool[i]))) return false;

    String? category;
    String? ext;
    String? codec;
    var minDuration = 0;
    var maxDuration = 0;
    var width = 0;
    var height = 0;
    var dimsSeen = false;

    bool sameOrFirst(String? current, String? next) =>
        current == null || current == next;

    for (final idx in indices) {
      final c = pool[idx];
      if (c.normalizedName.isEmpty) return false;

      if (c.mediaCategory.isNotEmpty) {
        if (!sameOrFirst(category, c.mediaCategory)) return false;
        category = c.mediaCategory;
      }
      if (c.normalizedExt.isNotEmpty) {
        if (!sameOrFirst(ext, c.normalizedExt)) return false;
        ext = c.normalizedExt;
      }
      if (!sameOrFirst(codec, c.codecSignature)) return false;
      codec = c.codecSignature;

      final duration = c.file.durationMs;
      if (duration > 0) {
        if (minDuration == 0 || duration < minDuration) minDuration = duration;
        if (duration > maxDuration) maxDuration = duration;
      }
      final w = c.file.width;
      final h = c.file.height;
      if (w > 0 && h > 0) {
        if (dimsSeen && (w != width || h != height)) return false;
        width = w;
        height = h;
        dimsSeen = true;
      }
    }

    return minDuration == 0 || maxDuration - minDuration <= 1000;
  }

  /// Links a fully compatible group with a spanning chain: complete linkage
  /// merges it into one cluster from those links alone, without retaining
  /// O(k^2) edges.
  static void _addSpanningNameEdges(
    List<int> indices,
    List<_WeightedEdge> edges,
  ) {
    for (var i = 1; i < indices.length; i++) {
      edges.add(_WeightedEdge(indices[i - 1], indices[i], 0));
    }
  }

  static void _collectExactNameEdges(
    List<_Candidate> pool,
    List<int> indices,
    List<_WeightedEdge> edges,
  ) {
    for (var i = 0; i < indices.length; i++) {
      final a = indices[i];
      for (var j = i + 1; j < indices.length; j++) {
        final b = indices[j];
        if (_areProbableMatch(pool[a], pool[b])) {
          edges.add(_WeightedEdge(a, b, 0));
        }
      }
    }
  }

  /// Links identical-name rows whose wildcard metadata put them in different
  /// sub-buckets, each pair once.
  static void _collectWildcardNameEdges(
    List<_Candidate> pool,
    Iterable<List<int>> subBuckets,
    List<_WeightedEdge> edges,
  ) {
    final groups = subBuckets.toList(growable: false);
    for (var g = 0; g < groups.length; g++) {
      for (var h = g + 1; h < groups.length; h++) {
        for (final a in groups[g]) {
          for (final b in groups[h]) {
            if (!_areProbableMatch(pool[a], pool[b])) continue;
            edges.add(a < b ? _WeightedEdge(a, b, 0) : _WeightedEdge(b, a, 0));
          }
        }
      }
    }
  }

  static void _collectFuzzyNameEdges(
    List<_Candidate> pool,
    Map<String, List<int>> byName,
    List<_WeightedEdge> edges,
  ) {
    final nameEntries = byName.entries.toList()
      ..sort((a, b) => a.key.length.compareTo(b.key.length));

    // When a bucket has many distinct names of the exact same byte size,
    // use a character-bigram inverted index to avoid O(M^2) Levenshtein checks.
    final useBigramIndex = nameEntries.length > 64;
    final bigramIndex = useBigramIndex ? <int, List<int>>{} : null;
    if (bigramIndex != null) {
      for (var i = 0; i < nameEntries.length; i++) {
        final name = nameEntries[i].key;
        if (name.length < 2) continue;
        for (var k = 0; k < name.length - 1; k++) {
          final bg = (name.codeUnitAt(k) << 16) | name.codeUnitAt(k + 1);
          final list = bigramIndex.putIfAbsent(bg, () => <int>[]);
          if (list.isEmpty || list.last != i) list.add(i);
        }
      }
    }

    final seenCandidate = useBigramIndex ? Int32List(nameEntries.length) : null;
    if (seenCandidate != null) {
      seenCandidate.fillRange(0, seenCandidate.length, -1);
    }

    for (var i = 0; i < nameEntries.length; i++) {
      final nameA = nameEntries[i].key;
      final repA = pool[nameEntries[i].value.first];
      final maxPartnerLen = (nameA.length / 0.72).floor();

      void checkPartner(int j) {
        if (j <= i) return;
        final nameB = nameEntries[j].key;
        if (nameB.length > maxPartnerLen) return;
        final repB = pool[nameEntries[j].value.first];
        if (repA.numericSignature != repB.numericSignature) return;
        if (repA.codecSignature != repB.codecSignature) return;

        final maxLen = math.max(nameA.length, nameB.length);
        final maxAllowedDist = (maxLen * 0.28 + 1e-9).floor();
        if (_charBagLowerBound(nameA, nameB) > maxAllowedDist) return;

        final sim = _nameSimilarity(nameA, nameB);
        if (sim < 0.72) return;
        final weight = ((1.0 - sim) * 1000).round();
        for (final idxA in nameEntries[i].value) {
          for (final idxB in nameEntries[j].value) {
            if (_areProbableMatch(pool[idxA], pool[idxB])) {
              edges.add(
                idxA < idxB
                    ? _WeightedEdge(idxA, idxB, weight)
                    : _WeightedEdge(idxB, idxA, weight),
              );
            }
          }
        }
      }

      if (bigramIndex != null && nameA.length >= 2) {
        for (var k = 0; k < nameA.length - 1; k++) {
          final bg = (nameA.codeUnitAt(k) << 16) | nameA.codeUnitAt(k + 1);
          final bucket = bigramIndex[bg];
          if (bucket == null) continue;
          for (final j in bucket) {
            if (j <= i || seenCandidate![j] == i) continue;
            seenCandidate[j] = i;
            checkPartner(j);
          }
        }
      } else {
        for (var j = i + 1; j < nameEntries.length; j++) {
          if (nameEntries[j].key.length > maxPartnerLen) break;
          checkPartner(j);
        }
      }
    }
  }

  static int _charBagLowerBound(String a, String b) {
    final counts = <int, int>{};
    for (var i = 0; i < a.length; i++) {
      final c = a.codeUnitAt(i);
      counts[c] = (counts[c] ?? 0) + 1;
    }
    for (var i = 0; i < b.length; i++) {
      final c = b.codeUnitAt(i);
      counts[c] = (counts[c] ?? 0) - 1;
    }
    var pos = 0;
    var neg = 0;
    for (final v in counts.values) {
      if (v > 0) {
        pos += v;
      } else if (v < 0) {
        neg -= v;
      }
    }
    return math.max(pos, neg);
  }

  static void _findVisuallySimilarDuplicates({
    required List<_Candidate> candidates,
    required Set<String> assignedIds,
    required List<DuplicateGroup> groups,
    required int maxHammingDistance,
  }) {
    final visualPool = <_Candidate>[
      for (final c in candidates)
        if (!assignedIds.contains(c.file.id) &&
            c.file.size > 0 &&
            c.file.phash != null &&
            _isInformativePhash(c.file.phash!))
          c,
    ];
    if (visualPool.length < 2) return;

    // Deduplicate identical phashes first so thousands of identical-phash
    // files never cause O(N^2) cross-comparisons.
    final uniqueHashes = <int>[];
    final hashToIndex = <int, int>{};
    final hashBuckets = <List<int>>[];
    for (var i = 0; i < visualPool.length; i++) {
      final h = visualPool[i].file.phash!;
      var uIdx = hashToIndex[h];
      if (uIdx == null) {
        uIdx = uniqueHashes.length;
        uniqueHashes.add(h);
        hashToIndex[h] = uIdx;
        hashBuckets.add(<int>[i]);
      } else {
        hashBuckets[uIdx].add(i);
      }
    }

    final uf = _UnionFind(visualPool.length);
    final crossHashEdges = <({int uHash, int vHash, int dist})>[];

    // Connect identical-phash files that are visually compatible.
    for (final bucket in hashBuckets) {
      if (bucket.length < 2) continue;
      for (var i = 0; i < bucket.length; i++) {
        for (var j = i + 1; j < bucket.length; j++) {
          if (_areVisuallyCompatible(
            visualPool[bucket[i]],
            visualPool[bucket[j]],
          )) {
            uf.union(bucket[i], bucket[j]);
          }
        }
      }
    }

    if (maxHammingDistance > 0 && uniqueHashes.length >= 2) {
      _findCloseHashPairs(
        uniqueHashes: uniqueHashes,
        maxHammingDistance: maxHammingDistance,
        onPair: (u, v, dist) {
          crossHashEdges.add((uHash: u, vHash: v, dist: dist));
          for (final idxA in hashBuckets[u]) {
            for (final idxB in hashBuckets[v]) {
              if (_areVisuallyCompatible(visualPool[idxA], visualPool[idxB])) {
                uf.union(idxA, idxB);
              }
            }
          }
        },
      );
    }

    // Index pairwise distances for fast lookup during component clustering.
    final pairDistances = <int, int>{};
    for (final e in crossHashEdges) {
      final key = e.uHash < e.vHash
          ? (e.uHash << 30) | e.vHash
          : (e.vHash << 30) | e.uHash;
      pairDistances[key] = e.dist;
    }

    for (final component in uf.components()) {
      if (component.length < 2) continue;

      if (component.length == 2) {
        final a = visualPool[component[0]];
        final b = visualPool[component[1]];
        final dist = hammingDistance(a.file.phash!, b.file.phash!);
        if (dist <= maxHammingDistance && _areVisuallyCompatible(a, b)) {
          final members = <_Candidate>[a, b];
          final sortedIds = members.map((m) => m.file.id).toList()..sort();
          groups.add(
            _buildGroup(
              id: 'visual_${sortedIds.first}',
              confidence: DuplicateConfidence.visuallySimilar,
              members: members,
              matchReason: 'Visually similar (Hamming distance $dist)',
              hammingDistance: dist,
            ),
          );
        }
        continue;
      }

      // Break any transitive chains (T-10) via complete-linkage clustering:
      // every pair inside a resulting group must be compatible and <= maxHammingDistance.
      final clusters = _clusterVisualComponent(
        component: component,
        visualPool: visualPool,
        hashToIndex: hashToIndex,
        pairDistances: pairDistances,
        maxHammingDistance: maxHammingDistance,
      );

      for (final cluster in clusters) {
        if (cluster.length < 2) continue;
        final members = <_Candidate>[
          for (final idx in cluster) visualPool[idx],
        ];
        final stats = _visualGroupDistanceStats(members);
        final sortedIds = members.map((m) => m.file.id).toList()..sort();
        final reason = stats.minDist == stats.maxDist
            ? 'Visually similar (Hamming distance ${stats.minDist})'
            : 'Visually similar (Hamming distance ${stats.minDist}–${stats.maxDist})';
        groups.add(
          _buildGroup(
            id: 'visual_${sortedIds.first}',
            confidence: DuplicateConfidence.visuallySimilar,
            members: members,
            matchReason: reason,
            hammingDistance: stats.minDist,
          ),
        );
      }
    }
  }

  /// A near-uniform frame (dark, white) hashes to almost all 0 or 1 bits
  /// and would chain unrelated videos together.
  static bool _isInformativePhash(int h) {
    final ones = hammingDistance(h, 0);
    return ones > 2 && ones < 62;
  }

  static void _findCloseHashPairs({
    required List<int> uniqueHashes,
    required int maxHammingDistance,
    required void Function(int u, int v, int dist) onPair,
  }) {
    final uCount = uniqueHashes.length;
    if (uCount <= 128) {
      for (var i = 0; i < uCount; i++) {
        final h1 = uniqueHashes[i];
        for (var j = i + 1; j < uCount; j++) {
          final d = hammingDistance(h1, uniqueHashes[j]);
          if (d <= maxHammingDistance) {
            onPair(i, j, d);
          }
        }
      }
      return;
    }

    if (maxHammingDistance <= 14) {
      _findCloseHashPairsMih(
        uniqueHashes: uniqueHashes,
        maxHammingDistance: maxHammingDistance,
        onPair: onPair,
      );
      return;
    }

    // Fallback for wider thresholds (> 14): iterative BK-tree avoids O(N^2).
    _findCloseHashPairsBkTree(
      uniqueHashes: uniqueHashes,
      rawMaxHammingDistance: maxHammingDistance,
      onPair: onPair,
    );
  }

  /// Multi-Index Hashing (Norouzi et al.) using flat CSR arrays.
  ///
  /// Uses 4 x 16-bit bands for [maxHammingDistance] <= 11 and 5 x 13/12-bit
  /// bands for 12..14, guaranteeing 100% recall with O(1) bucket probes and
  /// zero per-pair Set allocations.
  static void _findCloseHashPairsMih({
    required List<int> uniqueHashes,
    required int maxHammingDistance,
    required void Function(int u, int v, int dist) onPair,
  }) {
    final uCount = uniqueHashes.length;
    // Choose band widths and per-band error radii m_b so sum(m_b + 1) > d.
    final List<int> widths;
    final List<int> shifts;
    final List<int> bandRadii;
    if (maxHammingDistance <= 11) {
      widths = const <int>[16, 16, 16, 16];
      shifts = const <int>[0, 16, 32, 48];
      bandRadii = switch (maxHammingDistance) {
        <= 3 => const <int>[0, 0, 0, 0],
        4 => const <int>[1, 0, 0, 0],
        5 => const <int>[1, 1, 0, 0],
        6 => const <int>[1, 1, 1, 0],
        7 => const <int>[1, 1, 1, 1],
        8 => const <int>[2, 1, 1, 1],
        9 => const <int>[2, 2, 1, 1],
        10 => const <int>[2, 2, 2, 1],
        _ => const <int>[2, 2, 2, 2],
      };
    } else {
      widths = const <int>[13, 13, 13, 13, 12];
      shifts = const <int>[0, 13, 26, 39, 52];
      bandRadii = switch (maxHammingDistance) {
        12 => const <int>[2, 2, 2, 1, 1],
        13 => const <int>[2, 2, 2, 2, 1],
        _ => const <int>[2, 2, 2, 2, 2],
      };
    }

    final bandCount = widths.length;
    final masks = <int>[for (final w in widths) (1 << w) - 1];
    final heads = List<Int32List>.generate(
      bandCount,
      (b) => Int32List(1 << widths[b])..fillRange(0, 1 << widths[b], -1),
    );
    final nexts = List<Int32List>.generate(
      bandCount,
      (_) => Int32List(uCount)..fillRange(0, uCount, -1),
    );
    final seenEpoch = Int32List(uCount)..fillRange(0, uCount, -1);

    for (var i = 0; i < uCount; i++) {
      final h = uniqueHashes[i];
      for (var b = 0; b < bandCount; b++) {
        final width = widths[b];
        final chunk = (h >>> shifts[b]) & masks[b];
        final radius = bandRadii[b];
        final headTable = heads[b];
        final nextTable = nexts[b];

        void scanBucket(int probeChunk) {
          var j = headTable[probeChunk];
          while (j != -1) {
            if (seenEpoch[j] != i) {
              seenEpoch[j] = i;
              final d = hammingDistance(h, uniqueHashes[j]);
              if (d <= maxHammingDistance) {
                onPair(j, i, d);
              }
            }
            j = nextTable[j];
          }
        }

        scanBucket(chunk);
        if (radius >= 1) {
          for (var k = 0; k < width; k++) {
            scanBucket(chunk ^ (1 << k));
          }
        }
        if (radius >= 2) {
          for (var k1 = 0; k1 < width; k1++) {
            final c1 = chunk ^ (1 << k1);
            for (var k2 = k1 + 1; k2 < width; k2++) {
              scanBucket(c1 ^ (1 << k2));
            }
          }
        }
      }

      // Insert i into all band tables after querying 0..i-1.
      for (var b = 0; b < bandCount; b++) {
        final chunk = (h >>> shifts[b]) & masks[b];
        nexts[b][i] = heads[b][chunk];
        heads[b][chunk] = i;
      }
    }
  }

  static void _findCloseHashPairsBkTree({
    required List<int> uniqueHashes,
    required int rawMaxHammingDistance,
    required void Function(int u, int v, int dist) onPair,
  }) {
    // 64 bits is every possible distance; a bigger threshold would make
    // `d + maxHammingDistance` overflow negative and prune every branch.
    final maxHammingDistance = rawMaxHammingDistance.clamp(0, 64);
    final nodes = <_BkNode>[_BkNode(hash: uniqueHashes[0], index: 0)];
    final stack = <int>[];

    for (var i = 1; i < uniqueHashes.length; i++) {
      final h = uniqueHashes[i];
      stack
        ..clear()
        ..add(0);
      while (stack.isNotEmpty) {
        final node = nodes[stack.removeLast()];
        final d = hammingDistance(h, node.hash);
        if (d <= maxHammingDistance) {
          onPair(node.index, i, d);
        }
        final lo = d - maxHammingDistance;
        final hi = d + maxHammingDistance;
        for (final MapEntry(:key, :value) in node.children.entries) {
          if (key >= lo && key <= hi) {
            stack.add(value);
          }
        }
      }

      var cur = 0;
      while (true) {
        final d = hammingDistance(h, nodes[cur].hash);
        final next = nodes[cur].children[d];
        if (next == null) {
          nodes[cur].children[d] = nodes.length;
          nodes.add(_BkNode(hash: h, index: i));
          break;
        }
        cur = next;
      }
    }
  }

  static List<List<int>> _clusterVisualComponent({
    required List<int> component,
    required List<_Candidate> visualPool,
    required Map<int, int> hashToIndex,
    required Map<int, int> pairDistances,
    required int maxHammingDistance,
  }) {
    final k = component.length;
    // A component whose files all share one informative hash has zero-distance
    // edges only. When category and duration bounds already prove full
    // compatibility, the whole component is one group and needs no edge graph.
    if (_singleHashMerges(component, visualPool)) {
      return <List<int>>[component];
    }

    final edges = <_WeightedEdge>[];
    for (var a = 0; a < k; a++) {
      final idxA = component[a];
      final candA = visualPool[idxA];
      final uHash = hashToIndex[candA.file.phash!]!;
      for (var b = a + 1; b < k; b++) {
        final idxB = component[b];
        final candB = visualPool[idxB];
        if (!_areVisuallyCompatible(candA, candB)) continue;
        final vHash = hashToIndex[candB.file.phash!]!;
        final int dist;
        if (uHash == vHash) {
          dist = 0;
        } else {
          final key = uHash < vHash
              ? (uHash << 30) | vHash
              : (vHash << 30) | uHash;
          final cached = pairDistances[key];
          if (cached == null) continue;
          dist = cached;
        }
        if (dist <= maxHammingDistance) {
          edges.add(_WeightedEdge(a, b, dist));
        }
      }
    }

    if (edges.isEmpty) return const <List<int>>[];

    edges.sort((a, b) {
      final dCmp = a.weight.compareTo(b.weight);
      if (dCmp != 0) return dCmp;
      final idCmp = visualPool[component[a.u]].file.id.compareTo(
        visualPool[component[b.u]].file.id,
      );
      if (idCmp != 0) return idCmp;
      return visualPool[component[a.v]].file.id.compareTo(
        visualPool[component[b.v]].file.id,
      );
    });

    // Track distinct phashes + duration bounds per cluster for fast O(1)/O(U^2) merge checks.
    final clusterHashes = List<Set<int>>.generate(
      k,
      (i) => <int>{visualPool[component[i]].file.phash!},
    );
    final clusterMinDur = List<int>.generate(
      k,
      (i) => visualPool[component[i]].file.durationMs,
    );
    final clusterMaxDur = List<int>.generate(
      k,
      (i) => visualPool[component[i]].file.durationMs,
    );
    final clusterCat = List<String>.generate(
      k,
      (i) => visualPool[component[i]].mediaCategory,
    );

    final localClusters = _completeLinkageCluster(
      nodeCount: k,
      edges: edges,
      canMergeIds: (cidA, cidB) {
        final catA = clusterCat[cidA];
        final catB = clusterCat[cidB];
        if (catA.isNotEmpty && catB.isNotEmpty && catA != catB) {
          return false;
        }
        final minA = clusterMinDur[cidA];
        final minB = clusterMinDur[cidB];
        if (minA > 0 && minB > 0) {
          final mergedMin = math.min(minA, minB);
          final mergedMax = math.max(clusterMaxDur[cidA], clusterMaxDur[cidB]);
          if (!_compatibleDurations(mergedMin, mergedMax)) return false;
        }
        for (final ha in clusterHashes[cidA]) {
          for (final hb in clusterHashes[cidB]) {
            if (hammingDistance(ha, hb) > maxHammingDistance) {
              return false;
            }
          }
        }
        return true;
      },
      onMerged: (keepCid, dropCid) {
        clusterHashes[keepCid].addAll(clusterHashes[dropCid]);
        if (clusterCat[keepCid].isEmpty) {
          clusterCat[keepCid] = clusterCat[dropCid];
        }
        final minB = clusterMinDur[dropCid];
        if (minB > 0) {
          clusterMinDur[keepCid] = clusterMinDur[keepCid] > 0
              ? math.min(clusterMinDur[keepCid], minB)
              : minB;
          clusterMaxDur[keepCid] = math.max(
            clusterMaxDur[keepCid],
            clusterMaxDur[dropCid],
          );
        }
      },
    );

    return <List<int>>[
      for (final cluster in localClusters)
        <int>[for (final localIdx in cluster) component[localIdx]],
    ];
  }

  /// True when every candidate in [component] shares one phash and their
  /// categories and durations satisfy the merge guards for every pair.
  static bool _singleHashMerges(
    List<int> component,
    List<_Candidate> visualPool,
  ) {
    final hash = visualPool[component.first].file.phash;
    if (hash == null) return false;
    var category = '';
    var minDuration = 0;
    var maxDuration = 0;
    for (final idx in component) {
      final c = visualPool[idx];
      if (c.file.phash != hash) return false;
      if (c.mediaCategory.isNotEmpty) {
        if (category.isEmpty) {
          category = c.mediaCategory;
        } else if (category != c.mediaCategory) {
          return false;
        }
      }
      final duration = c.file.durationMs;
      if (duration > 0) {
        if (minDuration == 0 || duration < minDuration) minDuration = duration;
        if (duration > maxDuration) maxDuration = duration;
      }
    }
    return minDuration == 0 || _compatibleDurations(minDuration, maxDuration);
  }

  static ({int minDist, int maxDist}) _visualGroupDistanceStats(
    List<_Candidate> members,
  ) {
    final distinct = <int>[];
    final seen = <int>{};
    var hasIdenticalPhashPair = false;
    for (final m in members) {
      final h = m.file.phash!;
      if (!seen.add(h)) {
        hasIdenticalPhashPair = true;
      } else {
        distinct.add(h);
      }
    }
    if (distinct.length <= 1) {
      return (minDist: 0, maxDist: 0);
    }
    var minDist = hasIdenticalPhashPair ? 0 : 64;
    var maxDist = 0;
    for (var i = 0; i < distinct.length; i++) {
      for (var j = i + 1; j < distinct.length; j++) {
        final d = hammingDistance(distinct[i], distinct[j]);
        if (d < minDist) minDist = d;
        if (d > maxDist) maxDist = d;
      }
    }
    return (minDist: minDist, maxDist: maxDist);
  }

  static List<List<int>> _completeLinkageCluster({
    required int nodeCount,
    required List<_WeightedEdge> edges,
    bool Function(List<int> clusterA, List<int> clusterB)? canMerge,
    bool Function(int cidA, int cidB)? canMergeIds,
    void Function(int keepCid, int dropCid)? onMerged,
  }) {
    final clusterOf = List<int>.generate(nodeCount, (i) => i);
    final members = List<List<int>>.generate(nodeCount, (i) => <int>[i]);

    for (final edge in edges) {
      final ca = clusterOf[edge.u];
      final cb = clusterOf[edge.v];
      if (ca == cb) continue;

      final listA = members[ca];
      final listB = members[cb];
      if (canMergeIds != null && !canMergeIds(ca, cb)) continue;
      if (canMerge != null && !canMerge(listA, listB)) continue;

      // Merge smaller cluster into larger cluster for amortized O(N log N) updates.
      final (keep, drop) = listA.length >= listB.length ? (ca, cb) : (cb, ca);
      final dropList = members[drop];
      members[keep].addAll(dropList);
      for (final idx in dropList) {
        clusterOf[idx] = keep;
      }
      members[drop] = const <int>[];
      onMerged?.call(keep, drop);
    }

    return <List<int>>[
      for (final m in members)
        if (m.length >= 2) m,
    ];
  }

  static bool _areVisuallyCompatible(_Candidate a, _Candidate b) {
    if (a.mediaCategory.isNotEmpty &&
        b.mediaCategory.isNotEmpty &&
        a.mediaCategory != b.mediaCategory) {
      return false;
    }
    final da = a.file.durationMs;
    final db = b.file.durationMs;
    if (da > 0 && db > 0 && !_compatibleDurations(da, db)) {
      return false;
    }
    return true;
  }

  static bool _compatibleDurations(int da, int db) {
    final minD = math.min(da, db);
    final maxD = math.max(da, db);
    return maxD <= minD * 2 + 5000;
  }

  static bool _areProbableMatch(_Candidate a, _Candidate b) {
    if (_haveConflictingHashes(a, b)) return false;

    final fa = a.file;
    final fb = b.file;
    if (a.mediaCategory.isNotEmpty &&
        b.mediaCategory.isNotEmpty &&
        a.mediaCategory != b.mediaCategory) {
      return false;
    }
    if (a.normalizedExt.isNotEmpty &&
        b.normalizedExt.isNotEmpty &&
        a.normalizedExt != b.normalizedExt) {
      return false;
    }
    if (a.codecSignature != b.codecSignature) return false;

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
    if (a.numericSignature != b.numericSignature) return false;
    return _nameSimilarity(a.normalizedName, b.normalizedName) >= 0.72;
  }

  /// True when no two of [members] carry different values for the same
  /// checksum: one pass, remembering the first non-null value per field.
  static bool _hasNoHashConflict(Iterable<_Candidate> members) {
    String? sha256;
    String? sha1;
    String? md5;
    String? localSha256;
    String? localMd5;

    // Only two different non-null values contradict each other; a null field
    // carries no evidence either way.
    bool first(String? current, String? next) =>
        current == null || next == null || current == next;

    for (final c in members) {
      if (!first(sha256, c.effectiveSha256)) return false;
      sha256 = c.effectiveSha256;
      if (!first(sha1, c.sha1)) return false;
      sha1 = c.sha1;
      if (!first(md5, c.effectiveMd5)) return false;
      md5 = c.effectiveMd5;
      if (!first(localSha256, c.localSha256)) return false;
      localSha256 = c.localSha256;
      if (!first(localMd5, c.localMd5)) return false;
      localMd5 = c.localMd5;
    }
    return true;
  }

  static bool _haveConflictingHashes(_Candidate a, _Candidate b) {
    bool differs(String? x, String? y) => x != null && y != null && x != y;

    return differs(a.effectiveSha256, b.effectiveSha256) ||
        differs(a.sha1, b.sha1) ||
        differs(a.effectiveMd5, b.effectiveMd5) ||
        differs(a.localSha256, b.localSha256) ||
        differs(a.localMd5, b.localMd5);
  }

  static DuplicateGroup _buildGroup({
    required String id,
    required DuplicateConfidence confidence,
    required List<_Candidate> members,
    required String matchReason,
    bool checksumVerified = false,
    int? hammingDistance,
  }) {
    final compareQuality = confidence == DuplicateConfidence.visuallySimilar;
    final useBitrate =
        compareQuality && members.every((m) => m.file.durationMs > 0);
    final sorted = List<_Candidate>.of(members)
      ..sort(
        (a, b) => _compareKeeperPriority(
          a,
          b,
          compareQuality: compareQuality,
          useBitrate: useBitrate,
        ),
      );
    final keeper = sorted.first;
    final runnerUp = sorted[1];
    final keeperReason = _explainKeeper(
      keeper,
      runnerUp,
      compareQuality: compareQuality,
      useBitrate: useBitrate,
    );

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

  /// Strict weak ordering over per-candidate scalar properties:
  /// shared > starred > rating > tagged > colorLabel > (visuallySimilar:
  /// resolution > bitrate/size) > watched > oldest > inMyDrive > cleaner path >
  /// metadata completeness > id.
  static int _compareKeeperPriority(
    _Candidate a,
    _Candidate b, {
    bool compareQuality = false,
    bool useBitrate = false,
  }) {
    if (a.file.shared != b.file.shared) return a.file.shared ? -1 : 1;
    if (a.file.starred != b.file.starred) return a.file.starred ? -1 : 1;
    if (a.file.rating != b.file.rating) {
      return b.file.rating.compareTo(a.file.rating);
    }
    final aTagged = a.tagCount > 0;
    final bTagged = b.tagCount > 0;
    if (aTagged != bTagged) return aTagged ? -1 : 1;
    if (a.tagCount != b.tagCount) return b.tagCount.compareTo(a.tagCount);
    final aColor = (a.file.colorLabel ?? '').trim().isNotEmpty;
    final bColor = (b.file.colorLabel ?? '').trim().isNotEmpty;
    if (aColor != bColor) return aColor ? -1 : 1;

    if (compareQuality) {
      if (a.resolutionPixels != b.resolutionPixels) {
        return b.resolutionPixels.compareTo(a.resolutionPixels);
      }
      if (useBitrate) {
        final rateCmp = b.bitrate.compareTo(a.bitrate);
        if (rateCmp != 0) return rateCmp;
      } else if (a.file.size != b.file.size) {
        return b.file.size.compareTo(a.file.size);
      }
    }

    final aWatched = a.file.lastOpened > 0;
    final bWatched = b.file.lastOpened > 0;
    if (aWatched != bWatched) return aWatched ? -1 : 1;
    if (aWatched && a.file.lastOpened != b.file.lastOpened) {
      return b.file.lastOpened.compareTo(a.file.lastOpened);
    }

    final dateCmp = a.createdSortKey.compareTo(b.createdSortKey);
    if (dateCmp != 0) return dateCmp;
    if (a.file.inMyDrive != b.file.inMyDrive) {
      return a.file.inMyDrive ? -1 : 1;
    }
    if (a.pathPenalty != b.pathPenalty) {
      return a.pathPenalty.compareTo(b.pathPenalty);
    }
    if (a.metadataScore != b.metadataScore) {
      return b.metadataScore.compareTo(a.metadataScore);
    }
    return a.file.id.compareTo(b.file.id);
  }

  static String _explainKeeper(
    _Candidate keeper,
    _Candidate runnerUp, {
    bool compareQuality = false,
    bool useBitrate = false,
  }) {
    if (keeper.file.shared && !runnerUp.file.shared) {
      return 'Shared with others';
    }
    if (keeper.file.starred && !runnerUp.file.starred) {
      return 'Starred favorite';
    }
    if (keeper.file.rating > runnerUp.file.rating) {
      return 'Rated ${keeper.file.rating}/5';
    }
    if (keeper.tagCount > 0 && runnerUp.tagCount == 0) {
      return 'Tagged (${keeper.tagCount})';
    }
    if (keeper.tagCount > runnerUp.tagCount) {
      return 'Most tagged (${keeper.tagCount})';
    }
    if ((keeper.file.colorLabel ?? '').trim().isNotEmpty &&
        (runnerUp.file.colorLabel ?? '').trim().isEmpty) {
      return 'Color labeled';
    }
    if (compareQuality) {
      if (keeper.resolutionPixels > runnerUp.resolutionPixels) {
        final label = keeper.file.resolutionLabel;
        return label.isNotEmpty
            ? 'Higher resolution ($label)'
            : 'Higher resolution';
      }
      if (useBitrate && keeper.bitrate > runnerUp.bitrate) {
        return 'Higher bitrate';
      }
      if (!useBitrate && keeper.file.size > runnerUp.file.size) {
        return 'Larger file size';
      }
    }
    if (keeper.file.lastOpened > runnerUp.file.lastOpened) {
      return 'Recently watched';
    }
    if (keeper.createdSortKey.compareTo(runnerUp.createdSortKey) < 0) {
      return 'Oldest copy';
    }
    if (keeper.file.inMyDrive && !runnerUp.file.inMyDrive) {
      return 'In My Drive';
    }
    if (keeper.pathPenalty < runnerUp.pathPenalty) {
      return 'Cleaner file path';
    }
    if (keeper.metadataScore > runnerUp.metadataScore) {
      return 'More complete metadata';
    }
    return 'Primary copy';
  }

  static String _dateSortKey(String? createdTime, String modifiedTime) {
    final c = (createdTime ?? '').trim();
    if (c.isNotEmpty) return c;
    final m = modifiedTime.trim();
    return m.isNotEmpty ? m : '9999-99-99T99:99:99Z';
  }

  static String _normalizedExtension(String rawName) {
    final base = p.posix.basename(rawName.trim().toLowerCase());
    final dotExt = p.posix.extension(base);
    if (dotExt.length <= 1) return '';
    final ext = dotExt.substring(1);
    return _extensionAliases[ext] ?? ext;
  }

  static String _mediaCategory(String mimeType, String ext) {
    final m = mimeType.trim().toLowerCase();
    if (m.startsWith('video/')) return 'video';
    if (m.startsWith('image/')) return 'image';
    if (m.startsWith('audio/')) return 'audio';
    if (m == 'application/pdf') return 'pdf';
    if (_videoExtensions.contains(ext)) return 'video';
    if (_imageExtensions.contains(ext)) return 'image';
    if (_audioExtensions.contains(ext)) return 'audio';
    if (ext == 'pdf') return 'pdf';
    return '';
  }

  static int _computePathPenalty(
    String relPath, {
    required bool hadCopyMarker,
  }) {
    var penalty = hadCopyMarker ? 5 : 0;
    final trimmed = relPath.trim();
    if (trimmed.isEmpty) return penalty;
    final segments = trimmed.split('/').where((s) => s.isNotEmpty).toList();
    // Deeper nesting adds a light penalty (+1 per parent folder).
    if (segments.length > 1) {
      penalty += segments.length - 1;
      for (var i = 0; i < segments.length - 1; i++) {
        final seg = segments[i].toLowerCase();
        if (_archivePathTokens.contains(seg)) {
          penalty += 10;
        }
      }
    }
    return penalty;
  }

  static ({
    String normalized,
    String numericSignature,
    String codecSignature,
    bool hadCopyMarker,
  })
  _parseNameInfo(String raw) {
    var s = raw.trim().toLowerCase();
    final dotExt = p.posix.extension(s);
    if (dotExt.isNotEmpty) {
      s = s.substring(0, s.length - dotExt.length);
    }
    final beforeCopyStrip = s;
    s = s.replaceFirst(RegExp(r'^copy(?:\s+\(\d+\))?\s+of\s+'), '');
    // Strip repeated trailing copy markers like "Clip - Copy (2)" or "Clip (1) (2)".
    while (true) {
      final next = s
          .replaceAll(RegExp(r'\s*\((?:copy|\d+)\)\s*$'), '')
          .replaceAll(RegExp(r'[\s_-]+copy(?:\s+\d+)?$'), '');
      if (next == s) break;
      s = next;
    }
    final hadCopyMarker = s != beforeCopyStrip;

    s = s.replaceAll(RegExp(r'[_\-.]+'), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();

    final numbers = <String>[];
    final codecs = <String>{};
    for (final token in s.split(' ')) {
      if (_codecTokenMap[token] case final canonical?) {
        codecs.add(canonical);
        // `x265` and `h264` name a codec, not a take: counting their digits
        // would block a real match against an `HEVC` copy.
        continue;
      }
      for (final m in RegExp(r'\d+').allMatches(token)) {
        numbers.add(m.group(0)!);
      }
    }
    final sortedCodecs = codecs.toList()..sort();

    return (
      normalized: s,
      numericSignature: numbers.join('|'),
      codecSignature: sortedCodecs.join('|'),
      hadCopyMarker: hadCopyMarker,
    );
  }

  static double _nameSimilarity(String a, String b) {
    if (a == b) return 1.0;
    final maxLen = math.max(a.length, b.length);
    if (maxLen == 0) return 1.0;
    final dist = SmartSearchParser.levenshtein(a, b);
    return 1.0 - (dist / maxLen);
  }
}

class _WeightedEdge {
  const _WeightedEdge(this.u, this.v, this.weight);

  final int u;
  final int v;
  final int weight;
}

class _BkNode {
  _BkNode({required this.hash, required this.index});

  final int hash;
  final int index;
  final Map<int, int> children = <int, int>{};
}

class _Candidate {
  const _Candidate({
    required this.file,
    required this.tagCount,
    required this.sha256,
    required this.sha1,
    required this.md5,
    required this.localSha256,
    required this.localMd5,
    required this.effectiveSha256,
    required this.effectiveMd5,
    required this.normalizedName,
    required this.numericSignature,
    required this.codecSignature,
    required this.normalizedExt,
    required this.mediaCategory,
    required this.resolutionPixels,
    required this.bitrate,
    required this.pathPenalty,
    required this.metadataScore,
    required this.createdSortKey,
  });

  final DriveFile file;
  final int tagCount;
  final String? sha256;
  final String? sha1;
  final String? md5;
  final String? localSha256;
  final String? localMd5;
  final String? effectiveSha256;
  final String? effectiveMd5;
  final String normalizedName;
  final String numericSignature;
  final String codecSignature;
  final String normalizedExt;
  final String mediaCategory;
  final int resolutionPixels;
  final double bitrate;
  final int pathPenalty;
  final int metadataScore;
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
      if (decoded is! Map<Object?, Object?>) return null;
      final size = switch (decoded['size']) {
        final num n => n.toInt(),
        _ => null,
      };
      final modTime = switch (decoded['modifiedTime']) {
        final String s => s,
        _ => null,
      };
      final sha256 = switch (decoded['sha256']) {
        final String s => s.trim(),
        _ => '',
      };
      final md5 = switch (decoded['md5']) {
        final String s => s.trim(),
        _ => '',
      };
      if (size == null || modTime == null || (sha256.isEmpty && md5.isEmpty)) {
        return null;
      }
      final version = switch (decoded['version']) {
        final String s => s,
        final num n => n.toString(),
        _ => null,
      };
      return _LocalHashRecord(
        size: size,
        modifiedTime: modTime,
        sha256: sha256,
        md5: md5,
        version: version,
      );
    } on FormatException catch (e) {
      AppLogger.instance.warn(
        'DuplicateFinder',
        'Ignoring malformed local hash record',
        e,
      );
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

/// The indexed row a content hash is verified against.
typedef IndexedRevision = ({
  String relPath,
  int size,
  String modifiedTime,
  String? version,
});

/// What [cacheVerifiedDigest] needs: sendable, so it can cross to an isolate.
typedef VerifiedDigest = ({
  String dbPath,
  String fileId,
  int size,
  String modifiedTime,
  String? version,
  String payload,
});

/// Re-checks the indexed revision and stores the verified digests in one step,
/// on its own connection so a busy DB never blocks the caller's isolate.
///
/// Returns false, storing nothing, when the row changed since it was hashed.
bool cacheVerifiedDigest(VerifiedDigest digest) {
  final conn = openLibraryDatabase(digest.dbPath);
  try {
    final current = conn.select(
      'SELECT size, modified_time, version FROM files '
      'WHERE id = ? AND trashed = 0',
      [digest.fileId],
    ).firstOrNull;
    if (current == null ||
        current['size'] != digest.size ||
        current['modified_time'] != digest.modifiedTime ||
        current['version']?.toString() != digest.version) {
      return false;
    }
    conn.execute('INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?)', [
      '$localHashMetaPrefix${digest.fileId}',
      digest.payload,
    ]);
    return true;
  } finally {
    conn.close();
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
      final row = _indexedRevision(db, fileId);
      if (row == null) throw const TaskError('File no longer indexed');

      final relPath = row.relPath;
      final size = row.size;
      final modTime = row.modifiedTime;
      final indexedVersion = row.version;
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
      final payload = jsonEncode(<String, Object?>{
        'size': size,
        'modifiedTime': modTime,
        'version': before?.version ?? indexedVersion,
        'sha256': hashes.sha256,
        'md5': hashes.md5,
      });
      // The revision re-check and the cache write are one step, and a busy DB
      // must not block the UI: both run in a short-lived isolate. Only locals
      // are captured, so the closure stays sendable.
      final path = dbPath;
      final id = fileId;
      final expectedSize = size;
      final expectedModTime = modTime;
      final expectedVersion = indexedVersion;
      final verified = await Isolate.run(
        () => cacheVerifiedDigest((
          dbPath: path,
          fileId: id,
          size: expectedSize,
          modifiedTime: expectedModTime,
          version: expectedVersion,
          payload: payload,
        )),
      );
      if (!verified) {
        throw const TaskError(
          'Indexed file changed during verification',
          retryable: true,
        );
      }
      doneIds.add(fileId);
      ctx.progress((i + 1) / fileIds.length);
    }

    if (doneIds.isNotEmpty) {
      onCompleted?.call(doneIds);
    }
  }

  /// The row a hash is verified against, read with a busy retry.
  static IndexedRevision? _indexedRevision(Database db, String fileId) {
    final row = withSqliteBusyRetry(
      () => db.select(
        'SELECT rel_path, size, modified_time, version FROM files '
        'WHERE id = ? AND trashed = 0',
        [fileId],
      ),
    ).firstOrNull;
    if (row == null) return null;
    return (
      relPath: (row['rel_path'] as String?) ?? '',
      size: (row['size'] as int?) ?? 0,
      modifiedTime: (row['modified_time'] as String?) ?? '',
      version: row['version']?.toString(),
    );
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
    final existing = _db;
    if (existing != null) return existing;
    final db = openLibraryDatabase(dbPath);
    try {
      ensureLibrarySchema(db);
    } catch (_) {
      db.close();
      rethrow;
    }
    return _db = db;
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

/// Shared 64-byte block streaming for the pure-Dart digests below.
abstract class _BlockDigest {
  final Uint8List _block = Uint8List(64);
  int _blockLen = 0;
  int _totalBytes = 0;

  /// Whether the trailing 64-bit message length goes out most-significant byte
  /// first, as SHA-256 specifies; MD5 writes it little-endian.
  bool get _bigEndianLength;

  void _processBlock(Uint8List block);

  /// Renders the digest state words as lowercase hex.
  String _hexDigest();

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
    final first = _bigEndianLength ? high : low;
    final second = _bigEndianLength ? low : high;
    for (var i = 0; i < 4; i++) {
      final shift = _bigEndianLength ? (3 - i) * 8 : i * 8;
      _block[56 + i] = (first >> shift) & 0xFF;
      _block[60 + i] = (second >> shift) & 0xFF;
    }
    _processBlock(_block);
    return _hexDigest();
  }
}

/// Pure-Dart streaming SHA-256 (FIPS 180-4) with zero external dependencies.
class Sha256Digest extends _BlockDigest {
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
  final Uint32List _w = Uint32List(64);

  @override
  bool get _bigEndianLength => true;

  @override
  String _hexDigest() {
    final sb = StringBuffer();
    for (var i = 0; i < 8; i++) {
      sb.write(_h[i].toRadixString(16).padLeft(8, '0'));
    }
    return sb.toString();
  }

  static int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xFFFFFFFF;

  @override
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
class Md5Digest extends _BlockDigest {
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
  final Uint32List _m = Uint32List(16);

  @override
  bool get _bigEndianLength => false;

  @override
  String _hexDigest() {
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

  @override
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
