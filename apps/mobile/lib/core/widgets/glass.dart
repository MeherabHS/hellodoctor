// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/care_glass.dart';
import 'motion.dart';

/// Frosted glass from the approved frost design (product owner, 2026-12-22).
/// Tinted glass and no live blur (only the bottom bar has one): a blur is worked out again for
/// every frame of a scroll or an animation (product owner, 2026-12-24:
/// "super heavy optimization").
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
    this.radius = 22,
    this.hero = false,
    this.tint,
    this.line,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  /// The greeting card: a stronger green tint.
  final bool hero;

  /// A coloured glass instead of the white one (a notice), and the outline
  /// that goes with it.
  final Color? tint, line;

  /// Pressed in slightly with a light haptic tick (see [Pressable]).
  final VoidCallback? onTap;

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
  static final _sigma = Shadow.convertRadiusToSigma(25);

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
