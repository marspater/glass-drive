import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/platform/liquid_glass.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Renders the glass shader as a plain paint shader over a synthetic
/// backdrop. Set GLASS_PNG to a directory to keep the frames for a look.
const _w = 720, _h = 420;
const _rect = Rect.fromLTWH(140, 110, 440, 200);

Future<ui.Image> _recordToImage(ui.PictureRecorder rec) async {
  final picture = rec.endRecording();
  try {
    return await picture.toImage(_w, _h);
  } finally {
    picture.dispose();
  }
}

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
  final sharp = await _recordToImage(rec);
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
  final soft = await _recordToImage(rec2);
  sharp.dispose();
  return soft;
}

/// What the shader is handed in the app: one frost over the whole surface,
/// rim and face alike.
Future<ui.Image> _filterInput(ui.Image sharp, {double sigma = 14}) async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawImage(
    sharp,
    Offset.zero,
    Paint()
      ..imageFilter = ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: TileMode.clamp,
      ),
  );
  return _recordToImage(rec);
}

/// Every uniform both shaders declare, in declaration order: `u_size` (0-1),
/// `u_rect` (2-5), `u_radius`, `u_bevel`, `u_thickness`, `u_ior`, `u_dark`,
/// `u_tint`, `u_mode`, `u_scatter`, `u_pointer` (14-16), `u_tint_color`
/// (17-20) and `u_specular_ambient` (21).
const _uniformCount = 22;

ui.FragmentShader _configure(
  ui.FragmentProgram program, {
  required bool dark,
  Offset? pointer,
  bool shadow = false,
  double mode = 0,
  double thickness = 30,
  Color? tintColor,
  double specularAmbient = -1,
  double? tint,
  Rect rect = _rect,
  double radius = 28,
  double bevel = 18,
}) {
  final values = <double>[
    _w.toDouble(),
    _h.toDouble(),
    rect.left,
    rect.top,
    rect.width,
    rect.height,
    radius,
    shadow ? 26 : bevel, // bevel, or shadow extent
    shadow ? 8 : thickness, // thickness, or shadow drop
    1.45,
    dark ? 1 : 0,
    shadow ? 0.5 : (tint ?? (dark ? 0.46 : 0.34)),
    shadow ? 3 : mode,
    6, // rim scatter radius
    pointer?.dx ?? 0,
    pointer?.dy ?? 0,
    pointer == null ? 0 : 1,
    tintColor?.r ?? 0,
    tintColor?.g ?? 0,
    tintColor?.b ?? 0,
    tintColor == null ? 0 : 1,
    specularAmbient,
  ];
  assert(values.length == _uniformCount);
  final shader = program.fragmentShader();
  for (var i = 0; i < values.length; i++) {
    shader.setFloat(i, values[i]);
  }
  return shader;
}

Future<ByteData> _render(
  ui.FragmentProgram program, {
  required bool dark,
  required String name,
  Offset? pointer,
  bool shadow = false,
  double mode = 0,
  Color? tintColor,
  double specularAmbient = -1,
}) async {
  final sharp = await _backdrop();
  final soft = await _filterInput(sharp);
  final shader = _configure(
    program,
    dark: dark,
    pointer: pointer,
    shadow: shadow,
    mode: mode,
    tintColor: tintColor,
    specularAmbient: specularAmbient,
  )..setImageSampler(0, shadow ? sharp : soft);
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
  final out = await _recordToImage(rec);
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

/// The shader's own output over [input], written with [BlendMode.src] onto
/// a clear target and read back premultiplied, 8 bits per channel: the test
/// renderer does not honour a float target.
Future<Uint8List> _rawOutput(ui.FragmentShader shader, ui.Image input) async {
  shader.setImageSampler(0, input);
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(
    const Rect.fromLTWH(0, 0, 720, 420),
    Paint()
      ..blendMode = BlendMode.src
      ..shader = shader,
  );
  final out = await _recordToImage(rec);
  final data = (await out.toByteData())!;
  out.dispose();
  shader.dispose();
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// The backdrop at partial coverage, as window glass behind the view gives:
/// the premultiplied invariant only bites where alpha is below 1.
Future<ui.Image> _translucentBackdrop() async {
  final sharp = await _backdrop();
  final rec = ui.PictureRecorder();
  Canvas(rec)
    ..saveLayer(null, Paint()..color = const Color(0x80000000))
    ..drawImage(sharp, Offset.zero, Paint())
    ..restore()
    ..drawRect(
      const Rect.fromLTWH(0, 0, 720, 60),
      Paint()
        ..blendMode = BlendMode.clear
        ..color = const Color(0x00000000),
    );
  final out = await _recordToImage(rec);
  sharp.dispose();
  return out;
}

TestDefaultBinaryMessenger get _messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

void main() {
  // Every bridge subscribes to the accessibility channel on construction;
  // without a host side, dispose() throws from whichever test is running.
  const a11yChannel = EventChannel('drive_glass/accessibility');
  // A bridge that listened to window state cancels the stream after its test
  // has ended, so the handler stays for the whole file: removed per test, the
  // late cancel fails whichever test runs next.
  const windowStateChannel = EventChannel('drive_glass/window_state');
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    _messenger.setMockStreamHandler(
      a11yChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    _messenger.setMockStreamHandler(
      windowStateChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });
  tearDown(() => _messenger.setMockStreamHandler(a11yChannel, null));
  tearDownAll(() => _messenger.setMockStreamHandler(windowStateChannel, null));

  for (final (label, asset) in <(String, String)>[
    ('shaded', LiquidGlass.shadedAsset),
    ('path traced', LiquidGlass.pathTracedAsset),
  ]) {
    testWidgets('$label glass paints a lit slab, pointer light and shadow', (
      tester,
    ) async {
      await _check(tester, label.replaceAll(' ', '_'), asset);
    });

    testWidgets('$label glass stays finite at zero or negative thickness', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final program = await ui.FragmentProgram.fromAsset(asset);
        final input = await _translucentBackdrop();
        // An 8-bit target cannot hold NaN or Inf, so this checks what they
        // leave behind: a divide by a zero thickness in the path tracer
        // drops slab coverage by about 20 levels. Every slab pixel must keep
        // the coverage a barely positive thickness gives (the backdrop is at
        // half alpha there and the tint only adds), and the shaded program,
        // whose optics scale smoothly with thickness, must also look the same.
        Future<Uint8List> at(double thickness, double mode) => _rawOutput(
          _configure(
            program,
            dark: true,
            thickness: thickness,
            mode: mode,
            pointer: _rect.centerRight,
          ),
          input,
        );
        int minSlabAlpha(Uint8List px) {
          var low = 255;
          for (var y = _rect.top.toInt() + 1; y < _rect.bottom - 1; y++) {
            for (var x = _rect.left.toInt() + 1; x < _rect.right - 1; x++) {
              low = math.min(low, px[(y * _w + x) * 4 + 3]);
            }
          }
          return low;
        }

        for (final mode in <double>[0, 1]) {
          final reference = await at(0.01, mode);
          final floor = minSlabAlpha(reference);
          expect(floor, greaterThan(127));
          for (final thickness in <double>[0, -4]) {
            final px = await at(thickness, mode);
            final why = 'thickness $thickness, mode $mode';
            expect(
              minSlabAlpha(px),
              greaterThanOrEqualTo(floor - 3),
              reason: why,
            );
            if (asset == LiquidGlass.shadedAsset) {
              var worstDiff = 0;
              for (var y = _rect.top.toInt(); y < _rect.bottom; y++) {
                for (
                  var i = (y * _w + _rect.left.toInt()) * 4;
                  i < (y * _w + _rect.right.toInt()) * 4;
                  i++
                ) {
                  worstDiff = math.max(worstDiff, (px[i] - reference[i]).abs());
                }
              }
              expect(worstDiff, lessThan(20), reason: why);
            }
          }
        }
        input.dispose();
      });
    });

    testWidgets('$label glass output stays premultiplied in [0, alpha]', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final program = await ui.FragmentProgram.fromAsset(asset);
        final input = await _translucentBackdrop();
        for (final dark in <bool>[true, false]) {
          for (final mode in <double>[0, 1, 3]) {
            final px = await _rawOutput(
              _configure(
                program,
                dark: dark,
                shadow: mode == 3,
                mode: mode,
                pointer: Offset(_rect.right + 20, _rect.center.dy),
                tintColor: dark ? null : const Color(0xFFF0F4FF),
              ),
              input,
            );
            // Premultiplied storage would hide an overflow by clamping, so
            // an over-range colour shows up as a channel above alpha.
            var worst = 0;
            for (var i = 0; i < px.length; i += 4) {
              for (var c = 0; c < 3; c++) {
                worst = math.max(worst, px[i + c] - px[i + 3]);
              }
            }
            expect(
              worst,
              lessThanOrEqualTo(1),
              reason: 'dark $dark, mode $mode',
            );
          }
        }
        input.dispose();
      });
    });

    testWidgets('$label mode 2 draws the coordinate diagnostic', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final program = await ui.FragmentProgram.fromAsset(asset);
        final input = await _translucentBackdrop();
        final px = await _rawOutput(
          _configure(program, dark: true, mode: 2),
          input,
        );
        for (final (x, y) in <(int, int)>[(150, 250), (5, 5), (719, 419)]) {
          final i = (y * _w + x) * 4;
          // FlutterFragCoord is the pixel centre.
          expect(px[i] / 255, closeTo(((x + 0.5) / 100) % 1, 1 / 255));
          expect(px[i + 1] / 255, closeTo(((y + 0.5) / 100) % 1, 1 / 255));
          expect(px[i + 2] / 255, closeTo(_w / 4000, 1 / 255));
          expect(px[i + 3], 255);
        }
        input.dispose();
      });
    });
  }

  testWidgets('rim and face are one blur field with one continuous tint', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final program = await ui.FragmentProgram.fromAsset(
        LiquidGlass.shadedAsset,
      );
      // Vertical bars along the top edge: the rim bends light across them,
      // not along, so stripe contrast reads blur and the mean reads tint.
      const period = 100;
      final rec = ui.PictureRecorder();
      final c = Canvas(rec)
        ..drawRect(
          const Rect.fromLTWH(0, 0, 720, 420),
          Paint()..color = const Color(0xFF000000),
        );
      for (var x = 0.0; x < _w; x += period) {
        c.drawRect(
          Rect.fromLTWH(x, 0, period / 2, 420),
          Paint()..color = const Color(0xFFFFFFFF),
        );
      }
      final sharp = await _recordToImage(rec);
      final input = await _filterInput(sharp);
      for (final dark in <bool>[false, true]) {
        final px = await _rawOutput(_configure(program, dark: dark), input);
        double ch(int x, int y, int k) => px[(y * _w + x) * 4 + k] / 255;
        // Per row of depth: stripe contrast over one period, and how far the
        // mean has moved from the backdrop's mid grey.
        (double, double) row(int y) {
          var lo = 1.0, hi = 0.0;
          final mean = <double>[0, 0, 0];
          final cx = _rect.center.dx.round();
          for (var x = cx - period ~/ 2; x < cx + period ~/ 2; x++) {
            final l =
                0.2126 * ch(x, y, 0) +
                0.7152 * ch(x, y, 1) +
                0.0722 * ch(x, y, 2);
            lo = math.min(lo, l);
            hi = math.max(hi, l);
            for (var k = 0; k < 3; k++) {
              mean[k] += ch(x, y, k) / period;
            }
          }
          final dist = math.sqrt(
            mean.fold<double>(0, (a, v) => a + (v - 0.5) * (v - 0.5)) / 3,
          );
          return (hi - lo, dist);
        }

        // From just inside the outer edge (its antialiasing and the thin
        // specular line are left out) to three bevel widths in.
        const bevel = 18;
        final top = _rect.top.round();
        var (prevC, prevT) = row(top + 2);
        var worstC = 0.0, worstT = 0.0;
        for (var y = top + 3; y <= top + 3 * bevel; y++) {
          final (con, dist) = row(y);
          worstC = math.max(worstC, (con - prevC).abs());
          worstT = math.max(worstT, (dist - prevT).abs());
          prevC = con;
          prevT = dist;
        }
        final why = 'dark $dark';
        expect(worstC, lessThan(0.015), reason: why);
        expect(worstT, lessThan(0.015), reason: why);
        // The face is clear glass: the bars still read through it.
        expect(prevC, greaterThan(0.2), reason: why);
      }
      sharp.dispose();
      input.dispose();
    });
  });

  testWidgets('the whole face is smooth, mid-line and corner diagonals too', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final program = await ui.FragmentProgram.fromAsset(
        LiquidGlass.shadedAsset,
      );
      // Flat grey in, so every step in the output is the shader's own. In
      // 2x pixels: a 32 pt capsule with toolbar proportions, whose mid-line
      // runs between its two arc centres, and the popover-sized slab, whose
      // corner diagonals run in from each arc centre. Inside a rounded rect
      // the edge direction flips across both, so anything on the face that
      // follows it draws a line there.
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(
        const Rect.fromLTWH(0, 0, 720, 420),
        Paint()..color = const Color(0xFF808080),
      );
      final input = await _recordToImage(rec);
      double sd(double x, double y, Rect r, double radius) {
        final qx = (x - r.center.dx).abs() - r.width / 2 + radius;
        final qy = (y - r.center.dy).abs() - r.height / 2 + radius;
        return math.min(math.max(qx, qy), 0.0) +
            math.sqrt(
              math.pow(math.max(qx, 0.0), 2) + math.pow(math.max(qy, 0.0), 2),
            ) -
            radius;
      }

      for (final (name, rect, radius, bevel, thickness)
          in <(String, Rect, double, double, double)>[
            ('capsule', const Rect.fromLTWH(20, 200, 680, 64), 32, 18, 40),
            ('slab', _rect, 28, 18, 30),
          ]) {
        for (final dark in <bool>[false, true]) {
          final px = await _rawOutput(
            _configure(
              program,
              dark: dark,
              rect: rect,
              radius: radius,
              bevel: bevel,
              thickness: thickness,
            ),
            input,
          );
          // Scan every row and column of the face, everywhere past the
          // bevel: the rim's own steep, deliberate highlight lives inside
          // it, and there the edge direction is continuous.
          bool face(int x, int y) =>
              -sd(x + 0.5, y + 0.5, rect, radius) >= bevel;
          var worst = 0;
          var at = '';
          for (var y = rect.top.toInt(); y < rect.bottom; y++) {
            for (var x = rect.left.toInt(); x < rect.right; x++) {
              if (!face(x, y)) continue;
              for (final (nx, ny) in <(int, int)>[(x + 1, y), (x, y + 1)]) {
                if (!face(nx, ny)) continue;
                for (var k = 0; k < 3; k++) {
                  final step =
                      (px[(y * _w + x) * 4 + k] - px[(ny * _w + nx) * 4 + k])
                          .abs();
                  if (step > worst) {
                    worst = step;
                    at = '($x, $y)';
                  }
                }
              }
            }
          }
          expect(
            worst,
            lessThanOrEqualTo(2),
            reason: '$name dark $dark: a $worst/255 step at $at',
          );
        }
      }
      input.dispose();
    });
  });

  testWidgets('glass keeps primary text at 4.5:1 over any backdrop', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final program = await ui.FragmentProgram.fromAsset(
        LiquidGlass.shadedAsset,
      );
      final backdrops = <Color>[
        for (var v = 0.0; v <= 1.0001; v += 0.05)
          Color.from(alpha: 1, red: v, green: v, blue: v),
        const Color(0xFFFF0000),
        const Color(0xFF00FF00),
        const Color(0xFF0000FF),
        const Color(0xFFFFFF00),
        const Color(0xFF00FFFF),
        const Color(0xFFFF00FF),
      ];
      for (final dark in <bool>[false, true]) {
        final text = dark
            ? DriveGlassPalette.dark(const Color(0xFF0A84FF)).textPrimary
            : DriveGlassPalette.light(const Color(0xFF0A84FF)).textPrimary;
        for (final variant in <GlassVariant>[
          GlassVariant.toolbar,
          GlassVariant.hud,
          GlassVariant.popover,
        ]) {
          final spec = GlassMaterialSpec.resolve(
            variant: variant,
            brightness: dark ? Brightness.dark : Brightness.light,
          );
          for (final backdrop in backdrops) {
            final rec = ui.PictureRecorder();
            Canvas(rec).drawRect(
              const Rect.fromLTWH(0, 0, 720, 420),
              Paint()..color = backdrop,
            );
            final input = await _recordToImage(rec);
            final px = await _rawOutput(
              _configure(
                program,
                dark: dark,
                tint: spec.tintOpacity,
                tintColor: spec.tintColor,
                specularAmbient: spec.specularAmbient,
              ),
              input,
            );
            input.dispose();
            final i =
                (_rect.center.dy.round() * _w + _rect.center.dx.round()) * 4;
            final glass = Color.fromARGB(255, px[i], px[i + 1], px[i + 2]);
            expect(
              wcagContrastRatio(glass, text),
              greaterThanOrEqualTo(4.5),
              reason: '$variant dark $dark over $backdrop',
            );
          }
        }
      }
    });
  });

  group('LiquidGlass widgets with the shader loaded', () {
    setUp(() => LiquidGlass.ready.value = false);
    tearDown(() => LiquidGlass.ready.value = false);

    Future<void> load(WidgetTester tester) => loadShader(
      tester,
      LiquidGlass.debugUse,
      LiquidGlass.shadedAsset,
      LiquidGlass.ready,
    );

    testWidgets('a zero-width backdrop lays out and paints', (tester) async {
      await load(tester);
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 0,
              height: 40,
              child: LiquidGlassBackdrop(
                radius: 12,
                dark: true,
                reduced: false,
                style: LiquidGlassStyle(tint: 0.5, specularAmbient: 0.14),
                child: SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(LiquidGlassBackdrop)),
        const Size(0, 40),
      );
    });

    testWidgets(
      'Reduce Motion keeps the pointer lamp unlit and schedules no frames',
      (tester) async {
        await load(tester);
        addTearDown(LiquidGlass.clearPointersForTest);
        LiquidGlass.clearPointersForTest();
        Widget surface({required bool reduced}) => Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 200,
              height: 100,
              child: LiquidGlassBackdrop(
                radius: 12,
                dark: true,
                reduced: reduced,
                style: const LiquidGlassStyle(tint: 0.5),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        );
        await tester.pumpWidget(surface(reduced: false));
        await tester.pump();
        final viewId = tester.view.viewId;
        final at = tester.getCenter(find.byType(LiquidGlassBackdrop));
        PointerEvent hover(Offset p) =>
            PointerHoverEvent(viewId: viewId, position: p);

        // Control: with motion on, a pointer over the glass schedules a frame.
        LiquidGlass.handlePointerForTest(hover(at));
        expect(LiquidGlass.hasPointerForView(viewId), isTrue);
        expect(tester.binding.hasScheduledFrame, isTrue);
        await tester.pump();
        LiquidGlass.clearPointersForTest();

        // Reduce Motion: the surface ignores the pointer entirely.
        await tester.pumpWidget(surface(reduced: true));
        await tester.pump();
        for (var dx = 0.0; dx < 20; dx += 5) {
          LiquidGlass.handlePointerForTest(hover(at + Offset(dx, 2)));
        }
        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a faded adaptive surface still paints its shadow', (
      tester,
    ) async {
      await load(tester);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: boundary,
              child: Container(
                width: 200,
                height: 160,
                color: const Color(0xFFFFFFFF),
                alignment: Alignment.center,
                child: const Opacity(
                  opacity: 0.5,
                  child: LiquidGlassShadow(
                    radius: 12,
                    dark: false,
                    adaptive: true,
                    child: SizedBox(width: 100, height: 60),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final ui.Image shot = (await tester.runAsync(
        () =>
            (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage(),
      ))!;
      final px = (await tester.runAsync(shot.toByteData))!;
      shot.dispose();
      int red(int x, int y) => px.getUint8((y * 200 + x) * 4);
      // Just below the slab (it spans y 50-110) versus a far corner.
      expect(red(100, 114), lessThan(red(2, 2) - 4));
      expect(red(2, 2), 255);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('buildGlassSurface hands the spec to the native sidebar view', (
    tester,
  ) async {
    final created = <Map<Object?, Object?>>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final args = call.arguments as Map<Object?, Object?>;
        final params = args['params']! as Uint8List;
        created.add(<Object?, Object?>{
          'viewType': args['viewType'],
          ...(const StandardMessageCodec().decodeMessage(
                ByteData.sublistView(params),
              )!
              as Map<Object?, Object?>),
        });
      }
      return null;
    });
    MacosHostBridge.debugForceNativePlatformViews = true;
    addTearDown(() {
      MacosHostBridge.debugForceNativePlatformViews = false;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
    });
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);

    for (final highContrast in <bool>[false, true]) {
      created.clear();
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(highContrast: highContrast),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 240,
                height: 400,
                child: KeyedSubtree(
                  key: ValueKey<bool>(highContrast),
                  child: bridge.buildGlassSurface(
                    variant: GlassVariant.sidebar,
                    borderRadius: BorderRadius.circular(18),
                    brightness: Brightness.dark,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final spec = GlassMaterialSpec.resolve(
        variant: GlassVariant.sidebar,
        brightness: Brightness.dark,
        highContrast: highContrast,
      );
      expect(created, hasLength(1), reason: 'high contrast $highContrast');
      final params = created.single;
      expect(params['viewType'], 'drive_glass/glass_surface');
      expect(params['variant'], 'sidebar');
      expect(params['cornerRadius'], 18.0);
      expect(params['brightness'], 'dark');
      expect(params['elevated'], false);
      expect(params['highContrast'], highContrast);
      expect(params['tintR'], spec.tintColor.r);
      expect(params['tintG'], spec.tintColor.g);
      expect(params['tintB'], spec.tintColor.b);
      expect(params['tintA'], spec.nativeTintOpacity);
      // The sidebar shows the bare material unless high contrast asks for a
      // wash.
      expect(params['tintA'], highContrast ? spec.tintOpacity : 0.0);
    }
    expect(tester.takeException(), isNull);
  });

  group('LiquidGlass play-button lens shader', () {
    setUp(() => LiquidGlass.playButtonReady.value = false);
    tearDown(() => LiquidGlass.playButtonReady.value = false);

    ui.FragmentShader configurePlayButton(
      ui.FragmentProgram program, {
      Rect rect = const Rect.fromLTWH(314, 164, 92, 92),
      double ior = 1.52,
      double strength = 0.88,
      double mode = 0,
      Offset? pointer,
    }) {
      final values = <double>[
        _w.toDouble(),
        _h.toDouble(),
        rect.left,
        rect.top,
        rect.width,
        rect.height,
        ior,
        strength,
        mode,
        pointer?.dx ?? 0,
        pointer?.dy ?? 0,
        pointer == null ? 0 : 1,
      ];
      final shader = program.fragmentShader();
      for (var i = 0; i < values.length; i++) {
        shader.setFloat(i, values[i]);
      }
      return shader;
    }

    testWidgets('stays premultiplied in [0, alpha] across modes', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final program = await ui.FragmentProgram.fromAsset(
          LiquidGlass.playButtonAsset,
        );
        final input = await _translucentBackdrop();
        for (final mode in <double>[0, 1]) {
          final px = await _rawOutput(
            configurePlayButton(
              program,
              mode: mode,
              pointer: const Offset(340, 180),
            ),
            input,
          );
          var worst = 0;
          for (var i = 0; i < px.length; i += 4) {
            for (var c = 0; c < 3; c++) {
              worst = math.max(worst, px[i + c] - px[i + 3]);
            }
          }
          expect(worst, lessThanOrEqualTo(1), reason: 'mode $mode');
        }
        input.dispose();
      });
    });

    testWidgets(
      'renders upper-left rim crescent and adaptive bright contrast',
      (tester) async {
        await tester.runAsync(() async {
          final program = await ui.FragmentProgram.fromAsset(
            LiquidGlass.playButtonAsset,
          );
          final rec = ui.PictureRecorder();
          Canvas(rec).drawRect(
            const Rect.fromLTWH(0, 0, 720, 420),
            Paint()..color = const Color(0xFFFFFFFF),
          );
          final whiteBackdrop = await _recordToImage(rec);
          const buttonRect = Rect.fromLTWH(314, 164, 92, 92);
          final px = await _rawOutput(
            configurePlayButton(program),
            whiteBackdrop,
          );
          whiteBackdrop.dispose();

          Color sample(int x, int y) {
            final i = (y * _w + x) * 4;
            return Color.fromARGB(255, px[i], px[i + 1], px[i + 2]);
          }

          final centerColor = sample(
            buttonRect.center.dx.round(),
            buttonRect.center.dy.round(),
          );
          // Upper-left rim crescent sits along (-cos 45, -sin 45) near radius.
          final rimX = (buttonRect.center.dx - 44 * math.cos(math.pi / 4))
              .round();
          final rimY = (buttonRect.center.dy - 44 * math.sin(math.pi / 4))
              .round();
          final rimColor = sample(rimX, rimY);
          expect(
            rimColor.computeLuminance(),
            greaterThan(centerColor.computeLuminance()),
            reason: 'upper-left rim should catch the key specular highlight',
          );
          // White play icon must maintain ≥ 3.0:1 graphical contrast even over
          // a pure white video frame.
          expect(
            wcagContrastRatio(centerColor, GlassMedia.onMedia),
            greaterThanOrEqualTo(3.0),
          );
        });
      },
    );

    testWidgets('VideoGridCard paints its play pill without a backdrop lens', (
      tester,
    ) async {
      const sampleVideo = DriveFile(
        id: 'vid_lens_1',
        name: 'Lens Demo.mp4',
        parentId: 'root',
        relPath: 'Lens Demo.mp4',
        inMyDrive: true,
        mimeType: 'video/mp4',
        size: 1024 * 1024,
        modifiedTime: '2026-01-01T00:00:00Z',
        durationMs: 65000,
        width: 1920,
        height: 1080,
        thumbStatus: 'none',
        lastOpened: 0,
      );

      Widget buildCard() => MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF0A84FF),
        ),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 260,
              height: 220,
              child: VideoGridCard(
                video: sampleVideo,
                thumbsDirPath: '/tmp',
                targetCardWidth: 260,
                selected: true,
                showFolderPath: false,
                onPlay: () {},
                onDownload: () {},
                onQuickLook: () {},
                onRevealInFinder: () {},
                onCopyPath: () {},
                onOpenInDriveWeb: () {},
                onSelect: () {},
              ),
            ),
          ),
        ),
      );

      // Before shader loads: the tokenised gradient pill.
      await tester.pumpWidget(buildCard());
      await tester.pump();
      expect(find.byType(LiquidGlassPlayButtonBackdrop), findsNothing);

      // Once the shader loads, the grid card still paints the gradient: a
      // live lens here is one extra backdrop pass per hovered card, re-taken
      // every frame while the grid scrolls (P1-4). The lens itself stays
      // tested for a single docked play button.
      await loadShader(
        tester,
        LiquidGlass.debugUsePlayButton,
        LiquidGlass.playButtonAsset,
        LiquidGlass.playButtonReady,
      );
      expect(find.byType(LiquidGlassPlayButtonBackdrop), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

/// Loads a shader program for a test and waits until it is ready.
///
/// Compiling a fragment program is the one step here that is not deterministic:
/// on a loaded Mac Metal can refuse once with the source unchanged, which is
/// not a property of this code. So it retries once, and when it still fails it
/// reports the compiler's own error instead of an unexplained `isTrue`.
Future<void> loadShader(
  WidgetTester tester,
  Future<void> Function(String? asset) use,
  String asset,
  ValueNotifier<bool> ready,
) async {
  Object? first;
  for (var attempt = 0; attempt < 2; attempt++) {
    final loading = use(asset);
    await tester.pump();
    try {
      await tester.runAsync(() => loading);
    } on Object catch (e) {
      first ??= e;
      await tester.pump();
      continue;
    }
    if (ready.value) return;
    await tester.pump();
  }
  fail('the shader never loaded${first == null ? '' : ': $first'}');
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
      // A fade (tint-only mode) keeps the flat face's tint and ambient
      // reflection, so the surface does not snap as it starts to fade.
      for (final isDark in <bool>[true, false]) {
        final full = isDark ? dark : light;
        final faded = await _render(
          program,
          dark: isDark,
          name: '${tag}_faded_${isDark ? 'dark' : 'light'}',
          mode: 1,
        );
        expect(
          lum(faded, centre.dx, centre.dy),
          closeTo(lum(full, centre.dx, centre.dy), 0.06),
        );
      }
      // The tokenized tint colour replaces the built-in one when flagged.
      final tinted = await _render(
        program,
        dark: true,
        name: '${tag}_tinted',
        tintColor: const Color(0xFF4060FF),
      );
      final i = (centre.dy.round() * _w + centre.dx.round()) * 4;
      expect(tinted.getUint8(i + 2), greaterThan(dark.getUint8(i + 2) + 20));
      // The spec's ambient (0.14 dark, 0.55 light) reproduces the built-in
      // default exactly, and 0 is honoured rather than read as "unset".
      for (final (isDark, ambient) in <(bool, double)>[
        (true, 0.14),
        (false, 0.55),
      ]) {
        final base = isDark ? dark : light;
        final specAmbient = await _render(
          program,
          dark: isDark,
          name: '${tag}_spec_ambient_${isDark ? 'dark' : 'light'}',
          specularAmbient: ambient,
        );
        for (var k = 0; k < base.lengthInBytes; k++) {
          if (specAmbient.getUint8(k) != base.getUint8(k)) {
            fail(
              'specularAmbient $ambient differs from the default at byte $k',
            );
          }
        }
      }
      final noAmbient = await _render(
        program,
        dark: false,
        name: '${tag}_no_ambient',
        specularAmbient: 0,
      );
      // No ambient mirrored: the slab as a whole comes out darker.
      double slabLum(ByteData px) {
        var sum = 0.0;
        for (var y = _rect.top + 1; y < _rect.bottom - 1; y += 3) {
          for (var x = _rect.left + 1; x < _rect.right - 1; x += 3) {
            sum += lum(px, x, y);
          }
        }
        return sum;
      }

      expect(slabLum(noAmbient), lessThan(slabLum(light) - 1));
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
