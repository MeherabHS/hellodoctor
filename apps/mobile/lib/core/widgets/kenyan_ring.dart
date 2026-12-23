// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/care_glass.dart';

/// The AfyaMkononi ring: an original East-African-beadwork-style band of
/// nested diamonds with outward teeth and a bead row (approved 2026-12-22).
/// Drawn in code, so it is sharp at any size and costs no image weight.
class KenyanRingPainter extends CustomPainter {
  const KenyanRingPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    final c = size.center(Offset.zero);
    const n = 16;
    const step = 2 * math.pi / n;
    Offset pt(double radius, double a) =>
        c + Offset(radius * math.cos(a), radius * math.sin(a));
    Path diamond(double rc, double a, double ra, double ta) {
      final p = [
        pt(rc - ra, a),
        pt(rc, a + ta),
        pt(rc + ra, a),
        pt(rc, a - ta)
      ];
      return Path()..addPolygon(p, true);
    }

    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = r * .045
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;
    for (var i = 0; i < n; i++) {
      final a = i * step;
      canvas.drawPath(diamond(r * .74, a, r * .17, step * .36), stroke);
      canvas.drawPath(diamond(r * .74, a, r * .065, step * .13), fill);
      final b = a + step / 2;
      canvas.drawPath(
          Path()
            ..addPolygon([
              pt(r * .9, b - step * .18),
              pt(r * .99, b),
              pt(r * .9, b + step * .18)
            ], true),
          fill);
      canvas.drawCircle(pt(r * .74, b), r * .028, fill);
    }
    for (var j = 0; j < 40; j++) {
      canvas.drawCircle(pt(r * .5, j * 2 * math.pi / 40), r * .02, fill);
    }
    canvas.drawCircle(
        c,
        r * .57,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * .018);
  }

  @override
  bool shouldRepaint(KenyanRingPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// The page behind every signed-in Doctor screen (see
/// [frostedPageTransitions]): the frosted field with two rings in the corners
/// (top-right and bottom-left, partly off screen). Screens draw on top with
/// see-through backgrounds. Decorative: ignored by touch and screen readers,
/// fixed in place and cached, so scrolling never repaints it.
class KenyanRingBackdrop extends StatelessWidget {
  const KenyanRingBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    final color = context.glass.ring;
    Widget ring(double size) => RepaintBoundary(
        child: CustomPaint(
            size: Size.square(size), painter: KenyanRingPainter(color)));
    return ColoredBox(
        color: context.glass.page,
        child: Stack(children: [
          Positioned(
              right: -w * .39,
              top: -w * .31,
              child: IgnorePointer(child: ExcludeSemantics(child: ring(w)))),
          Positioned(
              left: -w * .40,
              bottom: w * .10,
              child:
                  IgnorePointer(child: ExcludeSemantics(child: ring(w * .83)))),
          Positioned.fill(child: child),
        ]));
  }
}
