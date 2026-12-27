// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/widgets/afya_widgets.dart';
import '../patient/modules/patient_modules.dart';
import 'onboarding_guide.dart';
import 'onboarding_parts.dart';
import 'onboarding_scene.dart';

enum TourStep { welcome, tour, finish }

/// Everything whose height depends on the language and the text size.
@immutable
class TourText {
  const TourText(
      {required this.hello,
      required this.speech,
      required this.name,
      required this.tileLabel,
      required this.welcome,
      required this.finish,
      required this.button});
  final Size hello;
  final double speech, tileLabel, welcome, finish, button;

  /// The size of the letters of a card's name in her bubble.
  final double name;
}

/// Where everything is on one screen of the onboarding, for a phone of any
/// size. On a small phone, or with large text, the page grows taller than the
/// phone and scrolls; the button stays in place.
@immutable
class TourPlan {
  const TourPlan._(
      {required this.height,
      required this.left,
      required this.width,
      required this.scene,
      required this.guide,
      required this.card,
      required this.speechBottom,
      required this.speechTail,
      required this.words,
      this.tiles = const {},
      this.picture = 0});

  final double height;

  /// The column that holds the words and cards, in the middle of a tablet.
  final double left, width;
  final SceneLook scene;
  final Rect guide;

  /// The card in her hand: its place and size as shares of her height.
  final (double x, double y, double size) card;

  /// The lower edge of her speech bubble and where its tail ends.
  final double speechBottom, speechTail;

  /// Where the words on the hill start.
  final double words;

  final Map<String, Rect> tiles;

  /// The size of the picture on a small card.
  final double picture;

  static const column = 480.0;
  static const side = 18.0, wordsSide = 26.0, gap = 8.5;
  static const controls = 40.0, controlsTop = 10.0;
  static const _tail = 20.0;

  static double columnOf(double width) => math.min(width, column);

  static const barTop = 9.0, leastPicture = 29.0;

  /// The most she is drawn at, as a share of the width.
  static const palmTallest = .857, thumbTallest = 1.1;
  static double tallest(GuidePose pose, double width) =>
      columnOf(width) *
      switch (pose) {
        GuidePose.palm => palmTallest,
        GuidePose.thumb => thumbTallest
      };

  static double barHeight(TourText text, EdgeInsets inset) =>
      barTop + text.button + math.max(inset.bottom + 12, 24);

  static double thirdOf(double column) => (column - 2 * side - 2 * gap) / 3;

  /// The land and trees behind her are smaller where she is.
  static double _far(double height, double full) =>
      (height / full).clamp(.4, 1.0);

  static TourPlan of(
      TourStep step, Size view, EdgeInsets inset, TourText text) {
    final width = columnOf(view.width);
    final left = (view.width - width) / 2;
    final top = inset.top + controlsTop + controls;
    final bar = barHeight(text, inset);
    double x(double share) => share / 411 * view.width;
    // She is smaller on a short phone, so the cards are seen too.
    final least = (view.height * .15).clamp(112.0, 150.0);

    if (step == TourStep.tour) {
      const crest = 25.0, end = 3.0, above = 8.0;
      final rest = TourTile.around + text.tileLabel;
      final fixed =
          top + above + text.speech + crest + 4 * rest + 3 * gap + end + bar;
      final free = view.height - fixed;
      final picture = ((free - .56 * width) / 4).clamp(leastPicture, 54.0);
      final stage = math.max(free - 4 * picture, least);
      final hill = top + above + text.speech + stage;
      // How deep she stands behind the hill.
      final deep = (.086 * stage).clamp(12.0, 22.0);
      final h = math.min(stage - 26 + deep, .68 * width);
      final guide = Rect.fromLTWH(
          left + math.max(0, (width - 1.32 * h) / 2) - .055 * h,
          hill + deep - h,
          h * GuidePose.palm.size.aspectRatio,
          h);
      final far = _far(h, 210);
      final third = thirdOf(width);
      final tiles = <String, Rect>{};
      var y = hill + crest;
      for (final row in homeTileRows) {
        var x = left + side;
        for (final id in row) {
          final w =
              homeTileLook(id) == AfyaTileLook.small ? third : 2 * third + gap;
          tiles[id] = Rect.fromLTWH(x, y, w, rest + picture);
          x += w + gap;
        }
        y += rest + picture + gap;
      }
      return TourPlan._(
          height: fixed + stage + 4 * picture,
          left: left,
          width: width,
          scene: SceneLook(
              hill: hill,
              land: hill - 60 * far,
              sun: guide.topLeft + Offset(.43 * h, .172 * h),
              sunSize: .328 * h,
              trees: [
                Acacia(Offset(x(376), hill - 38 * far), .62 * far),
                Acacia(Offset(-90, hill - 40 * far), .42 * far),
              ],
              birds: Offset(-90, top + 60)),
          guide: guide,
          card: (.9375, .172, .42),
          speechBottom: guide.top - 26,
          speechTail: guide.left + .58 * h,
          words: hill + crest,
          tiles: tiles,
          picture: picture);
    }

    final welcome = step == TourStep.welcome;
    const crest = 48.0;
    final words = (welcome ? text.welcome : text.finish) + 14;
    // What has to fit between the buttons at the top and the hill.
    final over = welcome ? text.hello.height + 8 : 6.0;
    final hill =
        math.max(view.height - bar - words - crest, top + over + 1.1 * least);
    final room = hill - top - over;
    final h = welcome
        ? math.min((room + 14) / 1.1, palmTallest * width)
        : math.min(room / .83, thumbTallest * width);
    final far = _far(h, welcome ? 300 : 380);
    final pose = welcome ? GuidePose.palm : GuidePose.thumb;
    final guide = Rect.fromLTWH(
        welcome
            ? left + math.max(0, (width - 1.17 * h) / 2) - .13 * h
            : left + (width - h * pose.size.aspectRatio) / 2 - 8,
        (welcome ? hill + 14 : hill + .17 * h) - h,
        h * pose.size.aspectRatio,
        h);
    return TourPlan._(
        height: hill + crest + words + bar,
        left: left,
        width: width,
        scene: SceneLook(
            hill: hill,
            land: hill - 114 * far,
            sun: guide.topLeft +
                (welcome
                    ? Offset(.466 * h, .256 * h)
                    : Offset(.54 * h, .24 * h)),
            sunSize: (welcome ? .386 : .332) * h,
            trees: welcome
                ? [
                    Acacia(Offset(x(372), hill - 82 * far), .8 * far),
                    Acacia(Offset(x(238), hill - 102 * far), .42 * far),
                  ]
                : [
                    Acacia(Offset(x(366), hill - 74 * far), far),
                    Acacia(Offset(x(40), hill - 84 * far), .7 * far),
                  ],
            birds: welcome
                ? Offset(-90, top + 60)
                : Offset(left + 58, math.max(top + 24, guide.top - 40))),
        guide: guide,
        card: (.8807, .199, .358),
        speechBottom: guide.top - .1 * h,
        speechTail: guide.left + .66 * h,
        words: hill + crest);
  }

  /// The height of her bubble's tail.
  static double get tail => _tail;
}
