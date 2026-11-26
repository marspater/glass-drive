import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/drive_glass_theme.dart';

/// Custom-painted multi-facet Glass Drive Display P3 triangle prism emblem.
///
/// Mirrors the macOS 27 Liquid Glass AppIcon (three interlocking Display P3
/// Drive ribbons, elevated corner fold facets, crystalline inner aperture, and
/// top-left specular sheen — no YouTube play button).
class DrivePrismEmblem extends StatelessWidget {
  const DrivePrismEmblem({
    super.key,
    this.size = 32,
  });

  final double size;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _DrivePrismPainter(isDark: isDark),
      ),
    );
  }
}

class _DrivePrismPainter extends CustomPainter {
  const _DrivePrismPainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final rect = Offset.zero & Size.square(s);
    final rRect = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.27));

    // Luminous Display P3 sapphire-cobalt / obsidian glass squircle backplate.
    final bgPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: isDark
            ? <Color>[
                p3Color(0.08, 0.14, 0.29),
                p3Color(0.03, 0.055, 0.13),
              ]
            : <Color>[
                p3Color(0.11, 0.28, 0.66),
                p3Color(0.05, 0.13, 0.35),
              ],
      ).createShader(rect);
    canvas.drawRRect(rRect, bgPaint);

    // Subtle soft radial halo behind the prism.
    final haloPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0, -0.1),
        radius: 0.72,
        colors: <Color>[
          p3Color(0.35, 0.72, 1.0, isDark ? 0.30 : 0.38),
          Colors.transparent,
        ],
      ).createShader(rect);
    canvas.drawRRect(rRect, haloPaint);

    canvas.save();
    canvas.clipRRect(rRect);

    // Optically centered equilateral triangle geometry (~74% of emblem).
    final cx = s * 0.50;
    final cy = s * 0.535;
    final outerR = s * 0.39;
    final innerR = s * 0.165;

    Offset polar(double radius, double deg) {
      final rad = deg * math.pi / 180.0;
      return Offset(cx + radius * math.cos(rad), cy + radius * math.sin(rad));
    }

    final top = polar(outerR, -90);
    final br = polar(outerR, 30);
    final bl = polar(outerR, 150);

    final iTop = polar(innerR, -90);
    final iBr = polar(innerR, 30);
    final iBl = polar(innerR, 150);

    final ribbonStroke = s * 0.175;

    // 1. Left Display P3 Blue Ribbon (top -> bottom-left)
    final leftPath = Path()
      ..moveTo(top.dx, top.dy)
      ..lineTo(bl.dx, bl.dy)
      ..lineTo(iBl.dx, iBl.dy)
      ..lineTo(iTop.dx, iTop.dy)
      ..close();
    canvas.drawPath(
      leftPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomLeft,
          colors: <Color>[
            p3Color(0.28, 0.66, 1.0),
            p3Color(0.11, 0.42, 1.0),
          ],
        ).createShader(rect),
    );

    // 2. Right Display P3 Emerald-Green Ribbon (top -> bottom-right)
    final rightPath = Path()
      ..moveTo(top.dx, top.dy)
      ..lineTo(br.dx, br.dy)
      ..lineTo(iBr.dx, iBr.dy)
      ..lineTo(iTop.dx, iTop.dy)
      ..close();
    canvas.drawPath(
      rightPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomRight,
          colors: <Color>[
            p3Color(0.18, 0.87, 0.52),
            p3Color(0.06, 0.68, 0.38),
          ],
        ).createShader(rect),
    );

    // 3. Bottom Display P3 Amber-Gold Ribbon (bottom-left -> bottom-right)
    final bottomPath = Path()
      ..moveTo(bl.dx, bl.dy)
      ..lineTo(br.dx, br.dy)
      ..lineTo(iBr.dx, iBr.dy)
      ..lineTo(iBl.dx, iBl.dy)
      ..close();
    canvas.drawPath(
      bottomPath,
      Paint()
        ..shader = LinearGradient(
          colors: <Color>[
            p3Color(1.0, 0.82, 0.16),
            p3Color(1.0, 0.65, 0.06),
          ],
        ).createShader(rect),
    );

    // 4. Folded Corner Overlap Facets for layered prism depth.
    final topFacet = Path()
      ..moveTo(top.dx, top.dy)
      ..lineTo(Offset.lerp(top, br, 0.28)!.dx, Offset.lerp(top, br, 0.28)!.dy)
      ..lineTo(iTop.dx, iTop.dy)
      ..lineTo(Offset.lerp(top, bl, 0.28)!.dx, Offset.lerp(top, bl, 0.28)!.dy)
      ..close();
    canvas.drawPath(
      topFacet,
      Paint()..color = p3Color(0.12, 0.76, 0.68, 0.78),
    );

    final blFacet = Path()
      ..moveTo(bl.dx, bl.dy)
      ..lineTo(Offset.lerp(bl, br, 0.26)!.dx, Offset.lerp(bl, br, 0.26)!.dy)
      ..lineTo(iBl.dx, iBl.dy)
      ..lineTo(Offset.lerp(bl, top, 0.24)!.dx, Offset.lerp(bl, top, 0.24)!.dy)
      ..close();
    canvas.drawPath(
      blFacet,
      Paint()..color = p3Color(0.08, 0.30, 0.90, 0.82),
    );

    final brFacet = Path()
      ..moveTo(br.dx, br.dy)
      ..lineTo(Offset.lerp(br, bl, 0.26)!.dx, Offset.lerp(br, bl, 0.26)!.dy)
      ..lineTo(iBr.dx, iBr.dy)
      ..lineTo(Offset.lerp(br, top, 0.24)!.dx, Offset.lerp(br, top, 0.24)!.dy)
      ..close();
    canvas.drawPath(
      brFacet,
      Paint()..color = p3Color(0.98, 0.34, 0.24, 0.82),
    );

    // 5. Crystalline inner triangle aperture + frosted sheen.
    final innerPath = Path()
      ..moveTo(iTop.dx, iTop.dy)
      ..lineTo(iBr.dx, iBr.dy)
      ..lineTo(iBl.dx, iBl.dy)
      ..close();
    canvas.drawPath(
      innerPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            p3Color(1.0, 1.0, 1.0, 0.34),
            p3Color(0.06, 0.13, 0.26, 0.74),
          ],
        ).createShader(rect),
    );
    canvas.drawPath(
      innerPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.75, ribbonStroke * 0.14)
        ..color = p3Color(1.0, 1.0, 1.0, 0.52),
    );

    // 6. Upper-left Liquid Glass specular edge ridge on the prism.
    final sheenPath = Path()
      ..moveTo(bl.dx, bl.dy)
      ..lineTo(top.dx, top.dy)
      ..lineTo(Offset.lerp(top, br, 0.42)!.dx, Offset.lerp(top, br, 0.42)!.dy);
    canvas.drawPath(
      sheenPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.9, s * 0.032)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomLeft,
          colors: <Color>[
            p3Color(1.0, 1.0, 1.0, 0.90),
            p3Color(1.0, 1.0, 1.0, 0.20),
          ],
        ).createShader(rect),
    );

    canvas.restore();

    // Top-lit outer Display P3 specular hairline rim on the emblem squircle.
    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          p3Color(1.0, 1.0, 1.0, 0.62),
          p3Color(1.0, 1.0, 1.0, 0.14),
          p3Color(1.0, 1.0, 1.0, 0.26),
        ],
      ).createShader(rect);
    canvas.drawRRect(rRect.deflate(0.45), borderPaint);
  }

  @override
  bool shouldRepaint(covariant _DrivePrismPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}
