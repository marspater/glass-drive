import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Custom-painted multi-facet Drive Glass triangle prism emblem.
///
/// Mirrors the redesigned macOS 27 Liquid Glass AppIcon (three interlocking
/// translucent Drive ribbons, elevated corner fold facets, crystalline inner
/// aperture, and top-left specular sheen — no YouTube play button).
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

    // Luminous deep sapphire-cobalt / obsidian glass squircle backplate.
    final bgPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: isDark
            ? const <Color>[Color(0xFF172342), Color(0xFF0A1021)]
            : const <Color>[Color(0xFF21469A), Color(0xFF0F2152)],
      ).createShader(rect);
    canvas.drawRRect(rRect, bgPaint);

    // Subtle soft radial halo behind the prism.
    final haloPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0, -0.1),
        radius: 0.72,
        colors: <Color>[
          const Color(0xFF66B2FF).withValues(alpha: isDark ? 0.28 : 0.34),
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

    // 1. Left Blue Ribbon (top -> bottom-left)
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
          colors: const <Color>[Color(0xFF54A4FF), Color(0xFF296BFF)],
        ).createShader(rect),
    );

    // 2. Right Emerald-Green Ribbon (top -> bottom-right)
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
          colors: const <Color>[Color(0xFF3CD483), Color(0xFF17A863)],
        ).createShader(rect),
    );

    // 3. Bottom Amber-Gold Ribbon (bottom-left -> bottom-right)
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
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: const <Color>[Color(0xFFFFCA3A), Color(0xFFFFA81C)],
        ).createShader(rect),
    );

    // 4. Folded Corner Overlap Facets for layered prism depth.
    // Top apex teal-blue facet
    final topFacet = Path()
      ..moveTo(top.dx, top.dy)
      ..lineTo(Offset.lerp(top, br, 0.28)!.dx, Offset.lerp(top, br, 0.28)!.dy)
      ..lineTo(iTop.dx, iTop.dy)
      ..lineTo(Offset.lerp(top, bl, 0.28)!.dx, Offset.lerp(top, bl, 0.28)!.dy)
      ..close();
    canvas.drawPath(
      topFacet,
      Paint()..color = const Color(0xFF29B8A6).withValues(alpha: 0.72),
    );

    // Bottom-left deep royal-cobalt fold
    final blFacet = Path()
      ..moveTo(bl.dx, bl.dy)
      ..lineTo(Offset.lerp(bl, br, 0.26)!.dx, Offset.lerp(bl, br, 0.26)!.dy)
      ..lineTo(iBl.dx, iBl.dy)
      ..lineTo(Offset.lerp(bl, top, 0.24)!.dx, Offset.lerp(bl, top, 0.24)!.dy)
      ..close();
    canvas.drawPath(
      blFacet,
      Paint()..color = const Color(0xFF1A4FD9).withValues(alpha: 0.78),
    );

    // Bottom-right warm coral-vermilion fold
    final brFacet = Path()
      ..moveTo(br.dx, br.dy)
      ..lineTo(Offset.lerp(br, bl, 0.26)!.dx, Offset.lerp(br, bl, 0.26)!.dy)
      ..lineTo(iBr.dx, iBr.dy)
      ..lineTo(Offset.lerp(br, top, 0.24)!.dx, Offset.lerp(br, top, 0.24)!.dy)
      ..close();
    canvas.drawPath(
      brFacet,
      Paint()..color = const Color(0xFFEC5E45).withValues(alpha: 0.78),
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
            Colors.white.withValues(alpha: 0.30),
            const Color(0xFF142240).withValues(alpha: 0.72),
          ],
        ).createShader(rect),
    );
    canvas.drawPath(
      innerPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.75, ribbonStroke * 0.14)
        ..color = Colors.white.withValues(alpha: 0.48),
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
            Colors.white.withValues(alpha: 0.85),
            Colors.white.withValues(alpha: 0.18),
          ],
        ).createShader(rect),
    );

    canvas.restore();

    // Top-lit outer specular hairline rim on the emblem squircle.
    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          Colors.white.withValues(alpha: 0.55),
          Colors.white.withValues(alpha: 0.12),
          Colors.white.withValues(alpha: 0.24),
        ],
      ).createShader(rect);
    canvas.drawRRect(rRect.deflate(0.45), borderPaint);
  }

  @override
  bool shouldRepaint(covariant _DrivePrismPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}
