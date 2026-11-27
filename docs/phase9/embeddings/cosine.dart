// ignore_for_file: avoid_print
// Brute-force top-k cosine over unit vectors: synthetic, or real ones from fp.bin (arg 2) (contiguous Float32List), plus 64-bit hamming scan.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

void main(List<String> a) {
  final dim = int.parse(a.isEmpty ? '768' : a[0]);
  final real = a.length > 1
      ? File(a[1]).readAsBytesSync().buffer.asFloat32List()
      : null;
  final n = real == null ? 5000 : real.length ~/ dim;
  final r = Random(1);
  final m = real ?? Float32List(n * dim);
  for (var i = 0; real == null && i < n; i++) {
    var s = 0.0;
    for (var j = 0; j < dim; j++) {
      final v = r.nextDouble() * 2 - 1;
      m[i * dim + j] = v;
      s += v * v;
    }
    s = sqrt(s);
    for (var j = 0; j < dim; j++) {
      m[i * dim + j] /= s;
    }
  }
  double query(int qi) {
    final sw = Stopwatch()..start();
    final scores = Float32List(n);
    final q = Float32List.sublistView(m, qi * dim, qi * dim + dim);
    for (var i = 0; i < n; i++) {
      var d = 0.0;
      final o = i * dim;
      for (var j = 0; j < dim; j++) {
        d += q[j] * m[o + j];
      }
      scores[i] = d;
    }
    final idx = List<int>.generate(n, (i) => i)
      ..sort((x, y) => scores[y].compareTo(scores[x]));
    assert(scores[idx.first] >= scores[qi] - 1e-5); // self is (tied) best match
    return sw.elapsedMicroseconds / 1000;
  }

  for (var i = 0; i < 5; i++) {
    query(i);
  } // JIT warm-up
  final t = [for (var i = 0; i < 20; i++) query(100 + i)]..sort();
  print(
    'dim $dim n $n bytes ${m.lengthInBytes} one query median ${t[10].toStringAsFixed(2)} ms max ${t.last.toStringAsFixed(2)} ms',
  );
  // all-pairs (cluster/"find all similar") estimate = n queries
  final sw = Stopwatch()..start();
  for (var i = 0; i < 200; i++) {
    query(i);
  }
  print(
    'all-pairs estimate ${(sw.elapsedMilliseconds / 200 * n / 1000).toStringAsFixed(1)} s',
  );
  final h = Int64List.fromList([
    for (var i = 0; i < n; i++) r.nextInt(1 << 32) << 32 | r.nextInt(1 << 32),
  ]);
  final sw2 = Stopwatch()..start();
  var c = 0;
  for (var k = 0; k < 100; k++) {
    for (var i = 0; i < n; i++) {
      var x = h[k] ^ h[i];
      var b = 0;
      while (x != 0) {
        x &= x - 1;
        b++;
      }
      if (b <= 10) {
        c++;
      }
    }
  }
  print(
    'hamming scan one query ${(sw2.elapsedMicroseconds / 100 / 1000).toStringAsFixed(3)} ms (hits $c)',
  );
}
