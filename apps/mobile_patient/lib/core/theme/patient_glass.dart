// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

/// The frosted-glass layer of the Patient app (premium layer approved by the
/// product owner, 2026-12-22): a soft mint page with the Kenyan beadwork
/// ring behind everything, and glass cards the ring shows through. The same
/// recipe as the Care app's glass, tuned to the Patient green (#009A73).
/// Read it with `context.glass`.
@immutable
class PatientGlass extends ThemeExtension<PatientGlass> {
  const PatientGlass({
    required this.page,
    required this.ring,
    required this.card,
    required this.cardHighlight,
    required this.cardLine,
    required this.hero,
    required this.selected,
    required this.selectedLine,
    required this.selectedText,
    required this.nav,
    required this.navLine,
    required this.navText,
    required this.iconFrom,
    required this.iconTo,
    required this.shadow,
  });

  /// The page behind every screen.
  final Color page;

  /// The beadwork ring in the page's corners.
  final Color ring;

  /// Glass card fill, the bright top of its sheen, and its hairline.
  final Color card, cardHighlight, cardLine;

  /// The one card that matters most on a screen (the greeting).
  final Color hero;

  /// The active tab and selected pills: a tint, its line, its text.
  final Color selected, selectedLine, selectedText;

  /// The bottom bar's glass, its line and its inactive icons and labels.
  final Color nav, navLine, navText;

  /// The logo's green and blue, which the chosen tab's icon flows between.
  final Color iconFrom, iconTo;

  /// The soft lift under glass (outside the card only).
  final Color shadow;

  /// The bottom bar over [page]: its glass made solid. Weak phones show it as
  /// it is; others see the blurred page through it.
  Color bar(Color page) => Color.alphaBlend(nav, page);

  static const light = PatientGlass(
    page: Color(0xFFE9F1ED),
    ring: Color(0x21009A73),
    card: Color(0x75FFFFFF),
    cardHighlight: Color(0x99FFFFFF),
    cardLine: Color(0x24009A73),
    hero: Color(0x8CDFF5EA),
    selected: Color(0x24009A73),
    selectedLine: Color(0x8C009A73),
    selectedText: Color(0xFF00684F),
    nav: Color(0x8CFFFFFF),
    navLine: Color(0x26009A73),
    navText: Color(0xFF3C505F),
    iconFrom: Color(0xFF0B8F67),
    iconTo: Color(0xFF1B6C90),
    shadow: Color(0x170F3D2E),
  );

  @override
  PatientGlass copyWith({
    Color? page,
    Color? ring,
    Color? card,
    Color? cardHighlight,
    Color? cardLine,
    Color? hero,
    Color? selected,
    Color? selectedLine,
    Color? selectedText,
    Color? nav,
    Color? navLine,
    Color? navText,
    Color? iconFrom,
    Color? iconTo,
    Color? shadow,
  }) =>
      PatientGlass(
        page: page ?? this.page,
        ring: ring ?? this.ring,
        card: card ?? this.card,
        cardHighlight: cardHighlight ?? this.cardHighlight,
        cardLine: cardLine ?? this.cardLine,
        hero: hero ?? this.hero,
        selected: selected ?? this.selected,
        selectedLine: selectedLine ?? this.selectedLine,
        selectedText: selectedText ?? this.selectedText,
        nav: nav ?? this.nav,
        navLine: navLine ?? this.navLine,
        navText: navText ?? this.navText,
        iconFrom: iconFrom ?? this.iconFrom,
        iconTo: iconTo ?? this.iconTo,
        shadow: shadow ?? this.shadow,
      );

  @override
  PatientGlass lerp(PatientGlass? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return PatientGlass(
      page: c(page, other.page),
      ring: c(ring, other.ring),
      card: c(card, other.card),
      cardHighlight: c(cardHighlight, other.cardHighlight),
      cardLine: c(cardLine, other.cardLine),
      hero: c(hero, other.hero),
      selected: c(selected, other.selected),
      selectedLine: c(selectedLine, other.selectedLine),
      selectedText: c(selectedText, other.selectedText),
      nav: c(nav, other.nav),
      navLine: c(navLine, other.navLine),
      navText: c(navText, other.navText),
      iconFrom: c(iconFrom, other.iconFrom),
      iconTo: c(iconTo, other.iconTo),
      shadow: c(shadow, other.shadow),
    );
  }
}

extension PatientGlassContext on BuildContext {
  /// The glass tokens; light when a widget is shown outside the app's theme
  /// (tests).
  PatientGlass get glass =>
      Theme.of(this).extension<PatientGlass>() ?? PatientGlass.light;
}
