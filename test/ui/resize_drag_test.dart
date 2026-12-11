import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ResizeDrag', () {
    test(
      'movement past the limit is dropped, so reversing resizes at once',
      () {
        final drag = ResizeDrag()..begin(420);
        var width = 420.0;
        width += drag.update(100, width, minWidth: 220, maxWidth: 420);
        expect(width, 420);
        width += drag.update(-1, width, minWidth: 220, maxWidth: 420);
        expect(width, 419);
      },
    );

    test('a trailing-edge handle clamps in its own direction', () {
      final drag = ResizeDrag()..begin(300);
      var width = 300.0;
      // Dragging left grows the panel; the change comes back in drag terms.
      final change = drag.update(
        -200,
        width,
        fromTrailingEdge: true,
        minWidth: 280,
        maxWidth: 400,
      );
      width -= change;
      expect(width, 400);
      final back = drag.update(
        1,
        width,
        fromTrailingEdge: true,
        minWidth: 280,
        maxWidth: 400,
      );
      expect(width - back, 399);
    });

    test('updates against a stale width still land on the drag target', () {
      final drag = ResizeDrag()..begin(300);
      drag.update(5, 300);
      expect(drag.update(5, 300), 10);
    });
  });
}
