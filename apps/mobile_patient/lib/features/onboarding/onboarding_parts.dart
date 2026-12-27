// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/widgets/afya_widgets.dart';
import '../../core/widgets/glass.dart';
import '../../l10n/app_localizations.dart';
import '../patient/modules/patient_modules.dart';
import 'onboarding_plan.dart';
import 'onboarding_scene.dart';

/// The type of the onboarding.
abstract final class TourType {
  static const hello = TextStyle(
      fontSize: 33,
      height: 1.2,
      fontWeight: FontWeight.w800,
      letterSpacing: -.6,
      color: TourColors.red);
  static TextStyle title(double column) => TextStyle(
      fontSize: (column * .085).clamp(27, 38),
      height: 1.12,
      fontWeight: FontWeight.w800,
      letterSpacing: -.7,
      color: Colors.white);
  static const body = TextStyle(
      fontSize: 16.5,
      height: 1.45,
      fontWeight: FontWeight.w500,
      color: TourColors.onHill);
  static const speechTitle = TextStyle(
      fontSize: 17,
      height: 1.25,
      fontWeight: FontWeight.w800,
      color: TourColors.red);
  static const speech = TextStyle(
      fontSize: 15,
      height: 1.4,
      fontWeight: FontWeight.w500,
      color: TourColors.speech);
  static const button = TextStyle(
      fontSize: 17,
      height: 1.2,
      fontWeight: FontWeight.w800,
      color: TourColors.ink);
  static const tile = TextStyle(
      fontSize: 12.5,
      height: 1.18,
      fontWeight: FontWeight.w700,
      color: Color(0xFF22364A));

  /// Large type grows with the phone's text size only so far, or one word
  /// would fill the screen.
  static TextScaler large(BuildContext context) =>
      MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4);
}

/// A name on one line; Home breaks some of them where a card is narrow.
String oneLine(String label) => label.replaceAll('\n', ' ');

/// What she says: a cream bubble with a tail pointing at her.
class SpeechBubble extends StatelessWidget {
  const SpeechBubble(
      {super.key,
      required this.tail,
      required this.padding,
      required this.child});

  /// From the bubble's left edge to the tip of the tail.
  final double tail;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
      foregroundPainter: _Tail(tail),
      child: DecoratedBox(
          decoration: BoxDecoration(
              color: TourColors.cream,
              borderRadius: BorderRadius.circular(22),
              boxShadow: const [
                BoxShadow(
                    color: Color(0x42501400),
                    blurRadius: 20,
                    offset: Offset(0, 8))
              ]),
          child: Padding(padding: padding, child: child)));
}

class _Tail extends CustomPainter {
  const _Tail(this.x);
  final double x;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
      Path()
        ..moveTo(x - 6, size.height - 1)
        ..lineTo(x + 20, size.height - 1)
        ..lineTo(x, size.height + 18)
        ..close(),
      Paint()..color = TourColors.cream);

  @override
  bool shouldRepaint(_Tail old) => old.x != x;
}

/// [text] appearing word by word as [spoken] runs from 0 to 1. It takes its
/// full room from the start, so nothing moves while it fills in.
class SpokenText extends StatelessWidget {
  const SpokenText(this.text, {super.key, required this.spoken, this.style});
  final String text;
  final Animation<double> spoken;
  final TextStyle? style;

  /// The end of the word she is at.
  static int reached(String text, double t) {
    if (t >= 1) return text.length;
    if (t <= 0) return 0;
    final end = text.indexOf(' ', (t * text.length).floor());
    return end < 0 ? text.length : end;
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: spoken,
      builder: (context, _) {
        final end = reached(text, spoken.value);
        return Text.rich(
            TextSpan(children: [
              TextSpan(text: text.substring(0, end)),
              if (end < text.length)
                TextSpan(
                    text: text.substring(end),
                    style: const TextStyle(color: Colors.transparent)),
            ]),
            style: style);
      });
}

BoxDecoration _cardColours(PatientModule module, {double radius = 20}) {
  final tint = module.tint;
  final feature = homeTileLook(module.id) == AfyaTileLook.feature;
  return BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: feature
              ? [tint, Color.lerp(tint, Colors.black, .3)!]
              : [
                  Color.lerp(Colors.white, tint, .22)!,
                  Color.lerp(Colors.white, tint, .55)!
                ]));
}

/// A Home card as she holds it: its picture on its colour. On the first
/// screen it is [white].
class HandCard extends StatelessWidget {
  const HandCard(
      {super.key,
      required this.module,
      this.white = false,
      this.turn = Duration.zero});
  final PatientModule module;
  final bool white;

  /// It is drawn at one size, and made larger or smaller as it moves.
  static const size = 120.0;

  /// How long it takes to change between white and its colour.
  final Duration turn;

  @override
  Widget build(BuildContext context) {
    const radius = size * .24;
    return AnimatedContainer(
        duration: turn,
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: (white
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Colors.white, Colors.white]))
                : _cardColours(module, radius: radius))
            .copyWith(boxShadow: const [
          BoxShadow(
              color: Color(0x5C460F00), blurRadius: 26, offset: Offset(0, 14))
        ]),
        child: AfyaTileArt(module.id, size: size * .75));
  }
}

/// One card of the tour, in the same place and colours as on Home. Tapping it
/// puts it in her hand.
class TourTile extends StatelessWidget {
  const TourTile(
      {super.key,
      required this.module,
      required this.size,
      required this.picture,
      required this.chosen,
      required this.explained,
      required this.onTap});
  final PatientModule module;
  final Size size;
  final double picture;

  /// In her hand now, or explained before.
  final bool chosen, explained;
  final VoidCallback onTap;

  static const _side = 5.0, _top = 6.0, _between = 1.0, _end = 6.0;

  /// Everything on a small card but its picture and name.
  static const around = _top + _between + _end;

  /// The lines a small card's name may take, more where they are narrow for
  /// the size of the letters.
  static int lines(BuildContext context, double width) =>
      switch (width / MediaQuery.textScalerOf(context).scale(1)) {
        < 62 => 5,
        < 78 => 4,
        < 96 => 3,
        _ => 2,
      };

  static final _wideStyle =
      TourType.tile.copyWith(fontSize: 14.5, fontWeight: FontWeight.w800);

  /// What a wide card needs of the height [TourText.tileLabel] gives the small
  /// ones, with its name a little smaller where it is long.
  static double wideLabel(
      double column, double Function(TextStyle style, double width) height) {
    final width = 2 * TourPlan.thirdOf(column) + TourPlan.gap;
    return height(_wideStyle.copyWith(fontSize: 14.5 * .86), width * .7 - 35) +
        10 -
        around -
        TourPlan.leastPicture;
  }

  static double textWidth(double width) => width - 2 * _side;

  /// Where a wide card has its picture, how large.
  static double _wide(Size size) => math.min(size.height - 12, size.width * .3);

  /// The picture's place on a card at [tile].
  static Rect pictureOn(Rect tile, String id, double picture) {
    if (homeTileLook(id) == AfyaTileLook.small) {
      return Rect.fromLTWH(
          tile.center.dx - picture / 2, tile.top + _top, picture, picture);
    }
    final side = _wide(tile.size);
    return Rect.fromLTWH(
        tile.right - 12 - side, tile.center.dy - side / 2, side, side);
  }

  @override
  Widget build(BuildContext context) {
    final look = homeTileLook(module.id);
    final small = look == AfyaTileLook.small;
    final label = oneLine(module.label);
    final style = look == AfyaTileLook.feature
        ? TourType.tile.copyWith(color: Colors.white)
        : TourType.tile;
    final Widget content;
    if (small) {
      content = Padding(
          padding: const EdgeInsets.fromLTRB(_side, _top, _side, _end),
          child: Column(children: [
            AfyaTileArt(module.id, size: picture),
            const SizedBox(height: _between),
            Expanded(
                child: Center(
                    child: AfyaFitText(label,
                        maxLines: lines(context, size.width),
                        maxWidth: textWidth(size.width),
                        style: style))),
          ]));
    } else {
      final side = _wide(size);
      final large = _wideStyle.copyWith(color: style.color);
      final line = MediaQuery.textScalerOf(context).scale(14.5) * 1.18;
      content = Padding(
          padding: const EdgeInsets.only(left: 15, right: 12),
          child: Row(children: [
            Expanded(
                child: Align(
                    alignment: Alignment.centerLeft,
                    child: AfyaFitText(label,
                        maxLines: math.max(2, (size.height - 10) ~/ line),
                        maxWidth: size.width - 15 - 12 - 8 - side,
                        textAlign: TextAlign.start,
                        style: large))),
            const SizedBox(width: 8),
            AfyaTileArt(module.id, size: side),
          ]));
    }
    return Semantics(
        button: true,
        selected: chosen,
        value:
            explained ? AppLocalizations.of(context).onboardingExplained : null,
        label: label,
        excludeSemantics: true,
        onTap: onTap,
        child: Pressable(
            child: Stack(clipBehavior: Clip.none, children: [
          DecoratedBox(
              decoration: chosen
                  ? _cardColours(module).copyWith(boxShadow: const [
                      BoxShadow(color: TourColors.gold, spreadRadius: 6),
                      BoxShadow(color: Colors.white, spreadRadius: 2.5),
                    ])
                  : _cardColours(module).copyWith(
                      border: Border.all(
                          color: const Color(0x57FFFFFF),
                          width: 1.2,
                          strokeAlign: BorderSide.strokeAlignOutside)),
              child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      splashColor: const Color(0x3DFFFFFF),
                      highlightColor: Colors.transparent,
                      onTap: onTap,
                      child: SizedBox.fromSize(size: size, child: content)))),
          if (explained && !chosen)
            const Positioned(right: 5, top: 5, child: _Explained()),
        ])));
  }
}

class _Explained extends StatelessWidget {
  const _Explained();
  @override
  Widget build(BuildContext context) => Container(
      width: 21,
      height: 21,
      decoration: BoxDecoration(
          color: TourColors.red,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2)),
      child: const Icon(Icons.check_rounded, size: 13, color: Colors.white));
}

/// The gold button at the bottom of every screen.
class TourButton extends StatelessWidget {
  const TourButton(
      {super.key, required this.label, required this.onTap, this.arrow = true});
  final String label;
  final bool arrow;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
      child: Material(
          color: TourColors.gold,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
              splashColor: const Color(0x4DFFFFFF),
              highlightColor: Colors.transparent,
              onTap: onTap,
              child: Semantics(
                  button: true,
                  child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                                child:
                                    AfyaFitText(label, style: TourType.button)),
                            if (arrow) ...const [
                              SizedBox(width: 10),
                              Icon(Icons.arrow_forward_rounded,
                                  size: 22, color: TourColors.ink),
                            ],
                          ]))))));
}

/// Skip, beside the language switch.
class SkipPill extends StatelessWidget {
  const SkipPill({super.key, required this.onTap});
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
      color: TourColors.pill,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
          onTap: onTap,
          child: Semantics(
              button: true,
              child: Container(
                  constraints: const BoxConstraints(minWidth: 64),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  alignment: Alignment.center,
                  child: Text(AppLocalizations.of(context).onboardingSkip,
                      textScaler: TourType.large(context),
                      style: const TextStyle(
                          fontSize: 15,
                          height: 1.1,
                          fontWeight: FontWeight.w700,
                          color: Colors.white))))));
}
