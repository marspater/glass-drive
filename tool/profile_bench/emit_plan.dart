// Prints stream_bench plan text from the RcloneProfile presets, so the bench
// cannot drift from the app. Offline: reads no settings, touches no network.
//
//   dart tool/profile_bench/emit_plan.dart            full plan (default)
//   dart tool/profile_bench/emit_plan.dart flags <profile>   one flag line
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';

const _names = <RcloneProfile, String>{
  RcloneProfile.balanced: 'balanced',
  RcloneProfile.performance: 'performance',
  RcloneProfile.lowResource: 'low_resource',
  RcloneProfile.limitedBandwidth: 'limited_bandwidth',
};

/// The tunable flags of [p]. Mount-only flags (addr, config, rc, dir-cache)
/// are left to run_bench.sh; the log level is dropped because the bench
/// always runs DEBUG.
String flagsOf(RcloneProfile p) {
  final s = p.applyTo(RcloneBackendSettings.defaults(homeDir: '/'));
  return <String>[
    '--vfs-cache-max-size ${s.vfsCacheMaxSize}',
    '--vfs-cache-max-age ${s.vfsCacheMaxAge}',
    '--vfs-read-chunk-size ${s.vfsReadChunkSize}',
    '--vfs-read-chunk-size-limit ${s.vfsReadChunkSizeLimit}',
    '--vfs-read-ahead ${s.vfsReadAhead}',
    '--buffer-size ${s.bufferSize}',
    '--multi-thread-streams ${s.multiThreadStreams}',
    if (s.bwLimit.isNotEmpty) '--bwlimit ${s.bwLimit}',
    ...s.networkFlags.where((f) => !f.startsWith('--log-level')),
  ].join(' ');
}

void main(List<String> args) {
  if (args.isNotEmpty && args.first == 'flags') {
    final p = _names.entries.where((e) => e.value == args.elementAtOrNull(1));
    if (p.isEmpty) {
      stderr.writeln(
        'usage: emit_plan.dart flags <${_names.values.join('|')}>',
      );
      exitCode = 64;
      return;
    }
    stdout.writeln(flagsOf(p.first.key));
    return;
  }
  for (final e in _names.entries) {
    stdout.writeln('profile ${e.value} ${flagsOf(e.key)}');
  }
  stdout.writeln();
  // Interleaved by the runner: rep 1 of every line, then rep 2, ...
  for (final n in _names.values) {
    stdout.writeln('raw $n nfs V1,V4 3');
  }
  for (final n in _names.values) {
    stdout.writeln('seq $n nfs V4 3 10');
  }
  for (final n in _names.values) {
    stdout.writeln('dl $n nfs V1 3');
  }
}
