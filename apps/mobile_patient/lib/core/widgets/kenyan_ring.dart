// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The AfyaMkononi ring: an original East-African-beadwork-style band of
/// nested diamonds with outward teeth and a bead row (approved 2026-12-22,
/// same geometry as the Care app). Drawn in code: sharp at any size, no image.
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
    Path diamond(double rc, double a, double ra, double ta) => Path()
      ..addPolygon([
        pt(rc - ra, a),
        pt(rc, a + ta),
        pt(rc + ra, a),
        pt(rc, a - ta),
      ], true);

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
              pt(r * .9, b + step * .18),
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
