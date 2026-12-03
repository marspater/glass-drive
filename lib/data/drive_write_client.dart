import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'drive_rate_gate.dart';
import 'drive_sync_isolate.dart';
import 'rclone_config.dart';

/// Google Drive v3 write client for mutating file metadata (stars, renames).
class DriveWriteClient {
  DriveWriteClient({
    required this.tokenManager,
    http.Client? httpClient,
    Duration Function(int attempt)? retryDelay,
    DriveRateGate? rateGate,
  }) : _client = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _retryDelay = retryDelay ?? _defaultRetryDelay,
       _rateGate = rateGate ?? DriveRateGate();

  factory DriveWriteClient.fromRcloneConfig({
    required String rcloneConfPath,
    String remoteName = 'gdrive',
    http.Client? httpClient,
    Duration Function(int attempt)? retryDelay,
    DriveRateGate? rateGate,
  }) {
    final client = httpClient ?? http.Client();
    final tokenManager = GoogleTokenManager(
      rcloneConfPath: rcloneConfPath,
      remoteName: remoteName,
      httpClient: client,
    );
    return DriveWriteClient._internal(
      tokenManager,
      client,
      httpClient == null,
      retryDelay ?? _defaultRetryDelay,
      rateGate ?? DriveRateGate(),
    );
  }

  DriveWriteClient._internal(
    this.tokenManager,
    this._client,
    this._ownsClient,
    this._retryDelay,
    this._rateGate,
  );

  // Drive ids are [A-Za-z0-9_-]; reject traversal/query characters.
  static final RegExp _validId = RegExp(r'^[A-Za-z0-9_-]+$');

  final GoogleTokenManager tokenManager;
  final http.Client _client;
  final bool _ownsClient;
  final Duration Function(int attempt) _retryDelay;
  final DriveRateGate _rateGate;

  static Duration _defaultRetryDelay(int attempt) {
    final rng = math.Random();
    return Duration(milliseconds: (600 * (1 << attempt)) + rng.nextInt(300));
  }

  /// Sends a `PATCH https://www.googleapis.com/drive/v3/files/{id}?supportsAllDrives=true`
  /// request with JSON [fields].
  Future<Map<String, dynamic>> patchFileMetadata(
    String fileId,
    Map<String, dynamic> fields,
  ) async {
    final trimmedId = fileId.trim();
    if (trimmedId.isEmpty ||
        trimmedId != fileId ||
        !_validId.hasMatch(trimmedId)) {
      throw ArgumentError.value(fileId, 'fileId', 'Invalid Drive file ID');
    }
    final encodedId = Uri.encodeComponent(trimmedId);
    final uri = Uri.https(
      'www.googleapis.com',
      '/drive/v3/files/$encodedId',
      const <String, String>{'supportsAllDrives': 'true'},
    );
    final payload = jsonEncode(fields);

    var hasRefreshed = false;
    var forceRefreshNext = false;
    var attempt = 0;
    while (attempt < 4) {
      await _rateGate.acquire(write: true);
      final shouldRefresh = forceRefreshNext;
      forceRefreshNext = false;
      final token = await tokenManager.getToken(forceRefresh: shouldRefresh);
      final resp = await _client
          .patch(
            uri,
            headers: <String, String>{
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: payload,
          )
          .timeout(const Duration(seconds: 30));

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        if (resp.body.trim().isEmpty) return const <String, dynamic>{};
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) return decoded;
        return const <String, dynamic>{};
      }

      if (resp.statusCode == 401 && !hasRefreshed) {
        hasRefreshed = true;
        forceRefreshNext = true;
        continue;
      }

      final rateLimited =
          resp.statusCode == 429 ||
          (resp.statusCode == 403 && _isRateLimitReason(resp.body));
      final isRateOrServer = rateLimited || resp.statusCode >= 500;
      if (isRateOrServer) {
        if (attempt < 3) {
          final delay = _retryDelay(attempt);
          if (rateLimited) {
            _rateGate.coolDown(delay);
          }
          attempt++;
          await Future<void>.delayed(delay);
          continue;
        }
        throw DriveRateLimitException(
          rateLimited
              ? 'Google Drive API rate limited (${resp.statusCode}).'
              : 'Google Drive API temporarily unavailable (${resp.statusCode}).',
        );
      }

      throw DriveHttpException('files/$encodedId', resp.statusCode, resp.body);
    }

    throw StateError('Unreachable');
  }

  /// Whether Drive's `error.errors[].reason` names a rate limit.
  static bool _isRateLimitReason(String body) {
    try {
      if (jsonDecode(body) case {
        'error': {'errors': final List<Object?> errs},
      }) {
        return errs.any(
          (e) => switch (e) {
            {'reason': 'rateLimitExceeded' || 'userRateLimitExceeded'} => true,
            _ => false,
          },
        );
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Maximum byte size accepted by Drive API v3 `contentHints.thumbnail.image`
  /// (2 MiB).
  static const int maxContentHintsThumbnailBytes = 2 * 1024 * 1024;

  /// Sets or clears the Drive star on [fileId].
  Future<void> setStarred(String fileId, bool starred) async {
    await patchFileMetadata(fileId, <String, dynamic>{'starred': starred});
  }

  /// Renames [fileId] in Google Drive to [newName].
  Future<void> renameFile(String fileId, String newName) async {
    await patchFileMetadata(fileId, <String, dynamic>{'name': newName});
  }

  /// Best-effort upload of a custom JPEG thumbnail via Drive API v3
  /// `contentHints.thumbnail` (URL-safe Base64 per RFC 4648 §5).
  ///
  /// Note: Google Drive automatically ignores `contentHints.thumbnail` for
  /// files whose thumbnails it can generate natively (such as standard MP4/MOV
  /// videos), but uses it whenever native thumbnail generation fails.
  Future<void> setContentHintsThumbnail(
    String fileId,
    Uint8List jpegBytes,
  ) async {
    if (jpegBytes.isEmpty) {
      throw ArgumentError.value(
        jpegBytes.length,
        'jpegBytes',
        'Thumbnail image cannot be empty',
      );
    }
    if (jpegBytes.length > maxContentHintsThumbnailBytes) {
      throw ArgumentError.value(
        jpegBytes.length,
        'jpegBytes',
        'Thumbnail exceeds Drive API 2 MiB contentHints.thumbnail limit',
      );
    }
    await patchFileMetadata(fileId, <String, dynamic>{
      'contentHints': <String, dynamic>{
        'thumbnail': <String, dynamic>{
          'image': base64Url.encode(jpegBytes),
          'mimeType': 'image/jpeg',
        },
      },
    });
  }

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}
