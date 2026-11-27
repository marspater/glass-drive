import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'drive_sync_isolate.dart';
import 'rclone_config.dart';

/// Google Drive v3 write client for mutating file metadata (stars, renames).
class DriveWriteClient {
  DriveWriteClient({
    required this.tokenManager,
    http.Client? httpClient,
    Duration Function(int attempt)? retryDelay,
  }) : _client = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _retryDelay = retryDelay ?? _defaultRetryDelay;

  factory DriveWriteClient.fromRcloneConfig({
    required String rcloneConfPath,
    String remoteName = 'gdrive',
    http.Client? httpClient,
    Duration Function(int attempt)? retryDelay,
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
    );
  }

  DriveWriteClient._internal(
    this.tokenManager,
    this._client,
    this._ownsClient,
    this._retryDelay,
  );

  final GoogleTokenManager tokenManager;
  final http.Client _client;
  final bool _ownsClient;
  final Duration Function(int attempt) _retryDelay;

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
    if (fileId.trim().isEmpty) {
      throw ArgumentError.value(fileId, 'fileId', 'File ID must not be empty');
    }
    final uri = Uri.https(
      'www.googleapis.com',
      '/drive/v3/files/$fileId',
      const <String, String>{'supportsAllDrives': 'true'},
    );
    final payload = jsonEncode(fields);

    var refreshed = false;
    for (var attempt = 0; attempt < 4; attempt++) {
      final token = await tokenManager.getToken(forceRefresh: refreshed);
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

      if (resp.statusCode == 401 && !refreshed) {
        refreshed = true;
        continue;
      }

      final isRateOrServer =
          resp.statusCode == 429 ||
          resp.statusCode >= 500 ||
          (resp.statusCode == 403 && _isRateLimitReason(resp.body));
      if (isRateOrServer) {
        if (attempt < 3) {
          await Future<void>.delayed(_retryDelay(attempt));
          continue;
        }
        throw DriveRateLimitException(
          'Google Drive API rate limited (${resp.statusCode}).',
        );
      }

      throw DriveHttpException('files/$fileId', resp.statusCode, resp.body);
    }

    throw StateError('Unreachable');
  }

  /// Whether Drive's `error.errors[].reason` names a rate limit.
  static bool _isRateLimitReason(String body) {
    try {
      final errors = ((jsonDecode(body) as Map)['error'] as Map)['errors'];
      return (errors as List).any(
        (e) =>
            e is Map &&
            (e['reason'] == 'rateLimitExceeded' ||
                e['reason'] == 'userRateLimitExceeded'),
      );
    } catch (_) {
      return false;
    }
  }

  /// Sets or clears the Drive star on [fileId].
  Future<void> setStarred(String fileId, bool starred) async {
    await patchFileMetadata(fileId, <String, dynamic>{'starred': starred});
  }

  /// Renames [fileId] in Google Drive to [newName].
  Future<void> renameFile(String fileId, String newName) async {
    await patchFileMetadata(fileId, <String, dynamic>{'name': newName});
  }

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}
