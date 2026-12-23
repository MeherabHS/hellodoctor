// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/patient_glass.dart';

/// Frosted glass from the approved premium layer (2026-12-22): tinted glass
/// the beadwork ring shows through, a bright sheen at the top, a hairline
/// and a soft lift. Live blur ([live]) only where it pays (the bottom bar);
/// tinted glass everywhere else costs nothing to scroll on a low-end phone.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = 18,
    this.onTap,
    this.hero = false,
    this.live = false,
    this.tint,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  /// Pressed in slightly with a light haptic tick (see [Pressable]).
  final VoidCallback? onTap;

  /// The greeting card: a stronger mint tint.
  final bool hero;

  /// Blurs what is behind (the bottom bar).
  final bool live;

  /// A coloured glass instead of the white one (an information note).
  final Color? tint;

  /// The frosted blur, slightly saturated so greens stay alive.
  static final blur = ImageFilter.compose(
    outer: const ColorFilter.matrix(_saturate140),
    inner: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
  );

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    final shape = BorderRadius.circular(radius);
    final base = tint ?? (hero ? g.hero : g.card);
    Widget card = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: shape,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.alphaBlend(g.cardHighlight, base), base],
          stops: const [0, .5],
        ),
        border: Border.all(color: g.cardLine),
      ),
      child: onTap == null
          ? Padding(padding: padding, child: child)
          : Material(
              type: MaterialType.transparency,
              child: InkWell(
                  borderRadius: shape,
                  onTap: onTap,
                  child: Padding(padding: padding, child: child))),
    );
    if (live) {
      card = ClipRRect(
          borderRadius: shape,
          child: BackdropFilter(filter: blur, child: card));
    }
    card = CustomPaint(painter: _Lift(radius, g.shadow), child: card);
    return onTap == null ? card : Pressable(child: card);
  }
}

/// The soft lift under a glass card, drawn only outside the card (as a CSS
/// box-shadow is): a shadow seen through the glass would muddy it, and
/// Flutter's BlurStyle.outer with an offset leaves a pale ghost of the
/// card's edge below it.
class _Lift extends CustomPainter {
  const _Lift(this.radius, this.color);
  final double radius;
  final Color color;

  static const _offset = Offset(0, 8);
  static final _sigma = Shadow.convertRadiusToSigma(24);

  @override
  void paint(Canvas canvas, Size size) {
    final card =
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    canvas
      ..save()
      ..clipPath(Path()
        ..fillType = PathFillType.evenOdd
        ..addRect((Offset.zero & size).inflate(_sigma * 3 + _offset.dy))
        ..addRRect(card))
      ..drawRRect(
          card.shift(_offset),
          Paint()
            ..color = color
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, _sigma))
      ..restore();
  }

  @override
  bool shouldRepaint(_Lift old) => old.radius != radius || old.color != color;
}

/// Presses its child in a little while a finger is down, with a light
/// haptic tick, and springs back on release or once the finger scrolls.
/// Still when the phone's "remove animations" is on.
class Pressable extends StatefulWidget {
  const Pressable(
      {super.key, required this.child, this.scale = .97, this.enabled = true});
  final Widget child;
  final double scale;

  /// A disabled control neither moves nor ticks.
  final bool enabled;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  Offset _touch = Offset.zero;

  void _set(bool down) {
    if (!widget.enabled) down = false;
    if (_down == down) return;
    if (down) HapticFeedback.selectionClick();
    setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Listener(
      onPointerDown: (event) {
        _touch = event.position;
        _set(true);
      },
      onPointerMove: (event) {
        if ((event.position - _touch).distance > kTouchSlop) _set(false);
      },
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down && !still ? widget.scale : 1,
        duration: Duration(milliseconds: _down ? 90 : 160),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Pulses its child once when it first appears: a gentle swell and a soft
/// ring that spreads and fades (premium layer B2, the "Call 999" icon), so
/// it is noticed without alarm. Still when "remove animations" is on.
class PulseOnce extends StatefulWidget {
  const PulseOnce(
      {super.key,
      required this.child,
      required this.color,
      this.delay = const Duration(milliseconds: 350)});
  final Widget child;
  final Color color;
  final Duration delay;

  @override
  State<PulseOnce> createState() => _PulseOnceState();
}

class _PulseOnceState extends State<PulseOnce>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100));
  Timer? _start;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still || _start != null || _c.isCompleted) return;
    _start = Timer(widget.delay, () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _start?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        child: widget.child,
        builder: (context, child) {
          final t = Curves.easeOut.transform(_c.value);
          final swell = 1 + .12 * math.sin(math.pi * _c.value);
          return CustomPaint(
            painter: _c.isAnimating ? _RingPainter(t, widget.color) : null,
            child: Transform.scale(scale: swell, child: child),
          );
        },
      );
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.t, this.color);
  final double t;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    canvas.drawCircle(
        size.center(Offset.zero),
        r * (1 + .55 * t),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3 * (1 - t)
          ..color = color.withValues(alpha: .5 * (1 - t)));
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.t != t || old.color != color;
}

// Saturation 1.4 (luminance weights 0.2126 / 0.7152 / 0.0722).
const _saturate140 = <double>[
  1.31496, -0.28608, -0.02888, 0, 0, //
  -0.08504, 1.11392, -0.02888, 0, 0, //
  -0.08504, -0.28608, 1.37112, 0, 0, //
  0, 0, 0, 1, 0,
];
