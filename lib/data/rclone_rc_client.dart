import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// An rc error reply, or a transport failure (status 0).
class RcException implements Exception {
  RcException(this.status, this.message);
  final int status;
  final String message;

  @override
  String toString() => 'RcException($status): $message';
}

typedef RcJob = ({int id, String executeId});

class RcJobStatus {
  RcJobStatus.fromJson(Map<String, dynamic> j)
    : id = (j['id'] as num).toInt(),
      executeId = j['executeId'] as String? ?? '',
      group = j['group'] as String? ?? '',
      finished = j['finished'] as bool? ?? false,
      success = j['success'] as bool? ?? false,
      error = j['error'] as String? ?? '',
      output = j['output'];

  final int id;

  /// Changes every time rclone starts, so a job id from an older process
  /// can point at an unrelated job: compare this before trusting [id].
  final String executeId;
  final String group;
  final bool finished;
  final bool success;
  final String error;
  final Object? output;
}

class RcStats {
  RcStats.fromJson(Map<String, dynamic> j)
    : bytes = (j['bytes'] as num?)?.toInt() ?? 0,
      totalBytes = (j['totalBytes'] as num?)?.toInt() ?? 0,
      speed = (j['speed'] as num?)?.toDouble() ?? 0,
      errors = (j['errors'] as num?)?.toInt() ?? 0,
      transfers = (j['transfers'] as num?)?.toInt() ?? 0,
      lastError = j['lastError'] as String? ?? '';

  final int bytes;
  final int totalBytes;
  final double speed;
  final int errors;
  final int transfers;
  final String lastError;
}

/// JSON client for rclone's remote control API over a Unix socket.
///
/// Imports `dart:io` only, so `tool/` scripts can use it without Flutter.
class RcloneRcClient {
  RcloneRcClient(this.socketPath, {this.timeout = const Duration(seconds: 5)})
    : _http = HttpClient()
        ..connectionFactory = ((_, _, _) => Socket.startConnect(
          InternetAddress(socketPath, type: InternetAddressType.unix),
          0,
        ));

  final String socketPath;
  final Duration timeout;
  final HttpClient _http;

  /// Nothing that deletes, purges, moves, or reads config is reachable.
  /// `sync/copy` only adds files; `sync/sync`, `sync/move`, `sync/bisync` and
  /// every delete, purge, rmdir and cleanup stay out. `options/set` is further
  /// limited to the log level (see [call]); `options/get` stays out.
  static const Set<String> allowed = <String>{
    'rc/noop',
    'core/bwlimit',
    'core/stats',
    'core/version',
    'core/stats-delete',
    'job/status',
    'job/list',
    'job/stop',
    'job/stopgroup',
    'operations/about',
    'operations/copyfile',
    'operations/list',
    'operations/stat',
    'options/set',
    'sync/copy',
    'vfs/forget',
    'vfs/refresh',
    'vfs/stats',
  };

  static const Set<String> logLevels = <String>{
    'DEBUG',
    'INFO',
    'NOTICE',
    'ERROR',
  };

  /// `options/set` would also change `log.File`, `main.DryRun` and the rest,
  /// so only exactly `{"main":{"LogLevel":<level>}}` passes.
  static bool _isLogLevelOnly(Map<String, Object?> params) {
    final main = params['main'];
    return params.length == 1 &&
        main is Map &&
        main.length == 1 &&
        logLevels.contains(main['LogLevel']);
  }

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
    Duration? timeout,
  ]) async {
    if (!allowed.contains(method)) {
      throw ArgumentError.value(method, 'method', 'rc method not allowed');
    }
    if (method == 'options/set' && !_isLogLevelOnly(params)) {
      throw ArgumentError.value(params, 'params', 'only main.LogLevel allowed');
    }
    try {
      return await _post(method, params).timeout(timeout ?? this.timeout);
    } on RcException {
      rethrow;
    } on TimeoutException {
      throw RcException(0, '$method timed out');
    } on IOException catch (e) {
      throw RcException(0, '$method: $e');
    } on FormatException catch (e) {
      throw RcException(0, '$method: bad reply: ${e.message}');
    }
  }

  Future<Map<String, dynamic>> _post(
    String method,
    Map<String, Object?> params,
  ) async {
    final req = await _http.postUrl(Uri.parse('http://rc/$method'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(params));
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    final decoded = body.isEmpty ? const <String, dynamic>{} : jsonDecode(body);
    final map = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{'result': decoded};
    if (res.statusCode != 200) {
      throw RcException(
        res.statusCode,
        map['error'] as String? ?? 'HTTP ${res.statusCode}',
      );
    }
    return map;
  }

  /// Socket file exists and `rc/noop` answers within [within].
  Future<bool> isAvailable({
    Duration within = const Duration(seconds: 1),
  }) async {
    if (FileSystemEntity.typeSync(socketPath) ==
        FileSystemEntityType.notFound) {
      return false;
    }
    try {
      await call('rc/noop', const <String, Object?>{}, within);
      return true;
    } on RcException {
      return false;
    }
  }

  Future<RcJob> startJob(
    String method,
    Map<String, Object?> params, {
    required String group,
    Map<String, Object?>? config,
  }) async {
    final reply = await call(method, <String, Object?>{
      ...params,
      '_async': true,
      '_group': group,
      '_config': ?config,
    });
    final id = (reply['jobid'] as num).toInt();
    // rclone 1.76 returns executeId in the async reply; older ones may not.
    final executeId =
        reply['executeId'] as String? ?? (await jobStatus(id))?.executeId ?? '';
    return (id: id, executeId: executeId);
  }

  /// null when rclone no longer knows the job (expired or restarted).
  Future<RcJobStatus?> jobStatus(int id) async {
    try {
      return RcJobStatus.fromJson(
        await call('job/status', <String, Object?>{'jobid': id}),
      );
    } on RcException catch (e) {
      if (e.message.contains('job not found')) return null;
      rethrow;
    }
  }

  /// The executeId of the running rclone process.
  Future<String> executeId() async =>
      (await call('job/list'))['executeId'] as String? ?? '';

  Future<RcStats> stats(String group) async => RcStats.fromJson(
    await call('core/stats', <String, Object?>{'group': group}),
  );

  Future<void> stopJob(int id) =>
      call('job/stop', <String, Object?>{'jobid': id});

  Future<void> stopGroup(String group) =>
      call('job/stopgroup', <String, Object?>{'group': group});

  /// Calls `vfs/forget`; with no paths it forgets the whole directory cache.
  Future<void> forget({
    List<String> dirs = const <String>[],
    List<String> files = const <String>[],
  }) {
    final params = <String, Object?>{
      for (var i = 0; i < dirs.length; i++)
        'dir${i == 0 ? '' : i + 1}': dirs[i],
      for (var i = 0; i < files.length; i++)
        'file${i == 0 ? '' : i + 1}': files[i],
    };
    return call('vfs/forget', params);
  }

  /// Sets the live bandwidth limit (`UP:DOWN` or one rate); empty is off.
  /// A call without `rate` would only read the limit.
  Future<Map<String, dynamic>> setBwLimit(String rate) => call(
    'core/bwlimit',
    <String, Object?>{'rate': rate.trim().isEmpty ? 'off' : rate.trim()},
  );

  Future<void> setLogLevel(String level) =>
      call('options/set', <String, Object?>{
        'main': <String, Object?>{'LogLevel': level},
      });

  /// Quota of the remote; makes a real Drive request.
  Future<Map<String, dynamic>> about(String fs, {Duration? timeout}) =>
      call('operations/about', <String, Object?>{'fs': fs}, timeout);

  Future<Map<String, dynamic>> vfsStats() => call('vfs/stats');

  Future<Map<String, dynamic>> version() => call('core/version');

  void close() => _http.close(force: true);
}
