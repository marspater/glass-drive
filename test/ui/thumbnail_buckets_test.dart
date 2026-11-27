import 'package:drive_glass/ui/widgets/thumbnail_image.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('decode width is the smallest bucket covering width * dpr', () {
    int w(double logical, double dpr) =>
        ThumbnailImage.decodeWidthFor(logical, dpr);
    expect(w(100, 1), 160);
    expect(w(160, 1), 160);
    expect(w(161, 1), 240);
    expect(w(120, 2), 240);
    expect(w(180, 2), 360);
    expect(w(240, 2), 480);
    // Capped at the 480 px source width.
    expect(w(360, 2), 480);
    expect(w(0, 2), 160);
  });
}
