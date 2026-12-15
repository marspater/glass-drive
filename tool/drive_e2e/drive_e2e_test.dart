// Phase 4 end-to-end test against the real Google Drive, inside one scratch
// folder `GlassDrive-e2e-<ts>` in My Drive root that this run creates and
// finally moves to Trash (never deletes). Every Drive write goes through
// [Guard], which only allows targets this run created; rc copies must have a
// Drive side rooted at such an id and a local side under the run's temp dir.
//
// Run only via tool/drive_e2e/run_e2e.sh (it sets GLASS_DRIVE_E2E=1 and the
// E2E_* paths, and starts the throwaway rclone). Without GLASS_DRIVE_E2E=1
// only the offline guard self-check runs.
@Timeout(Duration(minutes: 40))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const _folderMime = 'application/vnd.google-apps.folder';
const _scratchPrefix = 'GlassDrive-e2e-';
const _remote = 'gdrive';
const _mountLimitMs = 5000;

class GuardViolation implements Exception {
  GuardViolation(this.message);
  final String message;
  @override
  String toString() => 'GuardViolation: $message';
}

/// Decides whether a Drive write or an rc copy may go out. Pure: no I/O.
class Guard {
  Guard({required this.rootId, required this.tmpDir});

  String rootId;
  final String tmpDir;

  /// The scratch folder and everything this run made inside it.
  final owned = <String>{};
  var rootCreates = 0;
  final violations = <String>[];

  /// `METHOD files/<id>[/copy]` per allowed Drive write.
  final writes = <String>[];

  Never _deny(String why) {
    violations.add(why);
    throw GuardViolation(why);
  }

  bool _own(Object? id) => id is String && owned.contains(id);

  void checkDrive(String method, Uri url, Map<String, dynamic> body) {
    const base = '/drive/v3/';
    if (url.host != 'www.googleapis.com' || !url.path.startsWith(base)) {
      _deny('$method outside drive/v3');
    }
    final seg = url.path.substring(base.length).split('/');
    for (final k in ['addParents', 'removeParents']) {
      for (final id in (url.queryParameters[k] ?? '').split(',')) {
        if (id.isNotEmpty && !_own(id)) _deny('$method $k not owned');
      }
    }
    final parents = (body['parents'] as List?) ?? const [];
    switch ((method, seg)) {
      case ('PATCH', ['files', final id]):
        if (!_own(id)) _deny('PATCH of an item this run did not create');
        if (body.containsKey('parents')) _deny('PATCH with parents');
      case ('POST', ['files', final id, 'copy']):
        if (!_own(id)) _deny('copy of an item this run did not create');
        if (!parents.every(_own)) _deny('copy into a folder not owned');
        _adoptNew(body);
      case ('POST', ['files']):
        final scratch =
            rootCreates == 0 &&
            parents.length == 1 &&
            parents.single == rootId &&
            body['mimeType'] == _folderMime &&
            (body['name'] as String? ?? '').startsWith(_scratchPrefix);
        if (scratch) {
          rootCreates++;
        } else if (parents.isEmpty || !parents.every(_own)) {
          _deny('create outside the scratch folder');
        }
        _adoptNew(body);
      default:
        _deny('$method ${seg.firstOrNull ?? ''} is not an allowed write');
    }
    writes.add('$method ${seg.join('/')}');
  }

  /// Creates and copies carry a pre-generated id; that id is ours.
  void _adoptNew(Map<String, dynamic> body) {
    final id = body['id'];
    if (id is! String || id.isEmpty) _deny('create or copy without an id');
    owned.add(id);
  }

  static final _byId = RegExp(r'^gdrive,root_folder_id=([A-Za-z0-9_-]+):');

  /// rc copies: exactly one side on Drive, rooted at an owned id, and the
  /// other side a local path under [tmpDir].
  void checkRc(String method, Map<String, Object?> params) {
    if (method != 'operations/copyfile' && method != 'sync/copy') return;
    var drive = 0;
    for (final k in ['srcFs', 'dstFs']) {
      final fs = params[k];
      if (fs is! String) _deny('rc $k missing');
      if (fs.startsWith('$_remote:') || fs.startsWith('$_remote,')) {
        final m = _byId.firstMatch(fs);
        if (m == null || !_own(m.group(1))) _deny('rc $k not an owned folder');
        drive++;
      } else if (!p.isAbsolute(fs) || !p.isWithin(tmpDir, fs)) {
        _deny('rc $k outside the run dir');
      }
    }
    if (drive != 1) _deny('rc copy needs exactly one Drive side');
  }
}

/// Drive transport for every Drive call of the run (the services' and the
/// test's own reads). Writes pass [Guard.checkDrive] first. Crash hooks:
/// [holdWrites] parks writes before they are sent; [hangAfterSend] lets the
/// next write land on Drive, then never answers.
class GuardClient extends http.BaseClient {
  GuardClient(this.guard) : _inner = http.Client();

  final Guard guard;
  final http.Client _inner;
  Completer<void>? holdWrites;
  final held = Completer<void>();
  Completer<void>? hangAfterSend;
  final statuses = <int>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    final token =
        r.method == 'POST' &&
        r.url.host == 'oauth2.googleapis.com' &&
        r.url.path == '/token';
    if (!token && r.method != 'GET') {
      final body = r is http.Request && r.body.isNotEmpty
          ? jsonDecode(r.body) as Map<String, dynamic>
          : <String, dynamic>{};
      guard.checkDrive(r.method, r.url, body);
      if (holdWrites case final h?) {
        if (!held.isCompleted) held.complete();
        await h.future;
      }
    } else if (!token && r.url.host != 'www.googleapis.com') {
      throw GuardViolation('read from an unexpected host');
    }
    final resp = await _inner.send(r);
    if (token || r.method == 'GET') return resp;
    statuses.add(resp.statusCode);
    final hang = hangAfterSend;
    if (hang != null) {
      hangAfterSend = null;
      await http.Response.fromStream(resp);
      hang.complete();
      await Completer<void>().future; // the "crash": never answers
    }
    return resp;
  }
}

class GuardedRc extends RcloneRcClient {
  GuardedRc(super.socketPath, this.guard, {this.fixRefresh = false});
  final Guard guard;
  final bool fixRefresh;
  var refreshRewrites = 0;

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> params = const {},
    Duration? timeout,
  ]) {
    guard.checkRc(method, params);
    // Workaround for a lib/data bug found by this test: rclone refuses a
    // JSON bool for vfs/refresh `recursive` (HTTP 500 "value must be
    // string"), and the services send `false`. Rewritten here so the mount
    // timing can be measured; only with E2E_FIX_REFRESH=1 (off by default,
    // so the as-shipped run fails the mount checks until lib/data is fixed).
    if (fixRefresh && method == 'vfs/refresh' && params['recursive'] is bool) {
      refreshRewrites++;
      params = {...params, 'recursive': '${params['recursive']}'};
    }
    return super.call(method, params, timeout);
  }
}

/// The test's own Drive reads, plus the few raw writes the spikes need.
class Raw {
  Raw(this.tokens, this.client, this.gate);
  final GoogleTokenManager tokens;
  final http.Client client;
  final DriveRateGate gate;

  Future<(int, Map<String, dynamic>)> call(
    String method,
    String path, {
    Map<String, String> query = const {},
    Map<String, Object?>? body,
  }) async {
    await gate.acquire(write: method != 'GET');
    final req = http.Request(
      method,
      Uri.https('www.googleapis.com', '/drive/v3/$path', query),
    )..headers['Authorization'] = 'Bearer ${await tokens.getToken()}';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final resp = await http.Response.fromStream(await client.send(req))
        .timeout(const Duration(seconds: 30));
    final json = resp.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(resp.body) as Map<String, dynamic>;
    return (resp.statusCode, json);
  }

  Future<Map<String, dynamic>> get(String id, String fields) async {
    final (s, j) = await call('GET', 'files/$id', query: {'fields': fields});
    if (s != 200) throw StateError('GET file: HTTP $s');
    return j;
  }

  Future<List<Map<String, dynamic>>> list(String q, String fields) async {
    final out = <Map<String, dynamic>>[];
    String? page;
    do {
      final (s, j) = await call(
        'GET',
        'files',
        query: {
          'q': q,
          'fields': 'nextPageToken,files($fields)',
          'pageSize': '1000',
          'spaces': 'drive',
          'pageToken': ?page,
        },
      );
      if (s != 200) throw StateError('list: HTTP $s');
      out.addAll((j['files'] as List).cast<Map<String, dynamic>>());
      page = j['nextPageToken'] as String?;
    } while (page != null);
    return out;
  }

  static String message(Map<String, dynamic> j) =>
      (j['error'] as Map?)?['message'] as String? ?? '';

  static String reason(Map<String, dynamic> j) =>
      (((j['error'] as Map?)?['errors'] as List?)?.firstOrNull
              as Map?)?['reason']
          as String? ??
      '';
}

String _redact(Object e) => '$e'
    .replaceAll(RegExp(r'[A-Za-z0-9_-]{25,}'), '<id>')
    .replaceAll(RegExp(r'/(private|var|Users)/[^\s"]*'), '<path>');

String _md5(String path) =>
    (Process.runSync('/sbin/md5', ['-q', path]).stdout as String).trim();

/// Deterministic generated bytes; no real content anywhere.
void _writeSample(String path, int size, int seed) {
  final rng = math.Random(seed);
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync([for (var i = 0; i < size; i++) 32 + rng.nextInt(95)]);
}

void _check(bool ok, String what) {
  if (!ok) throw StateError('check failed: $what');
}

void main() {
  final env = Platform.environment;
  final enabled = env['GLASS_DRIVE_E2E'] == '1';

  test('guard refuses everything outside the scratch folder (offline)', () {
    selfCheck(Guard(rootId: 'ROOT', tmpDir: '/tmp/e2e-run'));
  });

  test(
    'Drive e2e (cleanup only)',
    () => cleanupOnly(env),
    skip: enabled && env['E2E_MODE'] == 'cleanup'
        ? false
        : 'cleanup mode of run_e2e.sh',
  );

  test(
    'Drive e2e',
    () => E2e(env).run(),
    skip: enabled && env['E2E_MODE'] != 'cleanup'
        ? false
        : 'set GLASS_DRIVE_E2E=1 via tool/drive_e2e/run_e2e.sh',
  );
}

/// Every forbidden shape is refused, and the allowed ones pass. Throws on
/// the first wrong answer.
void selfCheck(Guard g) {
  g.owned.addAll({'OWNED1', 'OWNED2'});
  final denied = <String, void Function()>{
    'PATCH foreign': () => g.checkDrive('PATCH', _u('files/FOREIGN'), {}),
    'DELETE permission': () =>
        g.checkDrive('DELETE', _u('files/OWNED1/permissions/P'), {}),
    'DELETE file': () => g.checkDrive('DELETE', _u('files/OWNED1'), {}),
    'POST permission': () =>
        g.checkDrive('POST', _u('files/OWNED1/permissions'), {}),
    'emptyTrash': () => g.checkDrive('DELETE', _u('files/trash'), {}),
    'move into foreign': () => g.checkDrive(
      'PATCH',
      _u('files/OWNED1', {'addParents': 'FOREIGN'}),
      {},
    ),
    'move out of foreign': () => g.checkDrive(
      'PATCH',
      _u('files/OWNED1', {'addParents': 'OWNED2', 'removeParents': 'FOREIGN'}),
      {},
    ),
    'create in foreign': () => g.checkDrive('POST', _u('files'), {
      'id': 'N1',
      'name': 'x',
      'parents': ['FOREIGN'],
    }),
    'create in root, not scratch': () => g.checkDrive('POST', _u('files'), {
      'id': 'N2',
      'name': 'x',
      'mimeType': _folderMime,
      'parents': ['ROOT'],
    }),
    'copy foreign': () =>
        g.checkDrive('POST', _u('files/FOREIGN/copy'), {'id': 'N3'}),
    'copy into foreign': () => g.checkDrive('POST', _u('files/OWNED1/copy'), {
      'id': 'N4',
      'parents': ['FOREIGN'],
    }),
    'copy without id': () => g.checkDrive('POST', _u('files/OWNED1/copy'), {}),
    'upload endpoint': () => g.checkDrive(
      'POST',
      Uri.https('www.googleapis.com', '/upload/drive/v3/files'),
      {},
    ),
    'rc to plain remote': () => g.checkRc('operations/copyfile', {
      'srcFs': '/tmp/e2e-run/src',
      'dstFs': 'gdrive:',
    }),
    'rc to foreign id': () => g.checkRc('sync/copy', {
      'srcFs': '/tmp/e2e-run/src',
      'dstFs': 'gdrive,root_folder_id=FOREIGN:x',
    }),
    'rc local outside run dir': () => g.checkRc('sync/copy', {
      'srcFs': 'gdrive,root_folder_id=OWNED1:',
      'dstFs': '/Users/x/Downloads',
    }),
    'rc drive to drive': () => g.checkRc('operations/copyfile', {
      'srcFs': 'gdrive,root_folder_id=OWNED1:',
      'dstFs': 'gdrive,root_folder_id=OWNED2:',
    }),
  };
  for (final MapEntry(:key, :value) in denied.entries) {
    var refused = false;
    try {
      value();
    } on GuardViolation {
      refused = true;
    }
    if (!refused) throw StateError('guard allowed: $key');
  }
  // Allowed shapes.
  g.checkDrive('PATCH', _u('files/OWNED1', {'addParents': 'OWNED2'}), {});
  g.checkDrive('POST', _u('files'), {
    'id': 'SCRATCH',
    'name': '${_scratchPrefix}x',
    'mimeType': _folderMime,
    'parents': ['ROOT'],
  });
  g.checkDrive('POST', _u('files/OWNED1/copy'), {
    'id': 'C1',
    'parents': ['SCRATCH'],
  });
  g.checkRc('operations/copyfile', {
    'srcFs': '/tmp/e2e-run/src',
    'dstFs': 'gdrive,root_folder_id=C1:',
  });
  // Only one scratch create per run.
  var second = false;
  try {
    g.checkDrive('POST', _u('files'), {
      'id': 'SCRATCH2',
      'name': '${_scratchPrefix}y',
      'mimeType': _folderMime,
      'parents': ['ROOT'],
    });
  } on GuardViolation {
    second = true;
  }
  if (!second) throw StateError('guard allowed a second root create');
}

Uri _u(String path, [Map<String, String>? q]) =>
    Uri.https('www.googleapis.com', '/drive/v3/$path', q);

/// Trap mode: trash the run's scratch folder if the main run did not.
Future<void> cleanupOnly(Map<String, String> env) async {
  final t = env['E2E_DIR']!;
  final idFile = File(p.join(t, 'scratch_id'));
  if (!idFile.existsSync()) return;
  final id = idFile.readAsStringSync().trim();
  final tokens = GoogleTokenManager(rcloneConfPath: env['E2E_CONF']!);
  final g = Guard(rootId: '', tmpDir: t);
  final raw = Raw(tokens, GuardClient(g), DriveRateGate());
  final (s0, root) = await raw.call(
    'GET',
    'files/root',
    query: {'fields': 'id'},
  );
  if (s0 != 200) throw StateError('root: HTTP $s0');
  final (s, f) = await raw.call(
    'GET',
    'files/$id',
    query: {'fields': 'name,parents,trashed'},
  );
  if (s == 404) return; // never created
  if (s != 200) throw StateError('probe: HTTP $s');
  // Only ever our own folder: right prefix, directly in My Drive root.
  _check(
    (f['name'] as String).startsWith(_scratchPrefix) &&
        (f['parents'] as List).contains(root['id']),
    'scratch id names the run folder',
  );
  g.owned.add(id);
  if (f['trashed'] != true) {
    final (ps, _) = await raw.call(
      'PATCH',
      'files/$id',
      query: {'fields': 'id'},
      body: {'trashed': true},
    );
    _check(ps == 200, 'trash HTTP 200');
  }
  final after = await raw.get(id, 'trashed');
  _check(after['trashed'] == true, 'scratch trashed');
  File(p.join(t, 'scratch_trashed')).writeAsStringSync('cleanup');
  stdout.writeln('E2E_CLEANUP {"trashed": true}');
}

class E2e {
  E2e(Map<String, String> env)
    : t = env['E2E_DIR']!,
      conf = env['E2E_CONF']!,
      sock = env['E2E_SOCK']!,
      mnt = env['E2E_MNT']!,
      out = env['E2E_OUT'] ?? p.join(env['E2E_DIR']!, 'result.json'),
      createOnly = env['E2E_STOP_AFTER'] == 'create',
      skipTrash = env['E2E_SKIP_TRASH'] == '1';

  final String t, conf, sock, mnt, out;

  /// E2E_STOP_AFTER=create: only create the scratch folder and trash it
  /// (proves cleanup before a full run).
  final bool createOnly;

  /// With createOnly: leave the folder for the script's trap to trash, to
  /// exercise that path.
  final bool skipTrash;

  late final Guard guard = Guard(rootId: '', tmpDir: t);
  final gate = DriveRateGate();
  late final GoogleTokenManager tokens = GoogleTokenManager(
    rcloneConfPath: conf,
  );
  late final GuardClient readClient = GuardClient(guard);
  late final Raw raw = Raw(tokens, readClient, gate);
  late final GuardedRc rc = GuardedRc(
    sock,
    guard,
    fixRefresh: Platform.environment['E2E_FIX_REFRESH'] == '1',
  );

  late String rootId, scratchName;
  var scratchId = ''; // set once Drive has the scratch folder
  late String dbPath;

  // The live service stack; rebuilt after each simulated crash.
  late Database db;
  late OperationJournal journal;
  late GuardClient driveClient;
  late DriveApiClient api;
  late TaskCentre centre;
  late FileOpRunner opRunner;
  late FileOperationsService ops;
  late UploadService uploads;

  final steps = <Map<String, Object?>>[];
  final mountChecks = <Map<String, Object?>>[];
  final spikes = <String, Object?>{};
  final messages = <String>[];
  final ids = <String, String>{}; // generic label -> id (never reported)
  List<String> rootBefore = const [];
  int? rootEntriesBefore;
  final started = DateTime.now();

  // ---------------------------------------------------------------- harness

  void _flush([Map<String, Object?> extra = const {}]) {
    File(out).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'startedAt': started.toIso8601String(),
        'spikes': spikes,
        'steps': steps,
        'mountChecks': mountChecks,
        'mount': {
          'limitMs': _mountLimitMs,
          'checks': mountChecks.length,
          'withinLimit': mountChecks
              .where((c) => c['withinLimit'] == true)
              .length,
          'maxMs': mountChecks.fold<int>(
            0,
            (m, c) => math.max(m, c['ms'] as int),
          ),
        },
        'toasts': messages.length,
        'vfsRefreshRecursiveRewrites': rc.refreshRewrites,
        ...extra,
      }),
    );
  }

  Future<void> step(
    String name,
    Future<Map<String, Object?>?> Function() body,
  ) async {
    final sw = Stopwatch()..start();
    try {
      final notes = await body() ?? const {};
      steps.add({
        'step': name,
        'pass': true,
        'ms': sw.elapsedMilliseconds,
        ...notes,
      });
    } catch (e) {
      steps.add({
        'step': name,
        'pass': false,
        'ms': sw.elapsedMilliseconds,
        'error': _redact(e),
      });
    }
    stdout.writeln('E2E_STEP ${jsonEncode(steps.last)}');
    _flush();
  }

  void _build() {
    driveClient = GuardClient(guard);
    api = DriveApiClient(tokens: tokens, gate: gate, client: driveClient);
    journal = OperationJournal(db);
    opRunner = FileOpRunner();
    centre = TaskCentre(
      runners: [
        opRunner,
        TransferRunner(rc: rc),
        TransferRunner(rc: rc, kind: TransferRunner.uploadKind),
      ],
      rateGate: gate,
    );
    ops = FileOperationsService(
      db: db,
      journal: journal,
      drive: api,
      tasks: centre,
      runner: opRunner,
      rc: rc,
      onIndexChanged: () {},
      kickSync: () async => true,
      onMessage: messages.add,
    );
    uploads = UploadService(
      db: db,
      tasks: centre,
      settings: () => RcloneBackendSettings.defaults(homeDir: t),
      trashExisting: (id) async {
        final r = await ops.trash([id]);
        if (!await r.settled) throw StateError('trash of the existing item');
      },
      kickSync: () async => true,
      rc: rc,
    );
  }

  /// The "crash": drop the stack with its Drive call still in flight and
  /// close the DB under it, then reopen and rebuild as a relaunch would.
  void _crashAndRelaunch() {
    uploads.dispose();
    ops.dispose();
    centre.dispose();
    db.close();
    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    _build();
  }

  /// No op task running and no unsettled batch.
  Future<void> idle({Duration limit = const Duration(minutes: 4)}) async {
    final sw = Stopwatch()..start();
    while (ops.pendingIds.isNotEmpty ||
        centre.live.any(
          (t) =>
              t.kind == FileOperationsService.taskKind && !t.state.isTerminal,
        )) {
      if (sw.elapsed > limit) throw StateError('ops did not settle');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> awaitTasks(List<TaskRecord> ts) async {
    final sw = Stopwatch()..start();
    while (ts.any((t) => !t.state.isTerminal)) {
      if (sw.elapsed > const Duration(minutes: 4)) {
        throw StateError('transfer did not finish');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    for (final t in ts) {
      _check(t.state == TaskState.done, 'task done (${t.error ?? t.state})');
    }
  }

  /// Plays the sync for the scratch tree: lists it on Drive and upserts the
  /// rows (paths as sync computes them). Every child of an owned folder is
  /// owned. Repeats until [until] holds (Drive listings can lag a write).
  Future<void> indexTree({bool Function()? until}) async {
    for (var round = 0; ; round++) {
      final queue = [scratchId];
      while (queue.isNotEmpty) {
        final parent = queue.removeAt(0);
        _check(guard.owned.contains(parent), 'indexed parent is owned');
        final base = parent == scratchId
            ? scratchName
            : db.select('SELECT rel_path FROM folders WHERE id = ?', [
                    parent,
                  ]).single['rel_path']
                  as String;
        for (final k in await raw.list(
          "'$parent' in parents",
          'id,name,mimeType,size,md5Checksum,trashed,starred',
        )) {
          final id = k['id'] as String;
          guard.owned.add(id);
          final row = {
            'id': id,
            'name': k['name'],
            'parent_id': parent,
            'rel_path': '$base/${k['name']}',
            'in_my_drive': 1,
            'trashed': k['trashed'] == true ? 1 : 0,
          };
          if (k['mimeType'] == _folderMime) {
            upsertFolders(db, [row]);
            queue.add(id);
          } else {
            upsertFiles(db, [
              {
                ...row,
                'mime_type': k['mimeType'],
                'size': int.tryParse('${k['size'] ?? 0}') ?? 0,
                'md5': k['md5Checksum'],
                'starred': k['starred'] == true ? 1 : 0,
              },
            ]);
          }
        }
      }
      if (until == null || until()) return;
      if (round >= 20) throw StateError('index did not catch up');
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  String? idIn(String parentId, String name) =>
      db.select(
            'SELECT id FROM files WHERE parent_id = ?1 AND name = ?2 AND trashed = 0 '
            'UNION ALL SELECT id FROM folders WHERE parent_id = ?1 AND name = ?2 AND trashed = 0',
            [parentId, name],
          ).firstOrNull?['id']
          as String?;

  String relPath(String folderId) => folderId == scratchId
      ? scratchName
      : db.select('SELECT rel_path FROM folders WHERE id = ?', [
              folderId,
            ]).single['rel_path']
            as String;

  /// Untrashed children of [parentId] on Drive named [name].
  Future<int> countOnDrive(String parentId, String name) async =>
      (await raw.list(
        "'$parentId' in parents and trashed = false and name = '$name'",
        'id',
      )).length;

  /// Polls the NFS mount until [relDir] shows [present] and not [absent].
  /// Records the time from now (the service's or upload's vfs/refresh has
  /// already run) and keeps waiting up to 30 s to measure real lag.
  Future<void> seen(
    String label,
    String relDir, {
    String? present,
    String? absent,
  }) async {
    final sw = Stopwatch()..start();
    var ms = -1;
    String? error;
    while (sw.elapsed < const Duration(seconds: 30)) {
      final (names, err) = _ls(relDir);
      error = err;
      // A failed listing proves nothing, absent included.
      if (names != null &&
          (present == null || names.contains(present)) &&
          (absent == null || !names.contains(absent))) {
        ms = sw.elapsedMilliseconds;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    mountChecks.add({
      'check': label,
      'ms': ms,
      'withinLimit': ms >= 0 && ms <= _mountLimitMs,
      if (ms < 0 && error != null) 'error': error,
    });
  }

  /// Lists [relDir] on the mount the way a shell user would.
  (List<String>?, String?) _ls(String relDir) {
    final r = Process.runSync('/bin/ls', ['-1A', p.join(mnt, relDir)]);
    if (r.exitCode != 0) return (null, _redact((r.stderr as String).trim()));
    return (const LineSplitter().convert(r.stdout as String), null);
  }

  /// Lists the folders the mount checks watch, so the NFS client and the
  /// VFS hold the old state and a later check proves a refresh.
  void prime() {
    for (final id in [scratchId, ?ids['folderA']]) {
      _ls(relPath(id));
    }
  }

  Future<OpResult> settle(Future<OpResult> Function() op) async {
    prime();
    final r = await op();
    _check(await r.settled, 'batch settled on Drive (not reverted)');
    await idle();
    return r;
  }

  Future<List<TaskRecord>> _plan(
    List<String> paths,
    String dest,
    UploadConflictResolver resolver,
  ) {
    prime();
    return uploads.plan(paths, dest, resolver);
  }

  Future<void> undo(String expectLabel) async {
    _check(ops.undoLabel == expectLabel, 'undo label $expectLabel');
    prime();
    await ops.undo();
    await idle();
  }

  Future<void> redo(String expectLabel) async {
    _check(ops.redoLabel == expectLabel, 'redo label $expectLabel');
    prime();
    await ops.redo();
    await idle();
  }

  Future<Map<String, dynamic>> probe(String id) =>
      raw.get(id, 'name,parents,trashed,starred');

  Future<bool> isTrashed(String id) async =>
      (await probe(id))['trashed'] == true;

  Future<String> parentOf(String id) async =>
      ((await probe(id))['parents'] as List).single as String;

  // ---------------------------------------------------------------- run

  Future<void> run() async {
    selfCheck(Guard(rootId: 'ROOT', tmpDir: '/tmp/e2e-run'));
    steps.add({'step': 'guard self-check (offline)', 'pass': true, 'ms': 0});

    rootId = (await raw.get('root', 'id'))['id'] as String;
    guard.rootId = rootId;
    final ts = DateTime.now().toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    scratchName =
        '$_scratchPrefix${ts.year}${two(ts.month)}${two(ts.day)}-'
        '${two(ts.hour)}${two(ts.minute)}${two(ts.second)}';

    rootEntriesBefore = _ls('').$1?.length;
    rootBefore = [
      for (final f in await raw.list(
        "'$rootId' in parents and trashed = false",
        'id',
      ))
        f['id'] as String,
    ];

    dbPath = p.join(t, 'e2e.db');
    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': rootId, 'last_full_sync': '1'});
    _build();

    try {
      await _spikes();
      if (scratchId.isEmpty) throw StateError('no scratch folder');
      if (!createOnly) await _steps();
    } finally {
      await _cleanup();
    }
    final failed = [
      for (final s in steps)
        if (s['pass'] != true) s['step'],
    ];
    expect(guard.violations, isEmpty, reason: 'guard violations');
    expect(failed, isEmpty, reason: 'failed steps');
    final slow = [
      for (final c in mountChecks)
        if (c['withinLimit'] != true) c['check'],
    ];
    expect(slow, isEmpty, reason: 'mount checks over ${_mountLimitMs}ms');
  }

  // ---------------------------------------------------------------- spikes

  Future<void> _spikes() async {
    await step('spike: files.create with a pre-generated id', () async {
      final [id] = await api.takeIds(1);
      // The trap finds the folder by this id if the run dies.
      File(p.join(t, 'scratch_id')).writeAsStringSync(id);
      final body = {
        'id': id,
        'name': scratchName,
        'mimeType': _folderMime,
        'parents': [rootId],
      };
      final (s1, j1) = await raw.call(
        'POST',
        'files',
        query: {'fields': 'id'},
        body: body,
      );
      _check(s1 == 200 && j1['id'] == id, 'create returns the given id');
      scratchId = id;
      upsertFolders(db, [
        {
          'id': id,
          'name': scratchName,
          'parent_id': rootId,
          'rel_path': scratchName,
          'in_my_drive': 1,
        },
      ]);
      // The mount's root listing predates the folder: refresh it once, as
      // if the user browsed a folder that already existed. A lookup, not a
      // listing, so no other root names are read.
      Object? refresh;
      try {
        refresh = await rc.call('vfs/refresh', {'recursive': 'false'});
      } on RcException catch (e) {
        refresh = 'error ${e.status}: ${e.message}';
      }
      spikes['rootRefresh'] = {
        'reply': _redact(jsonEncode(refresh))
            .replaceAll(scratchName, '<scratch>'),
        'rootEntriesAfter': _ls('').$1?.length,
        'rootEntriesBeforeCreate': rootEntriesBefore,
      };
      final sw = Stopwatch()..start();
      var ms = -1;
      while (sw.elapsed < const Duration(seconds: 30)) {
        if (_ls(scratchName).$1 != null) {
          ms = sw.elapsedMilliseconds;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      String? direct;
      try {
        Directory(p.join(mnt, scratchName)).listSync();
      } on FileSystemException catch (e) {
        direct = '${e.osError?.message ?? e.message} (${e.osError?.errorCode})';
      }
      spikes['mountReadFromTestProcess'] = {
        'dartDirectListOk': direct == null,
        'dartDirectError': ?direct,
        'childLsOk': ms >= 0,
      };
      mountChecks.add({
        'check': 'scratch folder after root refresh',
        'ms': ms,
        'withinLimit': ms >= 0 && ms <= _mountLimitMs,
      });
      // Same id again, inside scratch (the guard allows one root create).
      final (s2, j2) = await raw.call(
        'POST',
        'files',
        query: {'fields': 'id'},
        body: {
          ...body,
          'name': 'dup-id probe',
          'parents': [id],
        },
      );
      final dupInScratch = await countOnDrive(id, 'dup-id probe');
      // An identical repeat (same id, name, parent), as a replay sends it.
      final [pid] = await api.takeIds(1);
      final probeBody = {
        'id': pid,
        'name': 'id probe',
        'mimeType': _folderMime,
        'parents': [id],
      };
      await raw.call('POST', 'files', query: {'fields': 'id'}, body: probeBody);
      final (s3, j3) = await raw.call(
        'POST',
        'files',
        query: {'fields': 'id'},
        body: probeBody,
      );
      final probes = await countOnDrive(id, 'id probe');
      spikes['createWithPregeneratedId'] = {
        'identicalRepeatStatus': s3,
        'identicalRepeatReason': Raw.reason(j3),
        'identicalRepeatCount': probes,
        'status': s1,
        'returnedIdMatches': j1['id'] == id,
        'duplicateIdStatus': s2,
        'duplicateIdReason': Raw.reason(j2),
        'duplicateIdMessage': _redact(Raw.message(j2)),
        'duplicateCreatedSomething': dupInScratch > 0,
      };
      // Any refusal the client treats as "probe, then done if it exists".
      _check(s2 >= 400 && s2 < 500 && s2 != 429, 'duplicate id refused');
      _check(dupInScratch == 0, 'duplicate id made nothing');
      _check(s3 >= 400 && s3 < 500 && s3 != 429, 'identical repeat refused');
      _check(probes == 1, 'identical repeat made nothing');
      return spikes['createWithPregeneratedId'] as Map<String, Object?>;
    });
    if (scratchId.isEmpty || createOnly) return;

    final src = p.join(t, 'src');
    await step(
      'spike: rc copyfile into <remote>,root_folder_id=<id>:',
      () async {
        _writeSample(p.join(src, 'spike', 'spike.bin'), 2048, 1);
        final dstFs = driveFolderFs(_remote, scratchId);
        final sw = Stopwatch()..start();
        await rc.call('operations/copyfile', {
          'srcFs': p.join(src, 'spike'),
          'srcRemote': 'spike.bin',
          'dstFs': dstFs,
          'dstRemote': 'spike.bin',
        }, const Duration(seconds: 60));
        final st = await rc.call('operations/stat', {
          'fs': dstFs,
          'remote': 'spike.bin',
        });
        final item = st['item'] as Map<String, dynamic>?;
        _check(item != null, 'stat finds the upload');
        final id = item!['ID'] as String;
        _check(await parentOf(id) == scratchId, 'landed in the scratch folder');
        guard.owned.add(id);
        ids['spike'] = id;
        final md5 = (await raw.get(id, 'md5Checksum'))['md5Checksum'];
        spikes['rootFolderIdDestination'] = {
          'copyMs': sw.elapsedMilliseconds,
          'statFindsIt': true,
          'parentIsScratch': true,
          'md5Matches': md5 == _md5(p.join(src, 'spike', 'spike.bin')),
        };
        _check(md5 == _md5(p.join(src, 'spike', 'spike.bin')), 'md5 matches');
        return spikes['rootFolderIdDestination'] as Map<String, Object?>;
      },
    );

    await step(
      'spike: copyfile IgnoreExisting keeps the remote file',
      () async {
        final id = ids['spike']!;
        final before = await raw.get(id, 'md5Checksum,size,modifiedTime');
        // Different content and size, same name.
        _writeSample(p.join(src, 'spike2', 'spike.bin'), 3072, 2);
        final job = await rc.startJob(
          'operations/copyfile',
          {
            'srcFs': p.join(src, 'spike2'),
            'srcRemote': 'spike.bin',
            'dstFs': driveFolderFs(_remote, scratchId),
            'dstRemote': 'spike.bin',
          },
          group: 'e2e/spike',
          config: {'IgnoreExisting': true},
        );
        RcJobStatus? st;
        for (var i = 0; i < 120; i++) {
          st = await rc.jobStatus(job.id);
          if (st?.finished ?? false) break;
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        final after = await raw.get(id, 'md5Checksum,size,modifiedTime');
        final count = await countOnDrive(scratchId, 'spike.bin');
        spikes['ignoreExisting'] = {
          'jobSuccess': st?.success,
          'md5Unchanged': after['md5Checksum'] == before['md5Checksum'],
          'sizeUnchanged': after['size'] == before['size'],
          'modifiedTimeUnchanged':
              after['modifiedTime'] == before['modifiedTime'],
          'sameNameCount': count,
        };
        _check(st?.success ?? false, 'job succeeded');
        _check(after['md5Checksum'] == before['md5Checksum'], 'md5 unchanged');
        _check(count == 1, 'no second file');
        return spikes['ignoreExisting'] as Map<String, Object?>;
      },
    );

    await step('spike: files.copy with a pre-generated id', () async {
      final [cid] = await api.takeIds(1);
      final body = {
        'id': cid,
        'name': 'spike copy.bin',
        'parents': [scratchId],
      };
      final (s1, j1) = await raw.call(
        'POST',
        'files/${ids['spike']}/copy',
        query: {'fields': 'id'},
        body: body,
      );
      final (s2, j2) = await raw.call(
        'POST',
        'files/${ids['spike']}/copy',
        query: {'fields': 'id'},
        body: body,
      );
      final count = await countOnDrive(scratchId, 'spike copy.bin');
      spikes['copyWithPregeneratedId'] = {
        'status': s1,
        'returnedIdMatches': j1['id'] == cid,
        'duplicateIdStatus': s2,
        'duplicateIdReason': Raw.reason(j2),
        'duplicateIdMessage': _redact(Raw.message(j2)),
        'copiesWithThatName': count,
      };
      _check(s1 == 200 && j1['id'] == cid, 'copy returns the given id');
      // Any refusal the client treats as "probe, then done if it exists".
      _check(s2 >= 400 && s2 < 500 && s2 != 429, 'duplicate id refused');
      _check(count == 1, 'one copy');
      return spikes['copyWithPregeneratedId'] as Map<String, Object?>;
    });
  }

  // ---------------------------------------------------------------- steps

  Future<void> _steps() async {
    final src = p.join(t, 'src');
    final scratchRel = scratchName;
    await indexTree();

    await step('new folder (+ undo, redo)', () async {
      final r = await settle(() => ops.newFolder(scratchId, name: 'folder A'));
      final id = r.newIds.single;
      ids['folderA'] = id;
      final pr = await probe(id);
      _check(
        pr['name'] == 'folder A' && (pr['parents'] as List).single == scratchId,
        'on Drive',
      );
      await seen('new folder', scratchRel, present: 'folder A');
      // Replay the createFolder op: the pre-generated id makes it a no-op.
      final opId =
          db.select(
                "SELECT id FROM operations WHERE kind = 'createFolder' "
                "AND json_extract(payload, '\$.batchId') = ?",
                [r.batchId],
              ).single['id']
              as int;
      final s0 = driveClient.statuses.length;
      await api.execute(journal.get(opId));
      final replay = driveClient.statuses.sublist(s0);
      _check(await countOnDrive(scratchId, 'folder A') == 1, 'no duplicate');
      await undo('New Folder');
      _check(await isTrashed(id), 'undo trashes it');
      await seen('undo new folder', scratchRel, absent: 'folder A');
      await redo('New Folder');
      _check(!await isTrashed(id), 'redo restores it');
      await seen('redo new folder', scratchRel, present: 'folder A');
      return {'replayStatuses': replay, 'foldersAfterReplay': 1};
    });

    await step('upload a file', () async {
      final f = p.join(src, 'up', 'sample.txt');
      _writeSample(f, 4096, 3);
      final tasks = await _plan([f], scratchId, (_) async => null);
      _check(tasks.length == 1, 'one task');
      final sw = Stopwatch()..start();
      await awaitTasks(tasks);
      final uploadMs = sw.elapsedMilliseconds;
      await seen('upload file', scratchRel, present: 'sample.txt');
      await indexTree(until: () => idIn(scratchId, 'sample.txt') != null);
      final id = idIn(scratchId, 'sample.txt')!;
      ids['sample'] = id;
      _check(
        (await raw.get(id, 'md5Checksum'))['md5Checksum'] == _md5(f),
        'md5 matches',
      );
      return {'uploadMs': uploadMs, 'bytes': 4096};
    });

    await step('upload a folder', () async {
      final d = p.join(src, 'up', 'sample folder');
      _writeSample(p.join(d, 'notes-1.txt'), 1500, 4);
      _writeSample(p.join(d, 'inner', 'notes-2.txt'), 2500, 5);
      Directory(p.join(d, 'empty')).createSync(recursive: true);
      final tasks = await _plan([d], scratchId, (_) async => null);
      await awaitTasks(tasks);
      await seen('upload folder', scratchRel, present: 'sample folder');
      await indexTree(
        until: () =>
            idIn(scratchId, 'sample folder') != null &&
            idIn(idIn(scratchId, 'sample folder')!, 'empty') != null &&
            idIn(idIn(scratchId, 'sample folder')!, 'inner') != null &&
            idIn(
                  idIn(idIn(scratchId, 'sample folder')!, 'inner')!,
                  'notes-2.txt',
                ) !=
                null,
      );
      final fid = idIn(scratchId, 'sample folder')!;
      ids['sampleFolder'] = fid;
      final n1 = idIn(fid, 'notes-1.txt')!;
      final n2 = idIn(idIn(fid, 'inner')!, 'notes-2.txt')!;
      _check(
        (await raw.get(n1, 'md5Checksum'))['md5Checksum'] ==
                _md5(p.join(d, 'notes-1.txt')) &&
            (await raw.get(n2, 'md5Checksum'))['md5Checksum'] ==
                _md5(p.join(d, 'inner', 'notes-2.txt')),
        'md5s match',
      );
      return {'files': 2, 'emptyDirCreated': true};
    });

    await step('rename a file (+ undo, redo)', () async {
      final id = ids['sample']!;
      await settle(() => ops.rename(id, 'renamed.txt'));
      _check((await probe(id))['name'] == 'renamed.txt', 'on Drive');
      await seen(
        'rename',
        scratchRel,
        present: 'renamed.txt',
        absent: 'sample.txt',
      );
      await undo('Rename');
      _check((await probe(id))['name'] == 'sample.txt', 'undo');
      await seen(
        'undo rename',
        scratchRel,
        present: 'sample.txt',
        absent: 'renamed.txt',
      );
      await redo('Rename');
      _check((await probe(id))['name'] == 'renamed.txt', 'redo');
      await seen(
        'redo rename',
        scratchRel,
        present: 'renamed.txt',
        absent: 'sample.txt',
      );
      return null;
    });

    await step('rename a folder (+ undo, redo)', () async {
      final id = ids['folderA']!;
      await settle(() => ops.rename(id, 'folder B'));
      _check((await probe(id))['name'] == 'folder B', 'on Drive');
      await seen(
        'rename folder',
        scratchRel,
        present: 'folder B',
        absent: 'folder A',
      );
      await undo('Rename');
      _check((await probe(id))['name'] == 'folder A', 'undo');
      await seen(
        'undo rename folder',
        scratchRel,
        present: 'folder A',
        absent: 'folder B',
      );
      await redo('Rename');
      _check((await probe(id))['name'] == 'folder B', 'redo');
      await seen(
        'redo rename folder',
        scratchRel,
        present: 'folder B',
        absent: 'folder A',
      );
      // Sync's part: paths under the renamed folder.
      await indexTree();
      return null;
    });

    await step('move a file (+ undo, redo)', () async {
      final id = ids['sample']!, dest = ids['folderA']!;
      final destRel = relPath(dest);
      await settle(() => ops.move([id], dest));
      _check(await parentOf(id) == dest, 'on Drive');
      await seen('move: in destination', destRel, present: 'renamed.txt');
      await seen('move: gone from source', scratchRel, absent: 'renamed.txt');
      await undo('Move');
      _check(await parentOf(id) == scratchId, 'undo');
      await seen('undo move', scratchRel, present: 'renamed.txt');
      await redo('Move');
      _check(await parentOf(id) == dest, 'redo');
      await seen('redo move', destRel, present: 'renamed.txt');
      await indexTree();
      return null;
    });

    await step('copy a file (+ replay, undo, redo)', () async {
      final r = await settle(
        () => ops.copy([ids['sample']!], destFolderId: scratchId),
      );
      final cid = r.newIds.single;
      ids['copy'] = cid;
      _check(await parentOf(cid) == scratchId, 'on Drive');
      await seen('copy', scratchRel, present: 'renamed.txt');
      // Replay the same op: the pre-generated id makes it a no-op.
      final opId =
          db.select(
                "SELECT id FROM operations WHERE kind = 'copy' AND json_extract(payload, '\$.batchId') = ?",
                [r.batchId],
              ).single['id']
              as int;
      final before = driveClient.statuses.length;
      await api.execute(journal.get(opId));
      final replayStatus = driveClient.statuses.sublist(before);
      final count = await countOnDrive(scratchId, 'renamed.txt');
      _check(count == 1, 'replay made no duplicate');
      await undo('Copy');
      _check(await isTrashed(cid), 'undo trashes the copy');
      await seen('undo copy', scratchRel, absent: 'renamed.txt');
      await redo('Copy');
      _check(!await isTrashed(cid), 'redo restores the copy');
      await seen('redo copy', scratchRel, present: 'renamed.txt');
      await indexTree();
      return {'replayStatuses': replayStatus, 'copiesAfterReplay': count};
    });

    await step('star and unstar (+ undo, redo)', () async {
      final id = ids['sample']!;
      await settle(() => ops.star([id], true));
      _check((await probe(id))['starred'] == true, 'starred');
      await undo('Star');
      _check((await probe(id))['starred'] == false, 'undo');
      await redo('Star');
      _check((await probe(id))['starred'] == true, 'redo');
      await settle(() => ops.star([id], false));
      _check((await probe(id))['starred'] == false, 'unstarred');
      return null;
    });

    await step('trash and restore (+ undo, redo of each)', () async {
      final id = ids['copy']!;
      await settle(() => ops.trash([id]));
      _check(await isTrashed(id), 'trashed');
      await seen('trash', scratchRel, absent: 'renamed.txt');
      await undo('Move to Trash');
      _check(!await isTrashed(id), 'undo trash');
      await seen('undo trash', scratchRel, present: 'renamed.txt');
      await redo('Move to Trash');
      _check(await isTrashed(id), 'redo trash');
      await seen('redo trash', scratchRel, absent: 'renamed.txt');
      await settle(() => ops.restore([id]));
      _check(!await isTrashed(id), 'restored');
      await seen('restore', scratchRel, present: 'renamed.txt');
      await undo('Restore');
      _check(await isTrashed(id), 'undo restore');
      await seen('undo restore', scratchRel, absent: 'renamed.txt');
      await redo('Restore');
      _check(!await isTrashed(id), 'redo restore');
      await seen('redo restore', scratchRel, present: 'renamed.txt');
      await indexTree();
      return null;
    });

    await step('crash before the Drive call, then recover (replay)', () async {
      final id = ids['copy']!;
      driveClient.holdWrites = Completer<void>(); // never released
      final held = driveClient.held.future;
      await ops.rename(id, 'crash-renamed.txt');
      await held.timeout(const Duration(seconds: 30));
      final opId = journal.maxId();
      _check(
        journal.get(opId).state == OpState.appliedLocal,
        'applied locally',
      );
      _check(
        (await probe(id))['name'] == 'renamed.txt',
        'Drive not changed yet',
      );
      _crashAndRelaunch();
      _check(ops.pendingIds.contains(id), 'relaunch holds the unfinished id');
      await ops.recoverAtLaunch();
      await idle();
      _check(journal.get(opId).state == OpState.done, 'op done after recovery');
      _check((await probe(id))['name'] == 'crash-renamed.txt', 'Drive has it');
      await seen('recovered rename', scratchRel, present: 'crash-renamed.txt');
      return {'path': 'replay'};
    });

    await step(
      'crash after the Drive call, then recover (no duplicate)',
      () async {
        final dest = ids['folderA']!;
        final hang = driveClient.hangAfterSend = Completer<void>();
        await ops.copy([ids['sample']!]);
        await hang.future.timeout(const Duration(seconds: 30));
        final opId = journal.maxId();
        final op = journal.get(opId);
        _check(op.state == OpState.appliedLocal, 'not recorded as done');
        final newId = op.newId!;
        _crashAndRelaunch();
        final writesBefore = guard.writes.length;
        await ops.recoverAtLaunch();
        await idle();
        _check(
          journal.get(opId).state == OpState.done,
          'recovery completed it',
        );
        _check(guard.writes.length == writesBefore, 'recovery sent no write');
        final name = (await probe(newId))['name'] as String;
        final count = await countOnDrive(dest, name);
        _check(count == 1, 'exactly one copy');
        // An explicit replay of the landed copy answers 409 and is a no-op.
        final s0 = driveClient.statuses.length;
        await api.execute(journal.get(opId));
        final replay = driveClient.statuses.sublist(s0);
        _check(await countOnDrive(dest, name) == 1, 'replay made no duplicate');
        await seen('recovered copy', relPath(dest), present: name);
        await indexTree();
        return {'path': 'completed by probe', 'replayStatuses': replay};
      },
    );

    await step(
      'replace on a move conflict trashes the existing item',
      () async {
        final a = ids['folderA']!;
        final f1 = p.join(src, 'dup1', 'dup.txt'),
            f2 = p.join(src, 'dup2', 'dup.txt');
        _writeSample(f1, 1000, 6);
        _writeSample(f2, 1100, 7);
        await awaitTasks([
          ...await _plan([f1], scratchId, (_) async => null),
          ...await _plan([f2], a, (_) async => null),
        ]);
        await indexTree(
          until: () =>
              idIn(scratchId, 'dup.txt') != null && idIn(a, 'dup.txt') != null,
        );
        final existing = idIn(scratchId, 'dup.txt')!,
            incoming = idIn(a, 'dup.txt')!;
        var asked = 0;
        await settle(
          () => ops.move(
            [incoming],
            scratchId,
            onConflict: (c) async {
              asked++;
              return const ConflictResolution(action: ConflictAction.replace);
            },
          ),
        );
        final old = await probe(existing); // trashed, never 404
        _check(old['trashed'] == true, 'existing item trashed');
        _check(await parentOf(incoming) == scratchId, 'incoming moved in');
        _check(await countOnDrive(scratchId, 'dup.txt') == 1, 'one dup.txt');
        await seen('replace move', relPath(a), absent: 'dup.txt');
        await indexTree();
        ids['dup'] = incoming;
        return {'conflictsAsked': asked};
      },
    );

    await step(
      'replace on an upload conflict trashes the existing item',
      () async {
        final existing = ids['dup']!;
        final f3 = p.join(src, 'dup3', 'dup.txt');
        _writeSample(f3, 1200, 8);
        var asked = 0;
        final tasks = await _plan([f3], scratchId, (c) async {
          asked++;
          return const UploadConflictResolution(
            action: UploadConflictAction.replace,
          );
        });
        await awaitTasks(tasks);
        _check(await isTrashed(existing), 'existing item trashed');
        final live = await raw.list(
          "'$scratchId' in parents and trashed = false and name = 'dup.txt'",
          'id,md5Checksum',
        );
        _check(live.length == 1, 'one dup.txt');
        _check(live.single['md5Checksum'] == _md5(f3), 'new content');
        await indexTree();
        return {'conflictsAsked': asked};
      },
    );

    await step('folder download into a temp dir', () async {
      final fid = ids['sampleFolder']!;
      final task = uploads.downloadFolder(
        SubfolderCard(
          id: fid,
          name: 'sample folder',
          relPath: relPath(fid),
          videoCount: 0,
        ),
      );
      await awaitTasks([task]);
      final got = p.join(t, 'Downloads', 'sample folder');
      final want = p.join(src, 'up', 'sample folder');
      for (final rel in ['notes-1.txt', p.join('inner', 'notes-2.txt')]) {
        _check(_md5(p.join(got, rel)) == _md5(p.join(want, rel)), 'md5 $rel');
      }
      _check(Directory(p.join(got, 'empty')).existsSync(), 'empty dir');
      return {'files': 2};
    });

    await step('permissions and webViewLink (read only)', () async {
      final perms = await api.permissions(scratchId);
      final link = await api.webViewLink(scratchId);
      _check(perms.any((e) => e.role == 'owner'), 'owner listed');
      _check(
        link != null && Uri.parse(link).host == 'drive.google.com',
        'link',
      );
      return {
        'permissions': perms.length,
        'ownerListed': true,
        'anyoneWithLink': perms.any((e) => e.type == 'anyone'),
        'webViewLinkHost': Uri.parse(link!).host,
      };
    });
  }

  // ---------------------------------------------------------------- cleanup

  Future<void> _cleanup() async {
    Map<String, Object?> cleanup = {'trashed': false};
    if (scratchId.isNotEmpty && !(createOnly && skipTrash)) {
      try {
        final (s, _) = await raw.call(
          'PATCH',
          'files/$scratchId',
          query: {'fields': 'id'},
          body: {'trashed': true},
        );
        final after = await raw.get(scratchId, 'trashed,explicitlyTrashed');
        cleanup = {
          'status': s,
          'trashed': after['trashed'] == true,
          'explicitlyTrashed': after['explicitlyTrashed'] == true,
        };
        if (after['trashed'] == true) {
          File(p.join(t, 'scratch_trashed')).writeAsStringSync('run');
        }
      } catch (e) {
        cleanup = {'trashed': false, 'error': _redact(e)};
      }
    }
    Map<String, Object?> root = {};
    try {
      final after = {
        for (final f in await raw.list(
          "'$rootId' in parents and trashed = false",
          'id',
        ))
          f['id'] as String,
      }..remove(scratchId);
      final before = {...rootBefore}..remove(scratchId);
      root = {
        'before': before.length,
        'after': after.length,
        'sameIds': after.length == before.length && after.containsAll(before),
      };
    } catch (e) {
      root = {'error': _redact(e)};
    }
    _flush({
      'cleanup': cleanup,
      'myDriveRoot': root,
      'guard': {
        'violations': guard.violations.length,
        'driveWrites': guard.writes.length,
        'ownedItems': guard.owned.length,
        'rootCreates': guard.rootCreates,
      },
    });
    stdout.writeln('E2E_CLEANUP ${jsonEncode(cleanup)} ${jsonEncode(root)}');
    _check(cleanup['trashed'] == true, 'scratch folder in Trash');
  }
}
