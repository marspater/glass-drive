import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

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

    var refreshed = false;
    for (var attempt = 0; attempt < 4; attempt++) {
      await _rateGate.acquire(write: true);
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
          await Future<void>.delayed(delay);
          continue;
        }
        throw DriveRateLimitException(
          'Google Drive API rate limited (${resp.statusCode}).',
        );
      }

      throw DriveHttpException('files/$encodedId', resp.statusCode, resp.body);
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
