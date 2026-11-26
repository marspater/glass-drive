import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// OAuth credentials extracted from `[gdrive]` in `~/.config/rclone/rclone.conf`.
class RcloneOAuthConfig {
  const RcloneOAuthConfig({
    required this.clientId,
    required this.clientSecret,
    required this.refreshToken,
  });

  final String clientId;
  final String clientSecret;
  final String refreshToken;

  /// Parses [iniContent] for the `[gdrive]` section without modifying any files.
  factory RcloneOAuthConfig.parseIni(String iniContent) {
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

    final gdrive = sections['gdrive'];
    if (gdrive == null) {
      throw const FormatException('Missing [gdrive] section in rclone.conf');
    }

    final clientId = (gdrive['client_id'] ?? '').trim();
    final clientSecret = (gdrive['client_secret'] ?? '').trim();
    final tokenRaw = (gdrive['token'] ?? '').trim();
    if (clientId.isEmpty || clientSecret.isEmpty || tokenRaw.isEmpty) {
      throw const FormatException(
        'Missing OAuth client_id, client_secret, or token in [gdrive]',
      );
    }

    final dynamic decoded = jsonDecode(tokenRaw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid token JSON in [gdrive]');
    }

    final refreshToken = (decoded['refresh_token'] as String? ?? '').trim();
    if (refreshToken.isEmpty) {
      throw const FormatException('Missing refresh_token in [gdrive] token');
    }

    return RcloneOAuthConfig(
      clientId: clientId,
      clientSecret: clientSecret,
      refreshToken: refreshToken,
    );
  }

  /// Reads `[gdrive]` from [confPath] in read-only mode.
  static RcloneOAuthConfig loadFromFile(String confPath) {
    final file = File(confPath);
    if (!file.existsSync()) {
      throw FileSystemException('rclone.conf not found', confPath);
    }
    return RcloneOAuthConfig.parseIni(file.readAsStringSync());
  }
}

/// Manages Google OAuth2 access tokens refreshed from `rclone.conf` (read-only).
class GoogleTokenManager {
  GoogleTokenManager({
    required this.rcloneConfPath,
    http.Client? httpClient,
  }) : _client = httpClient ?? http.Client();

  final String rcloneConfPath;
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
    final cfg = RcloneOAuthConfig.loadFromFile(rcloneConfPath);
    final resp = await _client
        .post(
          Uri.parse('https://oauth2.googleapis.com/token'),
          body: {
            'client_id': cfg.clientId,
            'client_secret': cfg.clientSecret,
            'refresh_token': cfg.refreshToken,
            'grant_type': 'refresh_token',
          },
        )
        .timeout(const Duration(seconds: 20));

    if (resp.statusCode != 200) {
      throw HttpException(
        'OAuth token refresh failed (${resp.statusCode}): ${resp.body}',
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
