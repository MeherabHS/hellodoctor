// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// The colours of the onboarding (design 1, "In your hands", chosen by the
/// product owner on 2026-12-26): sunset red, gold, acacia black, deep green.
abstract final class TourColors {
  static const ink = Color(0xFF1D0F0A);
  static const gold = Color(0xFFFFC23C);
  static const red = Color(0xFFC3271B);
  static const hill = Color(0xFF0B4F34);
  static const hillEdge = Color(0xFF0F6A45);
  static const cream = Color(0xFFFFFBF2);
  static const pill = Color(0x9E1D0F0A);
  static const onHill = Color(0xFFDDEFE4);
  static const speech = Color(0xFF33211A);
}

/// An acacia: the foot of its trunk and its size.
@immutable
class Acacia {
  const Acacia(this.foot, this.scale);
  final Offset foot;
  final double scale;
  static Acacia lerp(Acacia a, Acacia b, double t) => Acacia(
      Offset.lerp(a.foot, b.foot, t)!, ui.lerpDouble(a.scale, b.scale, t)!);
}

/// Where everything in the savanna is; the page moves from one to the next.
@immutable
class SceneLook {
  const SceneLook(
      {required this.hill,
      required this.land,
      required this.sun,
      required this.sunSize,
      required this.trees,
      required this.birds});

  /// The edge of the green hill in front, and of the land far behind it.
  final double hill, land;
  final Offset sun, birds;
  final double sunSize;
  final List<Acacia> trees;

  SceneLook copyWith({Offset? sun}) => SceneLook(
      hill: hill,
      land: land,
      sun: sun ?? this.sun,
      sunSize: sunSize,
      trees: trees,
      birds: birds);

  static SceneLook lerp(SceneLook a, SceneLook b, double t) => t <= 0
      ? a
      : t >= 1
          ? b
          : SceneLook(
              hill: ui.lerpDouble(a.hill, b.hill, t)!,
              land: ui.lerpDouble(a.land, b.land, t)!,
              sun: Offset.lerp(a.sun, b.sun, t)!,
              sunSize: ui.lerpDouble(a.sunSize, b.sunSize, t)!,
              trees: [
                for (final (i, tree) in a.trees.indexed)
                  Acacia.lerp(tree, b.trees[i], t)
              ],
              birds: Offset.lerp(a.birds, b.birds, t)!);
}

/// The hills were drawn on a phone this wide; they stretch to any other.
const _drawnWidth = 411.0;

/// Nothing is painted further below the edge of the front hill than this: it
/// could not be seen, and the phone would paint half the screen several times
/// over in every frame.
const belowHill = 12.0;

/// The sky, the rising sun, the land and its acacias.
class SavannaPainter extends CustomPainter {
  SavannaPainter(this.look, {super.repaint});
  final SceneLook Function() look;

  @override
  void paint(Canvas canvas, Size size) {
    final s = look();
    final land = s.land;
    final sky = Rect.fromLTRB(0, 0, size.width, land + 24);
    // The sun comes up from below: not through the green of the hill, which
    // is the page's own colour there.
    canvas.clipRect(Rect.fromLTRB(0, 0, size.width, s.hill + belowHill));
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
    for (final (k, color) in const [
      (1.42, Color(0x47FFD36B)),
      (1.2, Color(0x6BFFDC82)),
      (1.0, Color(0xFFFFE9A8)),
    ]) {
      canvas.drawCircle(s.sun, s.sunSize * k, Paint()..color = color);
    }

    final x = size.width / _drawnWidth;
    void hill(double y0, List<double> c, Color color) {
      final p = Path()..moveTo(0, land + y0);
      for (var i = 0; i < c.length; i += 4) {
        p.quadraticBezierTo(
            c[i] * x, land + c[i + 1], c[i + 2] * x, land + c[i + 3]);
      }
      p
        ..lineTo(size.width, s.hill + belowHill)
        ..lineTo(0, s.hill + belowHill)
        ..close();
      canvas.drawPath(p, Paint()..color = color);
    }

    hill(-24, const [70, -52, 150, -22, 230, 8, 320, -20, 370, -32, 411, -34],
        const Color(0xFF8A2616));
    hill(
        4, const [110, -20, 220, 4, 330, 24, 411, -4], const Color(0xFFD9822B));
    hill(34, const [140, 12, 260, 36, 350, 52, 411, 26],
        const Color(0xFFC0651F));
    for (final tree in s.trees) {
      _acacia(canvas, tree);
    }
    if (s.birds.dx > -80) _flock(canvas, s.birds);
  }

  static void _acacia(Canvas canvas, Acacia tree) {
    canvas
      ..save()
      ..translate(tree.foot.dx, tree.foot.dy)
      ..scale(tree.scale);
    final branch = Paint()
      ..color = TourColors.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawPath(_branches, branch)
      ..drawPath(_trunk, Paint()..color = TourColors.ink)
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

  static void _flock(Canvas canvas, Offset at) {
    for (final (dx, dy, k) in const [
      (0.0, 0.0, 1.0),
      (28.0, -15.0, .75),
      (50.0, 4.0, .6),
    ]) {
      canvas.drawPath(
          Path()
            ..moveTo(at.dx + dx - 9 * k, at.dy + dy - 3 * k)
            ..relativeQuadraticBezierTo(5 * k, -5 * k, 9 * k, 3 * k)
            ..relativeQuadraticBezierTo(4 * k, -8 * k, 9 * k, -3 * k),
          Paint()
            ..color = TourColors.ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.3 * k
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round);
    }
  }

  @override
  bool shouldRepaint(SavannaPainter old) => true;
}

/// The edge of the green hill she stands behind. The rest of it, with the
/// cards and words, is the page's own colour.
class FrontHillPainter extends CustomPainter {
  FrontHillPainter(this.look, {super.repaint});
  final SceneLook Function() look;

  @override
  void paint(Canvas canvas, Size size) {
    final y = look().hill;
    final x = size.width / _drawnWidth;
    void hill(List<double> c, double bottom, Color color) {
      canvas.drawPath(
          Path()
            ..moveTo(0, y + c[0])
            ..cubicTo(
                c[1] * x, y + c[2], c[3] * x, y + c[4], c[5] * x, y + c[6])
            ..cubicTo(
                c[7] * x, y + c[8], c[9] * x, y + c[10], size.width, y + c[11])
            ..lineTo(size.width, y + bottom)
            ..lineTo(0, y + bottom)
            ..close(),
          Paint()..color = color);
    }

    hill(const [-4, 90, -34, 190, -22, 270, -2, 330, 10, 380, 8, -6], 24,
        TourColors.hillEdge);
    final grass = Paint()
      ..color = TourColors.hillEdge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final (gx, gy) in const [
      (18.0, -6.0),
      (70.0, -18.0),
      (330.0, 4.0),
      (392.0, 0.0),
    ]) {
      final foot = Offset(gx * x, y + gy);
      for (final d in const [-5.0, -2.4, 0.0, 2.4, 5.0]) {
        canvas.drawPath(
            Path()
              ..moveTo(foot.dx + d * .5, foot.dy)
              ..quadraticBezierTo(foot.dx + d * .7, foot.dy - 9.5,
                  foot.dx + d * 1.6, foot.dy - 18 + d.abs() * 1.7),
            grass);
      }
    }
    hill(const [22, 110, -10, 210, 4, 290, 16, 340, 23, 390, 16, 8], 32,
        TourColors.hill);
  }

  @override
  bool shouldRepaint(FrontHillPainter old) => true;
}
