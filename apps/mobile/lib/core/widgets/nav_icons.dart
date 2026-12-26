// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'motion.dart';

/// The tabs of the Doctor and Peer bars.
enum NavIcon {
  home,
  appointments,
  history,
  more,
  requests,
  chats,
  profile,
}

/// AfyaMkononi's own tab icons (product owner, 2026-12-26), one family with
/// the Patient app's: drawn from the logo's heart and people and the ring's
/// beads. The house, the bubble and the person are the same drawings; Care adds
/// a calendar with a bead, a clock that turns back, a grid with a bead and a
/// tray that receives a heart. Chosen, the shape fills from the bottom and its
/// detail moves once. Drawn in code: sharp at any size, no image.
class AfyaNavIcon extends StatelessWidget {
  const AfyaNavIcon(this.icon,
      {super.key,
      required this.selected,
      required this.color,
      required this.from,
      required this.to,
      required this.mark,
      this.size = 26});
  final NavIcon icon;
  final bool selected;

  /// The line of a tab that is not chosen, the two colours the chosen one
  /// flows between, and the detail on top of them.
  final Color color, from, to, mark;
  final double size;

  @override
  Widget build(BuildContext context) {
    final still = motionOff(context);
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
            painter: NavIconPainter(icon, t,
                color: color, from: from, to: to, mark: mark)));
  }
}

class NavIconPainter extends CustomPainter {
  const NavIconPainter(this.icon, this.t,
      {required this.color,
      required this.from,
      required this.to,
      required this.mark});
  final NavIcon icon;

  /// From 0, not chosen, to 1, chosen.
  final double t;
  final Color color, from, to, mark;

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

    final thin = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = Color.lerp(color, mark, rise)!;

    switch (icon) {
      case NavIcon.home:
        draw(_house);
        _detail(canvas, _heart, const Offset(12, 13.1), pop);
      case NavIcon.appointments:
        draw(_page);
        draw(_rings);
        canvas.drawPath(_header, thin);
        // A smaller bead, clear of the line above it.
        _turned(canvas, const Offset(12, 15.2), math.pi * pop,
            () => _detail(canvas, _bead, const Offset(12, 15.2), pop * .78));
      case NavIcon.history:
        draw(_dial);
        // Once around, backwards: a look at the past.
        _turned(canvas, const Offset(12, 12), -2 * math.pi * _step(.1, 1),
            () => canvas.drawPath(_hands, thin..strokeWidth = 1.9));
      case NavIcon.more:
        draw(_tiles);
        _turned(canvas, const Offset(17.1, 6.9), math.pi / 2 * pop,
            () => draw(_tile));
      case NavIcon.requests:
        draw(_tray);
        canvas.drawPath(_shelf, thin);
        // The heart drops into the tray.
        _detail(
            canvas, _heart, Offset(12, 9.2 - 3 * (t < .3 ? 0 : 1 - pop)), pop);
      case NavIcon.chats:
        draw(_bubble);
        for (var i = 0; i < 3; i++) {
          // One bead after the other, like someone typing.
          final hop = math.sin(math.pi * _step(.25 + i * .15, .7 + i * .15));
          canvas.drawCircle(Offset(7.9 + 4.1 * i, 10.5 - 2 * hop), 1.35,
              Paint()..color = Color.lerp(color, mark, rise)!);
        }
      case NavIcon.profile:
        final nod = -.9 * math.sin(math.pi * _step(.3, .9));
        draw(_shoulders);
        draw(Path()
          ..addOval(
              Rect.fromCircle(center: Offset(12, 7.4 + nod), radius: 3.7)));
    }
  }

  void _turned(Canvas canvas, Offset at, double angle, VoidCallback draw) {
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.rotate(angle);
    canvas.translate(-at.dx, -at.dy);
    draw();
    canvas.restore();
  }

  /// The small mark inside: in the line's colour at rest, [mark] when chosen.
  void _detail(Canvas canvas, Path shape, Offset at, double pop) {
    if (t > 0 && t < .3) return;
    final chosen = t >= .3;
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.scale(chosen ? pop * 1.12 : .8);
    canvas.drawPath(shape, Paint()..color = chosen ? mark : color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(NavIconPainter old) =>
      old.t != t ||
      old.icon != icon ||
      old.color != color ||
      old.from != from ||
      old.to != to ||
      old.mark != mark;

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

  static final _page = Path()
    ..addRRect(
        RRect.fromLTRBR(3.4, 4.9, 20.6, 20.6, const Radius.circular(4.4)));

  /// The two rings the calendar hangs on.
  static final _rings = Path()
    ..moveTo(8, 3)
    ..lineTo(8, 6.4)
    ..moveTo(16, 3)
    ..lineTo(16, 6.4);

  static final _header = Path()
    ..moveTo(7, 9.5)
    ..lineTo(17, 9.5);

  static final _dial = Path()
    ..addOval(Rect.fromCircle(center: const Offset(12, 12), radius: 8.7));

  static final _hands = Path()
    ..moveTo(12, 7.2)
    ..lineTo(12, 12.3)
    ..lineTo(15.3, 14.2);

  static final _tiles = Path()
    ..addRRect(
        RRect.fromLTRBR(3.7, 3.7, 10.1, 10.1, const Radius.circular(2.1)))
    ..addRRect(
        RRect.fromLTRBR(3.7, 13.9, 10.1, 20.3, const Radius.circular(2.1)))
    ..addRRect(
        RRect.fromLTRBR(13.9, 13.9, 20.3, 20.3, const Radius.circular(2.1)));

  /// The fourth tile is one of the ring's beads.
  static final _tile = Path()
    ..addPolygon(const [
      Offset(17.1, 2.9),
      Offset(21.1, 6.9),
      Offset(17.1, 10.9),
      Offset(13.1, 6.9),
    ], true);

  static final _tray = Path()
    ..addRRect(
        RRect.fromLTRBR(3.4, 3.6, 20.6, 20.4, const Radius.circular(4.6)));

  static final _shelf = Path()
    ..moveTo(3.6, 14.3)
    ..lineTo(7.6, 14.3)
    ..quadraticBezierTo(8.5, 14.3, 8.9, 15.1)
    ..quadraticBezierTo(9.5, 16.6, 10.6, 16.6)
    ..lineTo(13.4, 16.6)
    ..quadraticBezierTo(14.5, 16.6, 15.1, 15.1)
    ..quadraticBezierTo(15.5, 14.3, 16.4, 14.3)
    ..lineTo(20.4, 14.3);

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
