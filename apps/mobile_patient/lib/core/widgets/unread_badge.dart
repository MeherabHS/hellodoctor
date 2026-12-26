// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The red number of unread messages (product owner, 2026-12-26). It pops in
/// with one ring, its number rolls when it changes, and it shrinks away once
/// everything is read; then it rests. Painted, so a step costs no layout of
/// the page around it. Whoever shows it says the number to screen readers.
class UnreadBadge extends StatefulWidget {
  const UnreadBadge(this.count, {super.key, this.edge});
  final int count;

  /// A rim in the colour behind it, to stand clear of the icon under it.
  final Color? edge;

  static const color = Color(0xFFD92D20);
  static const height = 18.0;
  static String label(int count) => count > 99 ? '99+' : '$count';

  @override
  State<UnreadBadge> createState() => _UnreadBadgeState();
}

class _UnreadBadgeState extends State<UnreadBadge>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, value: 1, duration: const Duration(milliseconds: 620));
  late int _from = widget.count, _to = widget.count;
  TextPainter? _old, _new;

  @override
  void didUpdateWidget(UnreadBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.count == _to) return;
    _from = _to;
    _to = widget.count;
    _clear();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _c.value = 1;
    } else {
      _c.forward(from: 0);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clear();
  }

  @override
  void dispose() {
    _clear();
    _c.dispose();
    super.dispose();
  }

  void _clear() {
    _old?.dispose();
    _new?.dispose();
    _old = _new = null;
  }

  TextPainter _text(int count) => TextPainter(
      text: TextSpan(
          text: UnreadBadge.label(count),
          style: TextStyle(
              fontFamily: DefaultTextStyle.of(context).style.fontFamily,
              fontSize: 11,
              height: 1,
              fontWeight: FontWeight.w800,
              color: Colors.white)),
      textDirection: TextDirection.ltr)
    ..layout();

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        if (_to == 0 && t == 1) return const SizedBox.shrink();
        final before = _old ??= _text(_from), after = _new ??= _text(_to);
        double width(TextPainter p) => math.max(18, p.width + 10);
        // It keeps its size while it pops in or shrinks away.
        final wide = _from == 0
            ? width(after)
            : _to == 0
                ? width(before)
                : width(before) +
                    (width(after) - width(before)) * _part(t, 0, .45);
        return CustomPaint(
            size: Size(wide, UnreadBadge.height),
            painter: _BadgePainter(t, _from, _to, before, after, widget.edge));
      });
}

/// The part of the way through [t] between [from] and [to], eased.
double _part(double t, double from, double to,
        [Curve curve = Curves.easeOutCubic]) =>
    curve.transform(((t - from) / (to - from)).clamp(0.0, 1.0));

class _BadgePainter extends CustomPainter {
  _BadgePainter(this.t, this.from, this.to, this.before, this.after, this.edge);
  final double t;
  final int from, to;
  final TextPainter before, after;
  final Color? edge;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = from == 0
        ? _part(t, 0, .55, Curves.easeOutBack)
        : to == 0
            ? 1 - _part(t, 0, .35, Curves.easeInCubic)
            : 1 + .18 * math.sin(math.pi * _part(t, 0, .6, Curves.linear));
    if (scale <= 0) return;
    final pill = RRect.fromRectAndRadius(
        Offset.zero & size, Radius.circular(size.height / 2));
    // One ring, only when there is something new.
    final ring = _part(t, .12, 1);
    if (to > from && ring > 0 && ring < 1) {
      canvas.drawRRect(
          pill.inflate(9 * ring),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5 * (1 - ring) + .5
            ..color = UnreadBadge.color.withValues(alpha: .55 * (1 - ring)));
    }
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.translate(-size.width / 2, -size.height / 2);
    if (edge case final edge?) {
      canvas.drawRRect(pill.inflate(1.5), Paint()..color = edge);
    }
    canvas.drawRRect(pill, Paint()..color = UnreadBadge.color);
    void number(TextPainter p, double dy) => p.paint(canvas,
        Offset((size.width - p.width) / 2, (size.height - p.height) / 2 + dy));
    final roll = _part(t, 0, .5);
    if (from == 0 || to == 0 || roll == 1) {
      number(to == 0 ? before : after, 0);
    } else {
      // More rolls up, fewer rolls down.
      final way = to > from ? 1 : -1;
      canvas.clipRRect(pill);
      number(before, -way * size.height * roll);
      number(after, way * size.height * (1 - roll));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BadgePainter old) =>
      old.t != t ||
      old.after != after ||
      old.before != before ||
      old.edge != edge;
}
