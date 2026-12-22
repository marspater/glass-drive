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

/// Status snapshot returned by rclone's `job/status` endpoint.
class RcJobStatus {
  const RcJobStatus({
    required this.id,
    this.executeId = '',
    this.group = '',
    this.finished = false,
    this.success = false,
    this.error = '',
    this.output,
  });

  factory RcJobStatus.fromJson(Map<String, dynamic> j) => switch (j) {
    {'id': final num id} => RcJobStatus(
      id: id.toInt(),
      executeId: switch (j['executeId']) {
        final String s => s,
        _ => '',
      },
      group: switch (j['group']) {
        final String s => s,
        _ => '',
      },
      finished: switch (j['finished']) {
        final bool b => b,
        _ => false,
      },
      success: switch (j['success']) {
        final bool b => b,
        _ => false,
      },
      error: switch (j['error']) {
        final String s => s,
        _ => '',
      },
      output: j['output'],
    ),
    _ => throw const FormatException('Missing or invalid job status id'),
  };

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

/// Transfer statistics returned by rclone's `core/stats` endpoint.
class RcStats {
  RcStats.fromJson(Map<String, dynamic> j)
    : bytes = switch (j['bytes']) {
        final num n => n.toInt(),
        _ => 0,
      },
      totalBytes = switch (j['totalBytes']) {
        final num n => n.toInt(),
        _ => 0,
      },
      speed = switch (j['speed']) {
        final num n => n.toDouble(),
        _ => 0,
      },
      errors = switch (j['errors']) {
        final num n => n.toInt(),
        _ => 0,
      },
      transfers = switch (j['transfers']) {
        final num n => n.toInt(),
        _ => 0,
      },
      lastError = switch (j['lastError']) {
        final String s => s,
        _ => '',
      },
      fatalError = j['fatalError'] == true;

  final int bytes;
  final int totalBytes;
  final double speed;
  final int errors;
  final int transfers;
  final String lastError;

  /// Kept by rclone even after a later, harmless error replaces [lastError].
  final bool fatalError;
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
  static bool _isLogLevelOnly(Map<Object?, Object?> params) => switch (params) {
    {
      'main':
          final Map<Object?, Object?> main && {'LogLevel': final String level},
    }
        when params.length == 1 && main.length == 1 =>
      logLevels.contains(level),
    _ => false,
  };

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
      return await _post(method, params, timeout ?? this.timeout);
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
    Duration limit,
  ) async {
    HttpClientRequest? req;
    StreamSubscription<String>? reading;
    var timedOut = false;
    final work = (() async {
      final request = await _http.postUrl(Uri.parse('http://rc/$method'));
      req = request;
      if (timedOut) {
        request.abort();
        return const <String, dynamic>{};
      }
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(params));
      final res = await request.close();
      if (timedOut) {
        request.abort();
        return const <String, dynamic>{};
      }
      final body = StringBuffer();
      // A malformed byte in rclone's reply must not fail the request.
      final sub = res
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(body.write);
      reading = sub;
      try {
        await sub.asFuture<void>();
      } finally {
        await sub.cancel();
      }
      if (timedOut) return const <String, dynamic>{};
      return _readReply(res, '$body');
    })();
    try {
      return await work.timeout(limit);
    } on TimeoutException {
      timedOut = true;
      // A bare Future.timeout leaves the socket open on a hung rclone; abort
      // is a no-op once headers are in, so a stalled body is cancelled too.
      req?.abort();
      unawaited(reading?.cancel());
      work.ignore();
      rethrow;
    }
  }

  Map<String, dynamic> _readReply(HttpClientResponse res, String body) {
    final decoded = body.isEmpty ? const <String, dynamic>{} : jsonDecode(body);
    final map = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{'result': decoded};
    if (res.statusCode != 200) {
      throw RcException(res.statusCode, switch (map['error']) {
        final String s => s,
        _ => 'HTTP ${res.statusCode}',
      });
    }
    return map;
  }

  /// Socket file exists and `rc/noop` answers within [within].
  Future<bool> isAvailable({
    Duration within = const Duration(seconds: 1),
  }) async {
    if (await FileSystemEntity.type(socketPath) ==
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
    final id = switch (reply) {
      {'jobid': final num jobId} => jobId.toInt(),
      _ => throw RcException(0, '$method: reply missing numeric jobid'),
    };
    // rclone 1.76 returns executeId in the async reply; older ones may not.
    final executeId = switch (reply['executeId']) {
      final String s => s,
      _ => (await jobStatus(id))?.executeId ?? '',
    };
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
      switch ((await call('job/list'))['executeId']) {
        final String s => s,
        _ => '',
      };

  Future<RcStats> stats(String group) async => RcStats.fromJson(
    await call('core/stats', <String, Object?>{'group': group}),
  );

  Future<void> stopJob(int id) =>
      call('job/stop', <String, Object?>{'jobid': id});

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
