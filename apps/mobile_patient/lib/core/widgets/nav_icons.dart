// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The four tabs of the bottom bar.
enum NavIcon { home, services, messages, profile }

/// AfyaMkononi's own tab icons (product owner, 2026-12-26), drawn from the
/// logo's heart and people and the ring's beads: a house with the heart, a
/// health cross with a bead, a bubble with three beads, and the logo's person.
/// Chosen, the shape fills from the bottom and its detail pops in. Drawn in
/// code: sharp at any size, no image.
class AfyaNavIcon extends StatelessWidget {
  const AfyaNavIcon(this.icon,
      {super.key,
      required this.selected,
      required this.color,
      required this.from,
      required this.to,
      this.size = 26});
  final NavIcon icon;
  final bool selected;

  /// The line of a tab that is not chosen, and the two colours the chosen one
  /// flows between.
  final Color color, from, to;
  final double size;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return TweenAnimationBuilder<double>(
        tween: Tween(end: selected ? 1 : 0),
        // Leaving is quicker than arriving.
        duration: Duration(
            milliseconds: still
                ? 0
                : selected
                    ? 480
                    : 160),
        builder: (context, t, _) => CustomPaint(
            size: Size.square(size),
            painter:
                NavIconPainter(icon, t, color: color, from: from, to: to)));
  }
}

class NavIconPainter extends CustomPainter {
  const NavIconPainter(this.icon, this.t,
      {required this.color, required this.from, required this.to});
  final NavIcon icon;

  /// From 0, not chosen, to 1, chosen.
  final double t;
  final Color color, from, to;

  static const _white = Color(0xFFFFFFFF);

  /// The part of the way between [from] and [to], eased.
  double _step(double from, double to, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((t - from) / (to - from)).clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final rest = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.75
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    final rise = _step(0, .55);
    final pop = _step(.3, 1, Curves.easeOutBack);
    // A small hop as the shape fills.
    canvas.translate(0, -1.3 * math.sin(math.pi * _step(0, .7, Curves.linear)));

    /// [shape] as a line, with the logo's colours poured in up to [rise].
    void draw(Path shape) {
      if (rise < 1) canvas.drawPath(shape, rest);
      if (rise == 0) return;
      final ink = Paint()
        ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [from, to]).createShader(const Rect.fromLTRB(3, 3, 21, 21));
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(-2, 24 - 26 * rise, 26, 26));
      canvas.drawPath(shape, ink);
      canvas.drawPath(
          shape,
          ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = rest.strokeWidth
            ..strokeJoin = StrokeJoin.round);
      canvas.restore();
    }

    switch (icon) {
      case NavIcon.home:
        draw(_house);
        _detail(canvas, _heart, const Offset(12, 13.1), pop);
      case NavIcon.services:
        draw(_cross);
        canvas.save();
        canvas.translate(12, 12);
        // Half a turn; the bead ends as it started, only larger.
        canvas.rotate(math.pi * pop);
        canvas.translate(-12, -12);
        _detail(canvas, _bead, const Offset(12, 12), pop);
        canvas.restore();
      case NavIcon.messages:
        draw(_bubble);
        for (var i = 0; i < 3; i++) {
          // One bead after the other, like someone typing.
          final hop = math.sin(math.pi * _step(.25 + i * .15, .7 + i * .15));
          canvas.drawCircle(Offset(7.9 + 4.1 * i, 10.5 - 2 * hop), 1.35,
              Paint()..color = Color.lerp(color, _white, rise)!);
        }
      case NavIcon.profile:
        final nod = -.9 * math.sin(math.pi * _step(.3, .9));
        draw(_shoulders);
        draw(Path()
          ..addOval(
              Rect.fromCircle(center: Offset(12, 7.4 + nod), radius: 3.7)));
    }
  }

  /// The small mark inside: in the line's colour at rest, white when chosen.
  void _detail(Canvas canvas, Path mark, Offset at, double pop) {
    if (t > 0 && t < .3) return;
    final chosen = t >= .3;
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.scale(chosen ? pop * 1.12 : .8);
    canvas.drawPath(mark, Paint()..color = chosen ? _white : color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(NavIconPainter old) =>
      old.t != t ||
      old.icon != icon ||
      old.color != color ||
      old.from != from ||
      old.to != to;

  static final _house = Path()
    ..moveTo(12, 3.2)
    ..quadraticBezierTo(12.8, 3.2, 13.5, 3.8)
    ..lineTo(19.5, 8.9)
    ..quadraticBezierTo(20.6, 9.9, 20.6, 11.3)
    ..lineTo(20.6, 17.2)
    ..quadraticBezierTo(20.6, 20.6, 17.2, 20.6)
    ..lineTo(6.8, 20.6)
    ..quadraticBezierTo(3.4, 20.6, 3.4, 17.2)
    ..lineTo(3.4, 11.3)
    ..quadraticBezierTo(3.4, 9.9, 4.5, 8.9)
    ..lineTo(10.5, 3.8)
    ..quadraticBezierTo(11.2, 3.2, 12, 3.2)
    ..close();

  static final _cross = Path.combine(
      PathOperation.union,
      Path()
        ..addRRect(
            RRect.fromLTRBR(8.1, 3.2, 15.9, 20.8, const Radius.circular(2.9))),
      Path()
        ..addRRect(
            RRect.fromLTRBR(3.2, 8.1, 20.8, 15.9, const Radius.circular(2.9))));

  static final _bubble = Path.combine(
      PathOperation.union,
      Path()
        ..addRRect(
            RRect.fromLTRBR(3, 3.6, 21, 17.2, const Radius.circular(5.6))),
      Path()
        ..moveTo(6.6, 14)
        ..lineTo(6.6, 20.2)
        ..quadraticBezierTo(6.6, 21.4, 7.6, 20.7)
        ..lineTo(13, 16.6)
        ..close());

  static final _shoulders = Path()
    ..moveTo(4.2, 18.9)
    ..cubicTo(4.2, 15.6, 7.6, 13.9, 12, 13.9)
    ..cubicTo(16.4, 13.9, 19.8, 15.6, 19.8, 18.9)
    ..quadraticBezierTo(19.8, 20.8, 17.9, 20.8)
    ..lineTo(6.1, 20.8)
    ..quadraticBezierTo(4.2, 20.8, 4.2, 18.9)
    ..close();

  /// Around (0, 0), 7 wide.
  static final _heart = Path()
    ..moveTo(0, 3.1)
    ..cubicTo(-1.6, 1.9, -3.5, .5, -3.5, -1.2)
    ..cubicTo(-3.5, -2.5, -2.6, -3.2, -1.7, -3.2)
    ..cubicTo(-.9, -3.2, -.3, -2.8, 0, -2.1)
    ..cubicTo(.3, -2.8, .9, -3.2, 1.7, -3.2)
    ..cubicTo(2.6, -3.2, 3.5, -2.5, 3.5, -1.2)
    ..cubicTo(3.5, .5, 1.6, 1.9, 0, 3.1)
    ..close();

  /// The ring's diamond around (0, 0).
  static final _bead = Path()
    ..addPolygon(const [
      Offset(0, -3.3),
      Offset(2.7, 0),
      Offset(0, 3.3),
      Offset(-2.7, 0),
    ], true);
}
