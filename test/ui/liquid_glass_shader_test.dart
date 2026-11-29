import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drive_glass/core/platform/liquid_glass.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Renders the glass shader as a plain paint shader over a synthetic
/// backdrop. Set GLASS_PNG to a directory to keep the frames for a look.
const _w = 720, _h = 420;
const _rect = Rect.fromLTWH(140, 110, 440, 200);

Future<ui.Image> _backdrop({double blur = 0}) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(
    const Rect.fromLTWH(0, 0, 720, 420),
    Paint()..color = const Color(0xFF101114),
  );
  for (var i = 0; i < 40; i++) {
    final x = (i % 8) * 92.0 + 4, y = (i ~/ 8) * 86.0 + 4;
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, 84, 78),
        const Radius.circular(10),
      ),
      Paint()
        ..color = HSVColor.fromAHSV(1, (i * 47) % 360, 0.75, 0.9).toColor(),
    );
    c.drawRect(
      Rect.fromLTWH(x + 10, y + 56, 50, 6),
      Paint()..color = const Color(0xFFFFFFFF),
    );
  }
  for (var i = 0; i < 12; i++) {
    c.drawRect(
      Rect.fromLTWH(0, 30.0 + i * 34, 720, 2),
      Paint()..color = const Color(0xCCFFFFFF),
    );
  }
  final sharp = await rec.endRecording().toImage(_w, _h);
  if (blur == 0) return sharp;
  final rec2 = ui.PictureRecorder();
  Canvas(rec2).drawImage(
    sharp,
    Offset.zero,
    Paint()
      ..imageFilter = ui.ImageFilter.blur(
        sigmaX: blur,
        sigmaY: blur,
        tileMode: TileMode.clamp,
      ),
  );
  final soft = await rec2.endRecording().toImage(_w, _h);
  sharp.dispose();
  return soft;
}

/// What the shader is handed in the app: the flat interior frosted by its
/// own blur pass, then a light blur over everything.
Future<ui.Image> _filterInput(ui.Image sharp, {required double bevel}) async {
  ui.Paint blur(double sigma) => Paint()
    ..imageFilter = ui.ImageFilter.blur(
      sigmaX: sigma,
      sigmaY: sigma,
      tileMode: TileMode.clamp,
    );
  final a = ui.PictureRecorder();
  Canvas(a)
    ..drawImage(sharp, Offset.zero, Paint())
    ..clipRRect(
      RRect.fromRectAndRadius(
        _rect.deflate(bevel),
        Radius.circular(28 - bevel),
      ),
    )
    ..drawImage(sharp, Offset.zero, blur(19));
  final frosted = await a.endRecording().toImage(_w, _h);
  final b = ui.PictureRecorder();
  Canvas(b).drawImage(frosted, Offset.zero, blur(6));
  final out = await b.endRecording().toImage(_w, _h);
  frosted.dispose();
  return out;
}

Future<ByteData> _render(
  ui.FragmentProgram program, {
  required bool dark,
  required String name,
  Offset? pointer,
  bool shadow = false,
}) async {
  final sharp = await _backdrop();
  final soft = await _filterInput(sharp, bevel: 18);
  final shader = program.fragmentShader()
    ..setFloat(0, _w.toDouble())
    ..setFloat(1, _h.toDouble())
    ..setFloat(2, _rect.left)
    ..setFloat(3, _rect.top)
    ..setFloat(4, _rect.width)
    ..setFloat(5, _rect.height)
    ..setFloat(6, 28)
    ..setFloat(7, shadow ? 26 : 18) // bevel, or shadow extent
    ..setFloat(8, shadow ? 8 : 30) // thickness, or shadow drop
    ..setFloat(9, 1.45)
    ..setFloat(10, dark ? 1 : 0)
    ..setFloat(11, shadow ? 0.5 : (dark ? 0.46 : 0.34))
    ..setFloat(12, shadow ? 3 : 0)
    ..setFloat(13, 38)
    ..setFloat(14, pointer?.dx ?? 0)
    ..setFloat(15, pointer?.dy ?? 0)
    ..setFloat(16, pointer == null ? 0 : 1)
    ..setImageSampler(0, shadow ? sharp : soft);
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec)..drawImage(sharp, Offset.zero, Paint());
  if (shadow) {
    canvas.drawRect(_rect.inflate(40), Paint()..shader = shader);
  } else {
    canvas.drawRRect(
      RRect.fromRectAndRadius(_rect, const Radius.circular(28)),
      Paint()..shader = shader,
    );
  }
  final out = await rec.endRecording().toImage(_w, _h);
  final dir = Platform.environment['GLASS_PNG'];
  if (dir != null) {
    final png = await out.toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  }
  final bytes = (await out.toByteData())!;
  for (final image in <ui.Image>[sharp, soft, out]) {
    image.dispose();
  }
  shader.dispose();
  return bytes;
}

void main() {
  for (final (label, asset) in <(String, String)>[
    ('shaded', LiquidGlass.shadedAsset),
    ('path traced', LiquidGlass.pathTracedAsset),
  ]) {
    testWidgets('$label glass paints a lit slab, pointer light and shadow', (
      tester,
    ) async {
      await _check(tester, label.replaceAll(' ', '_'), asset);
    });
  }
}

Future<void> _check(WidgetTester tester, String tag, String asset) async {
  {
    await tester.runAsync(() async {
      final program = await ui.FragmentProgram.fromAsset(asset);
      double lum(ByteData px, double x, double y) {
        final i = (y.round() * _w + x.round()) * 4;
        return (0.2126 * px.getUint8(i) +
                0.7152 * px.getUint8(i + 1) +
                0.0722 * px.getUint8(i + 2)) /
            255;
      }

      final dark = await _render(program, dark: true, name: '${tag}_dark');
      final light = await _render(program, dark: false, name: '${tag}_light');
      final centre = _rect.center;
      // Tint follows the appearance, without washing light mode out.
      expect(lum(dark, centre.dx, centre.dy), lessThan(0.4));
      expect(
        lum(light, centre.dx, centre.dy),
        greaterThan(lum(dark, centre.dx, centre.dy) + 0.2),
      );
      expect(lum(light, centre.dx, centre.dy), lessThan(0.9));
      // The top bevel catches the key light somewhere along its curve:
      // brighter than the flat slab below it.
      var bevelPeak = 0.0;
      for (var y = 1.0; y < 16; y++) {
        final v = lum(dark, centre.dx, _rect.top + y);
        if (v > bevelPeak) bevelPeak = v;
      }
      expect(
        bevelPeak,
        greaterThan(lum(dark, centre.dx, _rect.top + 40) + 0.05),
      );
      // A pointer beside the right edge lights that rim, not the left one.
      final lit = await _render(
        program,
        dark: true,
        name: '${tag}_pointer',
        pointer: Offset(_rect.right + 30, centre.dy),
      );
      double gain(double Function(double) x) {
        var best = 0.0;
        for (var i = 1.0; i < 17; i++) {
          final v = lum(lit, x(i), centre.dy) - lum(dark, x(i), centre.dy);
          if (v > best) best = v;
        }
        return best;
      }

      final right = gain((i) => _rect.right - i);
      final left = gain((i) => _rect.left + i);
      expect(right, greaterThan(0.08));
      expect(right, greaterThan(left + 0.05));
      // Over the flat face the pointer adds no hot spot under itself.
      final over = await _render(
        program,
        dark: true,
        name: '${tag}_pointer_over',
        pointer: centre,
      );
      expect(
        lum(over, centre.dx, centre.dy),
        closeTo(lum(dark, centre.dx, centre.dy), 0.02),
      );
      // The shadow darkens just below the slab and leaves the slab alone.
      final plainImage = await _backdrop();
      final plain = (await plainImage.toByteData())!;
      plainImage.dispose();
      final shaded = await _render(
        program,
        dark: true,
        name: '${tag}_shadow',
        shadow: true,
      );
      expect(
        lum(shaded, centre.dx - 30, _rect.bottom + 6),
        lessThan(lum(plain, centre.dx - 30, _rect.bottom + 6) - 0.03),
      );
      expect(
        lum(shaded, centre.dx, centre.dy),
        closeTo(lum(plain, centre.dx, centre.dy), 0.01),
      );
    });
  }
}
