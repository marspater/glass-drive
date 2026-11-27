import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart' show shellQuote;

/// Thrown when Google OAuth returns `invalid_grant` (e.g. 7-day Testing-mode refresh token expiry).
class OAuthExpiredException implements Exception {
  const OAuthExpiredException(this.message, {required this.remoteName});

  final String message;
  final String remoteName;

  String get recoveryCommand =>
      'rclone config reconnect ${shellQuote('$remoteName:')}';

  @override
  String toString() => message;
}

/// Thrown when `rclone.conf` or the requested remote section is missing.
class ConfigMissingException implements Exception {
  const ConfigMissingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Thrown when Google Drive API rate limits or returns repeated 5xx errors.
class DriveRateLimitException implements Exception {
  const DriveRateLimitException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// OAuth credentials extracted from a remote section in `~/.config/rclone/rclone.conf`.
class RcloneOAuthConfig {
  const RcloneOAuthConfig({
    required this.clientId,
    required this.clientSecret,
    required this.refreshToken,
  });

  final String clientId;
  final String clientSecret;
  final String refreshToken;

  /// Parses [iniContent] for `[remoteName]` without modifying any files.
  factory RcloneOAuthConfig.parseIni(
    String iniContent, {
    String remoteName = 'gdrive',
  }) {
    final sections = <String, Map<String, String>>{};
    var currentSection = '';

    for (final rawLine in const LineSplitter().convert(iniContent)) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
        continue;
      }
      if (line.startsWith('[') && line.endsWith(']')) {
        currentSection = line.substring(1, line.length - 1).trim();
        sections.putIfAbsent(currentSection, () => <String, String>{});
        continue;
      }
      final eqIdx = line.indexOf('=');
      if (eqIdx <= 0) continue;
      final key = line.substring(0, eqIdx).trim();
      final value = line.substring(eqIdx + 1).trim();
      sections.putIfAbsent(currentSection, () => <String, String>{})[key] =
          value;
    }

    final remote = sections[remoteName];
    if (remote == null) {
      throw FormatException('Missing [$remoteName] section in rclone.conf');
    }

    final clientId = (remote['client_id'] ?? '').trim();
    final clientSecret = (remote['client_secret'] ?? '').trim();
    final tokenRaw = (remote['token'] ?? '').trim();
    if (clientId.isEmpty || clientSecret.isEmpty || tokenRaw.isEmpty) {
      throw FormatException(
        'Missing OAuth client_id, client_secret, or token in [$remoteName]',
      );
    }

    final dynamic decoded = jsonDecode(tokenRaw);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Invalid token JSON in [$remoteName]');
    }

    final refreshToken = (decoded['refresh_token'] as String? ?? '').trim();
    if (refreshToken.isEmpty) {
      throw FormatException('Missing refresh_token in [$remoteName] token');
    }

    return RcloneOAuthConfig(
      clientId: clientId,
      clientSecret: clientSecret,
      refreshToken: refreshToken,
    );
  }

  /// chmod 600 [confPath] if group/other can access it.
  static void _tightenPermissions(String confPath) {
    try {
      if (tightenFilePermissions(confPath)) {
        AppLogger.instance.warn(
          'RcloneConfig',
          'rclone.conf was readable by others; permissions set to 0600',
        );
      }
    } catch (_) {
      // Best effort; never block reading the config.
    }
  }

  /// Reads `[remoteName]` from [confPath] in read-only mode.
  static RcloneOAuthConfig loadFromFile(
    String confPath, {
    String remoteName = 'gdrive',
  }) {
    final file = File(confPath);
    if (!file.existsSync()) {
      throw ConfigMissingException('rclone.conf not found at $confPath');
    }
    _tightenPermissions(confPath);
    try {
      return RcloneOAuthConfig.parseIni(
        file.readAsStringSync(),
        remoteName: remoteName,
      );
    } on FormatException catch (e) {
      throw ConfigMissingException(e.message);
    }
  }
}

/// Checks whether an OAuth HTTP error body indicates an expired/revoked refresh token.
bool isInvalidGrantResponse(int statusCode, String body) {
  if (statusCode != 400 && statusCode != 401) return false;
  final lower = body.toLowerCase();
  return lower.contains('invalid_grant') ||
      lower.contains('token has been expired or revoked');
}

/// Manages Google OAuth2 access tokens refreshed from `rclone.conf` (read-only).
class GoogleTokenManager {
  GoogleTokenManager({
    required this.rcloneConfPath,
    this.remoteName = 'gdrive',
    http.Client? httpClient,
  }) : _client = httpClient ?? http.Client();

  final String rcloneConfPath;
  final String remoteName;
  final http.Client _client;

  String? _accessToken;
  DateTime _expiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  Future<String>? _inFlightRefresh;

  Future<String> getToken({bool forceRefresh = false}) async {
    final now = DateTime.now();
    if (!forceRefresh &&
        _accessToken != null &&
        now.isBefore(_expiresAt.subtract(const Duration(seconds: 120)))) {
      return _accessToken!;
    }

    if (_inFlightRefresh != null) {
      return _inFlightRefresh!;
    }

    final future = _refresh();
    _inFlightRefresh = future;
    try {
      return await future;
    } finally {
      _inFlightRefresh = null;
    }
  }

  Future<String> _refresh() async {
    final cfg = RcloneOAuthConfig.loadFromFile(
      rcloneConfPath,
      remoteName: remoteName,
    );
    final resp = await _client
        .post(
          Uri.parse('https://oauth2.googleapis.com/token'),
          body: <String, String>{
            'client_id': cfg.clientId,
            'client_secret': cfg.clientSecret,
            'refresh_token': cfg.refreshToken,
            'grant_type': 'refresh_token',
          },
        )
        .timeout(const Duration(seconds: 20));

    if (resp.statusCode != 200) {
      if (isInvalidGrantResponse(resp.statusCode, resp.body)) {
        throw OAuthExpiredException(
          'Google Drive OAuth token expired or revoked (invalid_grant).',
          remoteName: remoteName,
        );
      }
      if (resp.statusCode == 429 || resp.statusCode >= 500) {
        throw DriveRateLimitException(
          'OAuth server temporarily unavailable (${resp.statusCode}).',
        );
      }
      throw HttpException(
        'OAuth token refresh failed (${resp.statusCode}): ${redactAndCap(resp.body)}',
      );
    }

    final body = jsonDecode(resp.body) as Map<String, dynamic>;
    final token = body['access_token'] as String?;
    if (token == null || token.isEmpty) {
      throw const FormatException('OAuth response missing access_token');
    }

    final expiresIn = (body['expires_in'] as num?)?.toInt() ?? 3600;
    _accessToken = token;
    _expiresAt = DateTime.now().add(Duration(seconds: expiresIn));
    return token;
  }
}

/// Sets [path] to 0600 when its mode has any group/other bits. Returns true if changed.
bool tightenFilePermissions(String path) {
  final mode = File(path).statSync().mode & 0x1ff;
  if (mode & 0x3f == 0) return false;
  final r = Process.runSync('/bin/chmod', <String>['600', path]);
  return r.exitCode == 0;
}
