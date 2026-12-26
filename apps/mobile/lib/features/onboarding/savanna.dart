// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The colours of the onboarding, the same as in the Patient app (chosen by
/// the product owner on 2026-12-26): sunset red, gold, acacia black, deep green.
abstract final class SavannaColors {
  static const ink = Color(0xFF1D0F0A);
  static const gold = Color(0xFFFFC23C);
  static const hill = Color(0xFF0B4F34);
  static const hillEdge = Color(0xFF0F6A45);
  static const cream = Color(0xFFFFFBF2);
  static const pill = Color(0x9E1D0F0A);
  static const onHill = Color(0xFFDDEFE4);
}

/// Where things are in a picture of the savanna of a given size.
@immutable
class SavannaPlan {
  SavannaPlan(this.size, {required double clearTop}) {
    hill = size.height - underHill;
    // As tall as the sky allows, but never wider than the phone.
    tall = math.min(size.height - clearTop, size.width);
    land = hill - tall * .24;
    sunSize = tall * .43;
    sun = Offset(size.width / 2, size.height - tall * .6);
  }

  /// How far the front hill is drawn below its edge: down to the bottom of
  /// the picture, where the page goes on in the same green.
  static const underHill = 32.0;

  final Size size;

  /// The edge of the green hill in front, and of the land far behind it.
  late final double hill, land;

  /// The person's height, from the bottom of the picture up.
  late final double tall;
  late final Offset sun;
  late final double sunSize;
}

/// The hills were drawn on a phone this wide; they stretch to any other.
const _drawnWidth = 411.0;

/// The sky, the land with its acacias, and the sun, which comes up with [up].
class SavannaPainter extends CustomPainter {
  SavannaPainter(this.plan, this.up) : super(repaint: up);
  final SavannaPlan plan;

  /// 0: the sun is behind the land; 1: it is up.
  final Animation<double> up;

  @override
  void paint(Canvas canvas, Size size) {
    final land = plan.land, bottom = plan.hill + 12;
    // Nothing shines through the green of the hill.
    canvas.clipRect(Rect.fromLTRB(0, 0, size.width, bottom));
    final sky = Rect.fromLTRB(0, 0, size.width, land + 24);
    canvas.drawRect(
        sky,
        Paint()
          ..shader = const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [
                0,
                .55,
                1
              ],
              colors: [
                Color(0xFFE8481F),
                Color(0xFFF98A2B),
                Color(0xFFFFC95A)
              ]).createShader(sky));
    final behind = land + plan.sunSize;
    final sun = Offset(plan.sun.dx, behind + (plan.sun.dy - behind) * up.value);
    for (final (k, color) in const [
      (1.42, Color(0x47FFD36B)),
      (1.2, Color(0x6BFFDC82)),
      (1.0, Color(0xFFFFE9A8)),
    ]) {
      canvas.drawCircle(sun, plan.sunSize * k, Paint()..color = color);
    }

    final x = size.width / _drawnWidth;
    void hill(double y0, List<double> c, Color color) {
      final p = Path()..moveTo(0, land + y0);
      for (var i = 0; i < c.length; i += 4) {
        p.quadraticBezierTo(
            c[i] * x, land + c[i + 1], c[i + 2] * x, land + c[i + 3]);
      }
      p
        ..lineTo(size.width, bottom)
        ..lineTo(0, bottom)
        ..close();
      canvas.drawPath(p, Paint()..color = color);
    }

    hill(-24, const [70, -52, 150, -22, 230, 8, 320, -20, 370, -32, 411, -34],
        const Color(0xFF8A2616));
    hill(
        4, const [110, -20, 220, 4, 330, 24, 411, -4], const Color(0xFFD9822B));
    hill(34, const [140, 12, 260, 36, 350, 52, 411, 26],
        const Color(0xFFC0651F));
    final tree = plan.tall / 300;
    _acacia(canvas, Offset(size.width * .1, land + 14), .62 * tree);
    _acacia(canvas, Offset(size.width * .9, land + 22), .98 * tree);
  }

  /// An acacia with the foot of its trunk at [foot].
  static void _acacia(Canvas canvas, Offset foot, double scale) {
    canvas
      ..save()
      ..translate(foot.dx, foot.dy)
      ..scale(scale)
      ..drawPath(
          _branches,
          Paint()
            ..color = SavannaColors.ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 6
            ..strokeCap = StrokeCap.round)
      ..drawPath(_trunk, Paint()..color = SavannaColors.ink)
      ..drawPath(_crown, Paint()..color = const Color(0xFF1F3B1C))
      ..drawPath(_crownLight, Paint()..color = const Color(0xFF3F6B27))
      ..restore();
  }

  static final _branches = Path()
    ..moveTo(-5, 0)
    ..cubicTo(-3, -30, -8, -48, -3, -66)
    ..cubicTo(-14, -84, -34, -94, -52, -104)
    ..moveTo(-3, -66)
    ..cubicTo(2, -86, 6, -98, 8, -112)
    ..moveTo(-2, -60)
    ..cubicTo(14, -80, 36, -90, 58, -102)
    ..moveTo(-20, -89)
    ..cubicTo(-26, -98, -30, -104, -32, -112)
    ..moveTo(26, -85)
    ..cubicTo(32, -94, 34, -102, 36, -112);
  static final _trunk = Path()
    ..moveTo(-9, 1)
    ..cubicTo(-5, -20, -9, -42, -5, -62)
    ..lineTo(1, -62)
    ..cubicTo(2, -40, 2, -20, 8, 1)
    ..close();
  static final _crown = _leaves(0, 1, 12.5)
    ..addOval(
        Rect.fromCenter(center: const Offset(0, -114), width: 168, height: 18));
  static final _crownLight = _leaves(-9, .84, 7.5);

  static Path _leaves(double rise, double wide, double tall) {
    // Always the same tree.
    final random = math.Random(4);
    final p = Path();
    for (var i = 0; i < 13; i++) {
      final t = i / 6 - 1;
      p.addOval(Rect.fromCenter(
          center: Offset(
              t * 88 * wide,
              -112 +
                  rise -
                  20 * (1 - t * t) * wide +
                  random.nextDouble() * 6 -
                  3),
          width: 44 * (1.12 - .45 * t.abs()),
          height: 2 * tall * (1.1 - .4 * t.abs())));
    }
    return p;
  }

  @override
  bool shouldRepaint(SavannaPainter old) => old.plan.size != plan.size;
}

/// The green hill the person stands behind. It never moves, and the page goes
/// on below it in the same green.
class FrontHillPainter extends CustomPainter {
  const FrontHillPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height - SavannaPlan.underHill;
    final x = size.width / _drawnWidth;
    void hill(List<double> c, Color color) {
      canvas.drawPath(
          Path()
            ..moveTo(0, y + c[0])
            ..cubicTo(
                c[1] * x, y + c[2], c[3] * x, y + c[4], c[5] * x, y + c[6])
            ..cubicTo(
                c[7] * x, y + c[8], c[9] * x, y + c[10], size.width, y + c[11])
            ..lineTo(size.width, size.height)
            ..lineTo(0, size.height)
            ..close(),
          Paint()..color = color);
    }

    hill(const [-4, 90, -34, 190, -22, 270, -2, 330, 10, 380, 8, -6],
        SavannaColors.hillEdge);
    hill(const [22, 110, -10, 210, 4, 290, 16, 340, 23, 390, 16, 8],
        SavannaColors.hill);
  }

  @override
  bool shouldRepaint(FrontHillPainter old) => false;
}
