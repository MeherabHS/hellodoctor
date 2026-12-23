// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../device/light_mode.dart';
import '../theme/care_glass.dart';
import 'motion.dart';

/// Frosted glass from the approved frost design (product owner, 2026-12-22).
/// Live blur only where the Kenyan ring sits behind ([live]: the greeting
/// card, the bottom bar); tinted glass everywhere else, which costs nothing
/// to scroll on a low-end phone.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
    this.radius = 22,
    this.live = false,
    this.hero = false,
    this.tint,
    this.line,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  /// Blurs what is behind the card (use sparingly; never on a weak phone).
  final bool live;

  /// The greeting card: a stronger green tint.
  final bool hero;

  /// A coloured glass instead of the white one (a notice), and the outline
  /// that goes with it.
  final Color? tint, line;

  /// Pressed in slightly with a light haptic tick (see [Pressable]).
  final VoidCallback? onTap;

  /// The frosted blur, slightly saturated so greens stay alive behind glass.
  static final blur = ImageFilter.compose(
    outer: const ColorFilter.matrix(_saturate140),
    inner: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
  );

  /// The glass itself, for a surface that cannot be a [GlassCard].
  static BoxDecoration decoration(BuildContext context,
      {double radius = 22, bool hero = false, Color? tint, Color? line}) {
    final g = context.glass;
    // A tint colours the glass instead of replacing it: a thin tint on its own
    // fades from the white sheen through a muddy band.
    final base = tint == null
        ? (hero ? g.hero : g.card)
        : Color.alphaBlend(tint, g.card);
    return BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      // The light catching the top of the glass.
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color.alphaBlend(g.cardHighlight, base), base],
        stops: [0, hero ? .6 : .46],
      ),
      border: Border.all(color: line ?? g.cardLine),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    Widget card = DecoratedBox(
      decoration: decoration(context,
          radius: radius, hero: hero, tint: tint, line: line),
      child: onTap == null
          ? Padding(padding: padding, child: child)
          : Material(
              type: MaterialType.transparency,
              child: InkWell(
                  borderRadius: shape,
                  onTap: onTap,
                  child: Padding(padding: padding, child: child))),
    );
    if (live && !LightMode.on) {
      card = ClipRRect(
          borderRadius: shape,
          child: BackdropFilter(filter: blur, child: card));
    }
    card =
        CustomPaint(painter: _Lift(radius, context.glass.shadow), child: card);
    return onTap == null ? card : Pressable(child: card);
  }
}

/// The soft lift under a glass card, drawn only outside the card: a shadow
/// seen through the glass would muddy it, and Flutter's BlurStyle.outer with
/// an offset left a pale second edge below the card.
class _Lift extends CustomPainter {
  const _Lift(this.radius, this.color);
  final double radius;
  final Color color;

  static const _offset = Offset(0, 8);
  static final _sigma = Shadow.convertRadiusToSigma(25);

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

/// The small rounded tile behind a row's icon: the active-tab tint.
class GlassIconTile extends StatelessWidget {
  const GlassIconTile(this.icon, {super.key, required this.color});
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
            color: context.glass.selected,
            borderRadius: BorderRadius.circular(14)),
        child: Icon(icon, size: 24, color: color),
      );
}

// Saturation 1.4 (luminance weights 0.2126 / 0.7152 / 0.0722).
const _saturate140 = <double>[
  1.31496, -0.28608, -0.02888, 0, 0, //
  -0.08504, 1.11392, -0.02888, 0, 0, //
  -0.08504, -0.28608, 1.37112, 0, 0, //
  0, 0, 0, 1, 0,
];
