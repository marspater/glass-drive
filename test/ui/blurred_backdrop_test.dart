import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drive_glass/ui/widgets/thumbnail_image.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('backdrop is baked small, blurred and dimmed', (tester) async {
    await tester.runAsync(() async {
      // Left half white, right half black, 400x200.
      final rec = ui.PictureRecorder();
      Canvas(rec)
        ..drawRect(
          const Rect.fromLTWH(0, 0, 200, 200),
          Paint()..color = const Color(0xFFFFFFFF),
        )
        ..drawRect(
          const Rect.fromLTWH(200, 0, 200, 200),
          Paint()..color = const Color(0xFF000000),
        );
      final picture = rec.endRecording();
      final src = await picture.toImage(400, 200);
      picture.dispose();
      final png = await src.toByteData(format: ui.ImageByteFormat.png);
      src.dispose();
      final dir = Directory.systemTemp.createTempSync('backdrop');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/t.png')
        ..writeAsBytesSync(png!.buffer.asUint8List());

      final done = Completer<ImageInfo>();
      final stream = BlurredBackdropImage(file)
          .resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener(
        (info, _) => done.complete(info),
        onError: done.completeError,
      );
      stream.addListener(listener);
      final info = await done.future;
      stream.removeListener(listener);
      final out = info.image;
      expect(out.width, 128);
      final px = (await out.toByteData())!;
      final midY = out.height ~/ 2;
      int red(int x) => px.getUint8((midY * out.width + x) * 4);
      expect(red(2), inInclusiveRange(150, 190), reason: 'white, dimmed');
      expect(red(out.width - 3), lessThan(10));
      // The hard edge became a gentler ramp: midpoint is blended, while 16px
      // away from the edge has already recovered toward the white side.
      expect(red(out.width ~/ 2), inInclusiveRange(40, 140));
      expect(red((out.width ~/ 2) - 16), greaterThan(140));
      info.dispose();
      PaintingBinding.instance.imageCache.evict(BlurredBackdropImage(file));
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    });
  });
}
