import 'package:drive_glass/core/models/drive_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// [formatBytes] prints the unit a reader expects: a value that rounds up to
/// a whole 1024 moves to the next unit, and 100 or more drops the decimal.
void main() {
  const kb = 1024;
  const mb = kb * 1024;
  const gb = mb * 1024;
  const tb = gb * 1024;

  test('bytes show no decimals', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(1023), '1023 B');
  });

  test('a value that rounds up to 1024 moves to the next unit', () {
    expect(formatBytes(kb), '1.0 KB');
    expect(formatBytes(mb - 1), '1.0 MB');
    expect(formatBytes((1023.99 * kb).round()), '1.0 MB');
  });

  test('100 and above keep whole numbers, below keeps one decimal', () {
    expect(formatBytes(1000 * kb), '1000 KB');
    expect(formatBytes(999 * kb), '999 KB');
    expect(formatBytes((99.97 * kb).round()), '100 KB');
    expect(formatBytes(1536 * kb), '1.5 MB');
  });

  test('each unit is used up to terabytes', () {
    expect(formatBytes(gb), '1.0 GB');
    expect(formatBytes((1.5 * gb).round()), '1.5 GB');
    expect(formatBytes(tb), '1.0 TB');
    expect(formatBytes(1024 * tb), '1024 TB');
  });
}
