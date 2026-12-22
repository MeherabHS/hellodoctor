// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../theme/care_glass.dart';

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
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  /// Blurs what is behind the card (use sparingly).
  final bool live;

  /// The greeting card: a stronger green tint.
  final bool hero;
  final VoidCallback? onTap;

  /// The frosted blur, slightly saturated so greens stay alive behind glass.
  static final blur = ImageFilter.compose(
    outer: const ColorFilter.matrix(_saturate140),
    inner: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
  );

  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    final shape = BorderRadius.circular(radius);
    final base = hero ? g.hero : g.card;
    Widget card = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: shape,
        // The light catching the top of the glass.
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.alphaBlend(g.cardHighlight, base), base],
          stops: [0, hero ? .6 : .46],
        ),
        border: Border.all(color: g.cardLine),
        // Outside the card only: a shadow under translucent glass would
        // muddy it.
        boxShadow: [
          BoxShadow(
              color: g.shadow,
              blurRadius: 25,
              offset: const Offset(0, 8),
              blurStyle: BlurStyle.outer),
        ],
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
    return card;
  }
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
