// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/patient_glass.dart';
import '../theme/tokens.dart';

/// Frosted glass from the approved premium layer (2026-12-22): tinted glass
/// the beadwork ring shows through, a bright sheen at the top, a hairline
/// and a soft lift. No live blur (only the bottom bar has one): a blur is worked out again for
/// every frame of a scroll or an animation (product owner, 2026-12-24:
/// "super heavy optimization").
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = PatientTokens.cardRadius,
    this.onTap,
    this.hero = false,
    this.tint,
    this.fill,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  /// Pressed in slightly with a light haptic tick (see [Pressable]).
  final VoidCallback? onTap;

  /// The greeting card: a stronger mint tint.
  final bool hero;

  /// A coloured glass instead of the white one (an information note).
  final Color? tint;

  /// A full colour instead of glass: the few tiles that matter most.
  final Gradient? fill;

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    final shape = BorderRadius.circular(radius);
    final base = tint ?? (hero ? g.hero : g.card);
    Widget card = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: shape,
        gradient: fill ??
            LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color.alphaBlend(g.cardHighlight, base), base],
              stops: const [0, .5],
            ),
        border: fill == null ? Border.all(color: g.cardLine) : null,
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

  @override
  void paint(Canvas canvas, Size size) {
    if (color.a == 0 || size.isEmpty) return;
    const reach = _LiftPicture.reach, drop = _LiftPicture.drop;
    // Past its corners a shadow is the same all along an edge, so one picture
    // stretches to every larger card. Smaller cards have their own.
    const most = 2 * _LiftPicture.corner + 1;
    final w = math.min(size.width, most).roundToDouble();
    final h = math.min(size.height, most).roundToDouble();
    final image = _LiftPicture.of(w, h, radius, color);
    final sx = image.width / (w + 2 * reach);
    final sy = image.height / (h + 2 * reach);
    final cx = math.min(_LiftPicture.corner, size.width / 2);
    final cy = math.min(_LiftPicture.corner, size.height / 2);
    // Where the pieces meet, on the card and in the picture.
    final toX = [-reach, cx, size.width - cx, size.width + reach];
    final toY = [
      drop - reach,
      cy,
      size.height - cy,
      size.height + drop + reach
    ];
    final fromX = [0.0, reach + cx, w + reach - cx, w + 2 * reach];
    final fromY = [
      0.0,
      reach - drop + cy,
      h + reach - drop - cy,
      h + 2 * reach
    ];
    final paint = Paint()..filterQuality = FilterQuality.low;
    for (var row = 0; row < 3; row++) {
      for (var column = 0; column < 3; column++) {
        // Under the card itself there is no shadow.
        if (row == 1 && column == 1) continue;
        final to =
            Rect.fromLTRB(toX[column], toY[row], toX[column + 1], toY[row + 1]);
        if (to.isEmpty) continue;
        canvas.drawImageRect(
            image,
            Rect.fromLTRB(fromX[column] * sx, fromY[row] * sy,
                fromX[column + 1] * sx, fromY[row + 1] * sy),
            to,
            paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Lift old) => old.radius != radius || old.color != color;
}

/// The lift drawn once and kept, with the card already cut out of it. A blur
/// behind every card, worked out again for every frame, was the largest cost
/// of scrolling and animating.
abstract final class _LiftPicture {
  static const drop = 8.0;
  static final _sigma = Shadow.convertRadiusToSigma(24);

  /// How far the shadow is seen past the card: beyond two sigma it is fainter
  /// than one step of colour.
  static const reach = 30.0;

  /// From here inwards an edge no longer feels its corner.
  static const corner = 44.0;

  static final _kept = <(double, double, double, int), ui.Image>{};
  static const _most = 32;

  static ui.Image of(double w, double h, double radius, Color color) {
    final key = (w, h, radius, color.toARGB32());
    final kept = _kept.remove(key);
    if (kept != null) return _kept[key] = kept;
    if (_kept.length >= _most) _kept.remove(_kept.keys.first)!.dispose();
    final density = math.min(2.0,
        ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1);
    final card = RRect.fromRectAndRadius(
        Rect.fromLTWH(reach, reach - drop, w, h), Radius.circular(radius));
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..scale(density)
      ..drawRRect(
          card.shift(const Offset(0, drop)),
          Paint()
            ..color = color
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, _sigma))
      ..drawRRect(card, Paint()..blendMode = BlendMode.clear);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
        ((w + 2 * reach) * density).ceil(), ((h + 2 * reach) * density).ceil());
    picture.dispose();
    return _kept[key] = image;
  }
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
        // No filterQuality: it draws through an extra picture filter, which
        // froze the very first press while the phone prepared it.
        child: RepaintBoundary(child: widget.child),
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
