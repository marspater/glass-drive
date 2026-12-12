import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/video_stream_prewarmer.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _isoBox(String fourcc, int totalSize) {
  assert(fourcc.length == 4);
  assert(totalSize >= 8);
  final buf = Uint8List(totalSize);
  final view = ByteData.sublistView(buf);
  view.setUint32(0, totalSize);
  for (var i = 0; i < 4; i++) {
    buf[4 + i] = fourcc.codeUnitAt(i);
  }
  return buf;
}

Uint8List _concat(List<Uint8List> parts) {
  final total = parts.fold<int>(0, (sum, p) => sum + p.length);
  final out = Uint8List(total);
  var offset = 0;
  for (final p in parts) {
    out.setRange(offset, offset + p.length, p);
    offset += p.length;
  }
  return out;
}

DriveFile _video(String id, String relPath, {int size = 1024 * 1024}) =>
    DriveFile(
      id: id,
      name: relPath.split('/').last,
      mimeType: 'video/mp4',
      size: size,
      modifiedTime: '2026-12-01T10:00:00Z',
      createdTime: '2026-12-01T10:00:00Z',
      parentId: 'root',
      relPath: relPath,
      inMyDrive: true,
      width: 1920,
      height: 1080,
      durationMs: 60000,
      thumbStatus: 'ok',
      lastOpened: 0,
    );

DriveFile _file(String id, String relPath, String mime, int size) =>
    _video(id, relPath, size: size).copyWith(mimeType: mime);

const _png = 'a.png';
const _jpg = 'a.jpg';

void main() {
  group('classifyMediaHeader', () {
    test('detects faststart MP4 when moov precedes mdat', () {
      final bytes = _concat(<Uint8List>[
        _isoBox('ftyp', 24),
        _isoBox('moov', 64),
        _isoBox('mdat', 128),
      ]);
      expect(classifyMediaHeader(bytes), MediaBoxLayout.fastStart);
    });

    test('detects index-at-end MP4 when mdat precedes moov', () {
      final bytes = _concat(<Uint8List>[
        _isoBox('ftyp', 24),
        _isoBox('free', 16),
        _isoBox('mdat', 128),
      ]);
      expect(classifyMediaHeader(bytes), MediaBoxLayout.indexAtEnd);
    });

    test('detects index-at-end for 64-bit extended size box before mdat', () {
      final ftyp = _isoBox('ftyp', 24);
      // Extended-size free box (size32 == 1, 64-bit size == 32).
      final extFree = Uint8List(32);
      final view = ByteData.sublistView(extFree);
      view.setUint32(0, 1);
      extFree.setRange(4, 8, 'free'.codeUnits);
      view.setUint32(8, 0);
      view.setUint32(12, 32);
      final mdat = _isoBox('mdat', 64);
      expect(
        classifyMediaHeader(_concat(<Uint8List>[ftyp, extFree, mdat])),
        MediaBoxLayout.indexAtEnd,
      );
    });

    test('detects Matroska / WebM EBML header as indexAtEnd', () {
      final mkv = Uint8List(32);
      mkv[0] = 0x1A;
      mkv[1] = 0x45;
      mkv[2] = 0xDF;
      mkv[3] = 0xA3;
      expect(classifyMediaHeader(mkv), MediaBoxLayout.indexAtEnd);
    });

    test('returns unknown for non-media or too-short buffers', () {
      expect(classifyMediaHeader(Uint8List(4)), MediaBoxLayout.unknown);
      expect(
        classifyMediaHeader(Uint8List.fromList('hello world!!'.codeUnits)),
        MediaBoxLayout.unknown,
      );
    });
  });

  group('prewarmVideoPathSync', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('glass_prewarm_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('reads only headBytes for faststart MP4', () async {
      final file = File('${tempDir.path}/faststart.mp4');
      final payload = Uint8List(256 * 1024);
      final header = _concat(<Uint8List>[
        _isoBox('ftyp', 24),
        _isoBox('moov', 128),
        _isoBox('mdat', 64),
      ]);
      payload.setRange(0, header.length, header);
      await file.writeAsBytes(payload);

      final outcome = prewarmVideoPathSync(
        tempDir.path,
        'faststart.mp4',
        headBytes: 16 * 1024,
        tailBytes: 32 * 1024,
      );
      expect(outcome.warmed, isTrue);
      expect(outcome.layout, MediaBoxLayout.fastStart);
      expect(outcome.bytesRead, 16 * 1024);
    });

    test('reads headBytes and tailBytes for index-at-end MP4', () async {
      final file = File('${tempDir.path}/moov_end.mp4');
      final payload = Uint8List(256 * 1024);
      final header = _concat(<Uint8List>[
        _isoBox('ftyp', 24),
        _isoBox('mdat', 64),
      ]);
      payload.setRange(0, header.length, header);
      await file.writeAsBytes(payload);

      final outcome = prewarmVideoPathSync(
        tempDir.path,
        'moov_end.mp4',
        headBytes: 16 * 1024,
        tailBytes: 32 * 1024,
      );
      expect(outcome.warmed, isTrue);
      expect(outcome.layout, MediaBoxLayout.indexAtEnd);
      expect(outcome.bytesRead, 16 * 1024 + 32 * 1024);
    });

    test(
      'handles files smaller than headBytes without double-reading',
      () async {
        final file = File('${tempDir.path}/tiny.mkv');
        final payload = Uint8List(2048);
        payload[0] = 0x1A;
        payload[1] = 0x45;
        payload[2] = 0xDF;
        payload[3] = 0xA3;
        await file.writeAsBytes(payload);

        final outcome = prewarmVideoPathSync(
          tempDir.path,
          'tiny.mkv',
          headBytes: 16 * 1024,
          tailBytes: 32 * 1024,
        );
        expect(outcome.warmed, isTrue);
        expect(outcome.layout, MediaBoxLayout.indexAtEnd);
        expect(outcome.bytesRead, 2048);
      },
    );

    test('returns warmed=false for missing file', () {
      final outcome = prewarmVideoPathSync(tempDir.path, 'missing.mp4');
      expect(outcome.warmed, isFalse);
      expect(outcome.bytesRead, 0);
    });
  });

  group('VideoStreamPrewarmer', () {
    test('debounces rapid selections and deduplicates via LRU cache', () async {
      final calls = <String>[];
      final prewarmer = VideoStreamPrewarmer(
        debounce: const Duration(milliseconds: 20),
        maxRemembered: 2,
        enabledOverride: true,
        runnerOverride: (mountDir, relPath, _) async {
          calls.add('$mountDir/$relPath');
          return (
            warmed: true,
            layout: MediaBoxLayout.fastStart,
            bytesRead: 65536,
          );
        },
      );
      addTearDown(prewarmer.dispose);

      // Rapidly select 3 videos: only the final one should warm after debounce.
      prewarmer.schedule(video: _video('1', 'a.mp4'), mountDir: '/mnt');
      prewarmer.schedule(video: _video('2', 'b.mp4'), mountDir: '/mnt');
      prewarmer.schedule(video: _video('3', 'c.mp4'), mountDir: '/mnt');

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(calls, <String>['/mnt/c.mp4']);

      // Re-selecting the same video hits the LRU cache (no extra runner call).
      prewarmer.schedule(video: _video('3', 'c.mp4'), mountDir: '/mnt');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(calls, <String>['/mnt/c.mp4']);

      // Clearing cache allows re-warming (e.g. after VFS cache clear or remount).
      prewarmer.clearCache();
      prewarmer.schedule(video: _video('3', 'c.mp4'), mountDir: '/mnt');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(calls, <String>['/mnt/c.mp4', '/mnt/c.mp4']);
    });

    test(
      'coalesces single-flight pending work and ignores non-mounted files',
      () async {
        final firstGate = Completer<void>();
        final calls = <String>[];
        final prewarmer = VideoStreamPrewarmer(
          debounce: const Duration(milliseconds: 10),
          enabledOverride: true,
          runnerOverride: (mountDir, relPath, _) async {
            calls.add(relPath);
            if (calls.length == 1) {
              await firstGate.future;
            }
            return (
              warmed: true,
              layout: MediaBoxLayout.indexAtEnd,
              bytesRead: 1024,
            );
          },
        );
        addTearDown(prewarmer.dispose);

        // Non-MyDrive (shared web-only) video must be skipped.
        const webOnly = DriveFile(
          id: 'web',
          name: 'shared.mp4',
          mimeType: 'video/mp4',
          size: 1000,
          modifiedTime: '2026-12-01T10:00:00Z',
          createdTime: '2026-12-01T10:00:00Z',
          parentId: 'root',
          relPath: 'shared.mp4',
          inMyDrive: false,
          width: 1920,
          height: 1080,
          durationMs: 60000,
          thumbStatus: 'ok',
          lastOpened: 0,
        );
        prewarmer.schedule(video: webOnly, mountDir: '/mnt');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(calls, isEmpty);

        // Start first in-flight prewarm.
        prewarmer.schedule(video: _video('1', 'first.mp4'), mountDir: '/mnt');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(calls, <String>['first.mp4']);

        // While first is in flight, queue two more; only the newest should run.
        prewarmer.schedule(video: _video('2', 'skipped.mp4'), mountDir: '/mnt');
        await Future<void>.delayed(const Duration(milliseconds: 25));
        prewarmer.schedule(video: _video('3', 'latest.mp4'), mountDir: '/mnt');
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(calls, <String>['first.mp4']);

        firstGate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(calls, <String>['first.mp4', 'latest.mp4']);
      },
    );

    test('dispose cancels pending timer cleanly', () async {
      var ran = false;
      final prewarmer = VideoStreamPrewarmer(
        debounce: const Duration(milliseconds: 30),
        enabledOverride: true,
        runnerOverride: (_, _, _) async {
          ran = true;
          return (warmed: true, layout: MediaBoxLayout.fastStart, bytesRead: 1);
        },
      );
      prewarmer.schedule(video: _video('1', 'a.mp4'), mountDir: '/mnt');
      prewarmer.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(ran, isFalse);
    });

    test(
      'selecting an already-warmed video cancels a pending cold timer',
      () async {
        final calls = <String>[];
        final prewarmer = VideoStreamPrewarmer(
          debounce: const Duration(milliseconds: 45),
          enabledOverride: true,
          runnerOverride: (_, relPath, _) async {
            calls.add(relPath);
            return (
              warmed: true,
              layout: MediaBoxLayout.fastStart,
              bytesRead: 1024,
            );
          },
        );
        addTearDown(prewarmer.dispose);

        // Warm video B first.
        prewarmer.schedule(video: _video('b', 'warm.mp4'), mountDir: '/m');
        await Future<void>.delayed(const Duration(milliseconds: 70));
        expect(calls, <String>['warm.mp4']);

        // Schedule cold video A, then immediately switch to already-warmed B.
        prewarmer.schedule(video: _video('a', 'cold.mp4'), mountDir: '/m');
        prewarmer.schedule(video: _video('b', 'warm.mp4'), mountDir: '/m');
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(calls, <String>['warm.mp4']);
      },
    );

    test(
      'timed-out worker holds single-flight slot until underlying read exits',
      () async {
        final stalled = Completer<PrewarmOutcome>();
        final calls = <String>[];
        final prewarmer = VideoStreamPrewarmer(
          debounce: const Duration(milliseconds: 5),
          timeout: const Duration(milliseconds: 25),
          enabledOverride: true,
          runnerOverride: (_, relPath, _) {
            calls.add(relPath);
            if (relPath == 'stalled.mp4') return stalled.future;
            return Future<PrewarmOutcome>.value((
              warmed: true,
              layout: MediaBoxLayout.fastStart,
              bytesRead: 1024,
            ));
          },
        );
        addTearDown(prewarmer.dispose);

        prewarmer.schedule(video: _video('s', 'stalled.mp4'), mountDir: '/m');
        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(calls, <String>['stalled.mp4']);

        // Timeout fired, but stalled.mp4's worker is still running: next video
        // must wait instead of piling up a second concurrent worker.
        prewarmer.schedule(video: _video('n', 'next.mp4'), mountDir: '/m');
        await Future<void>.delayed(const Duration(milliseconds: 35));
        expect(calls, <String>['stalled.mp4']);

        stalled.complete((
          warmed: false,
          layout: MediaBoxLayout.unknown,
          bytesRead: 0,
        ));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(calls, <String>['stalled.mp4', 'next.mp4']);
      },
    );

    test('clearCache during in-flight prewarm ignores stale completion', () async {
      final gate = Completer<PrewarmOutcome>();
      var calls = 0;
      final prewarmer = VideoStreamPrewarmer(
        debounce: const Duration(milliseconds: 5),
        enabledOverride: true,
        runnerOverride: (_, _, _) {
          calls++;
          if (calls == 1) return gate.future;
          return Future<PrewarmOutcome>.value((
            warmed: true,
            layout: MediaBoxLayout.fastStart,
            bytesRead: 1024,
          ));
        },
      );
      addTearDown(prewarmer.dispose);

      final vid = _video('v1', 'clip.mp4');
      prewarmer.schedule(video: vid, mountDir: '/m');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls, 1);

      // Clear cache while first prewarm is still running, then finish it.
      prewarmer.clearCache();
      gate.complete((
        warmed: true,
        layout: MediaBoxLayout.fastStart,
        bytesRead: 1024,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Re-scheduling must run a fresh prewarm rather than trusting stale key.
      prewarmer.schedule(video: vid, mountDir: '/m');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(calls, 2);
    });

    test(
      'dispatches pictures up to the cap as images, the rest as folders',
      () async {
        final calls = <(String, PrewarmKind)>[];
        final prewarmer = VideoStreamPrewarmer(
          debounce: const Duration(milliseconds: 5),
          enabledOverride: true,
          runnerOverride: (_, relPath, kind) async {
            calls.add((relPath, kind));
            return (warmed: true, layout: MediaBoxLayout.unknown, bytesRead: 1);
          },
        );
        addTearDown(prewarmer.dispose);

        Future<void> select(DriveFile f) async {
          prewarmer.schedule(video: f, mountDir: '/m');
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }

        final pdf = _file('d', 'doc.pdf', 'application/pdf', 1024);
        await select(_file('i', _jpg, 'image/jpeg', imagePrewarmMaxBytes));
        await select(
          _file('j', 'big.jpg', 'image/jpeg', imagePrewarmMaxBytes + 1),
        );
        await select(pdf);
        // A folder listing is never remembered: the same file lists again.
        await select(pdf);
        expect(calls, <(String, PrewarmKind)>[
          (_jpg, PrewarmKind.image),
          ('big.jpg', PrewarmKind.directory),
          ('doc.pdf', PrewarmKind.directory),
          ('doc.pdf', PrewarmKind.directory),
        ]);
      },
    );

    test('a queued selection keeps its own kind', () async {
      final gate = Completer<PrewarmOutcome>();
      final calls = <(String, PrewarmKind)>[];
      final prewarmer = VideoStreamPrewarmer(
        debounce: const Duration(milliseconds: 5),
        enabledOverride: true,
        runnerOverride: (_, relPath, kind) {
          calls.add((relPath, kind));
          if (calls.length == 1) return gate.future;
          return Future<PrewarmOutcome>.value((
            warmed: true,
            layout: MediaBoxLayout.unknown,
            bytesRead: 1,
          ));
        },
      );
      addTearDown(prewarmer.dispose);

      prewarmer.schedule(video: _video('v', 'clip.mp4'), mountDir: '/m');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      prewarmer.schedule(
        video: _file('i', _jpg, 'image/jpeg', 1024),
        mountDir: '/m',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls, <(String, PrewarmKind)>[('clip.mp4', PrewarmKind.video)]);

      gate.complete((
        warmed: true,
        layout: MediaBoxLayout.fastStart,
        bytesRead: 1,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls, <(String, PrewarmKind)>[
        ('clip.mp4', PrewarmKind.video),
        (_jpg, PrewarmKind.image),
      ]);
    });

    test('prewarmImagePathSync reads the whole picture', () async {
      final dir = await Directory.systemTemp.createTemp('glass_prewarm_img_');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/$_png').writeAsBytes(Uint8List(2500000));
      final outcome = prewarmImagePathSync(dir.path, _png);
      expect(outcome.warmed, isTrue);
      expect(outcome.bytesRead, 2500000);
    });

    test('prewarmImagePathSync skips a file that grew past the cap', () async {
      final dir = await Directory.systemTemp.createTemp('glass_prewarm_img_');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/$_png').writeAsBytes(Uint8List(4096));
      final outcome = prewarmImagePathSync(dir.path, _png, maxBytes: 4095);
      expect(outcome.warmed, isFalse);
      expect(outcome.bytesRead, 0);
    });

    test('warmParentDirSync reports whether the listing succeeded', () async {
      final dir = await Directory.systemTemp.createTemp('glass_prewarm_dir_');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/$_png').writeAsBytes(Uint8List(1));
      expect(warmParentDirSync(dir.path, _png), isTrue);
      expect(warmParentDirSync(dir.path, 'gone/$_png'), isFalse);
    });

    test('warmParentDirSync reports a folder it cannot list', () async {
      final dir = await Directory.systemTemp.createTemp('glass_prewarm_dir_');
      final sub = Directory('${dir.path}/locked')..createSync();
      File('${sub.path}/$_png').writeAsBytesSync(Uint8List(1));
      // Search but no read: the file resolves, the listing fails.
      await Process.run('chmod', ['311', sub.path]);
      addTearDown(() async {
        await Process.run('chmod', ['755', sub.path]);
        await dir.delete(recursive: true);
      });
      expect(warmParentDirSync(dir.path, 'locked/$_png'), isFalse);
    });

    test('prewarmSync warms by kind', () async {
      final dir = await Directory.systemTemp.createTemp('glass_prewarm_kind_');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/$_png').writeAsBytes(Uint8List(3000));
      await File('${dir.path}/b.mp4').writeAsBytes(Uint8List(100));
      await File('${dir.path}/c.pdf').writeAsBytes(Uint8List(1));

      final image = prewarmSync(dir.path, _png, PrewarmKind.image);
      expect(image.warmed, isTrue);
      expect(image.bytesRead, 3000);

      final video = prewarmSync(dir.path, 'b.mp4', PrewarmKind.video);
      expect(video.warmed, isTrue);
      expect(video.bytesRead, 100);

      expect(
        prewarmSync(dir.path, 'c.pdf', PrewarmKind.directory).warmed,
        isTrue,
      );
      expect(
        prewarmSync(dir.path, 'gone/c.pdf', PrewarmKind.directory).warmed,
        isFalse,
      );
    });
  });
}
