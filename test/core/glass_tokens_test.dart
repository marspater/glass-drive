import 'package:drive_glass/core/platform/glass_tokens.dart';
import 'package:drive_glass/main.dart' as app_main;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('GlassControl DPR hairline helpers snap to physical pixels', () {
    expect(GlassControl.hairlineForDpr(1.0), 1.0);
    expect(GlassControl.hairlineForDpr(2.0), 0.5);
    expect(GlassControl.hairlineForDpr(3.0), closeTo(1.0 / 3.0, 1e-9));
    expect(GlassControl.hairlineForDpr(0.0), GlassControl.hairline);
    expect(GlassControl.hairlineForDpr(double.nan), GlassControl.hairline);

    expect(GlassControl.snapToPhysicalPixel(0.75, 2.0), 1.0);
    expect(GlassControl.snapToPhysicalPixel(0.4, 2.0), 0.5);
    expect(GlassControl.snapToPhysicalPixel(0.0, 2.0), 0.0);
  });

  testWidgets('buildReleaseErrorWidget renders a restrained visible fallback', (
    tester,
  ) async {
    final widget = app_main.buildReleaseErrorWidget(
      FlutterErrorDetails(exception: StateError('boom')),
    );
    await tester.pumpWidget(Center(child: widget));
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    final size = tester.getSize(find.byWidget(widget));
    expect(size.width, greaterThan(0));
    expect(size.height, greaterThan(0));
  });
}
