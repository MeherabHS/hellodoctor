// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

/// Frosted-green glass of the approved Care design (22 Dec 2026): see-through
/// cards, bottom-bar glass for every capsule and button, and the Kenyan ring.
/// Every text pair on these surfaces meets WCAG AA in the worst case, with the
/// ring at full strength behind it (see test/care_glass_test.dart).
@immutable
class CareGlass extends ThemeExtension<CareGlass> {
  const CareGlass({
    required this.page,
    required this.ring,
    required this.ringStrong,
    required this.card,
    required this.cardHighlight,
    required this.cardLine,
    required this.edge,
    required this.hero,
    required this.capsule,
    required this.capsuleLine,
    required this.selected,
    required this.selectedLine,
    required this.selectedText,
    required this.action,
    required this.actionLine,
    required this.actionText,
    required this.nav,
    required this.navLine,
    required this.frost,
    required this.frostLine,
    required this.iconFrom,
    required this.iconTo,
    required this.iconMark,
    required this.text,
    required this.body,
    required this.secondary,
    required this.shadow,
  });

  /// Page behind the glass (the ring sits on it).
  final Color page;

  /// The Kenyan ring, already at its approved strength.
  final Color ring;

  /// The ring as the splash's centrepiece, framing the logo.
  final Color ringStrong;
  final Color card;

  /// Top of the card's soft vertical sheen.
  final Color cardHighlight;
  final Color cardLine;

  /// The thin bright top edge of real glass.
  final Color edge;
  final Color hero;

  /// Bottom-bar glass used by every capsule and button.
  final Color capsule;
  final Color capsuleLine;

  /// The active-tab tint: selected capsule, active tab.
  final Color selected;
  final Color selectedLine;
  final Color selectedText;

  /// The one main action per screen: active-tab glass, a step stronger.
  final Color action;
  final Color actionLine;
  final Color actionText;
  final Color nav;
  final Color navLine;

  /// The bottom bar where the blurred page shows through it: a breath of mint,
  /// so that it keeps its shape on a white page, and its bright rim.
  final Color frost, frostLine;

  /// The chosen tab on that glass: [tint] on a denser pane, so that its name
  /// reads whatever slides behind it.
  Color pill(Color tint) => Color.alphaBlend(tint, page.withValues(alpha: .75));

  /// The logo's green and blue, which the chosen tab's icon flows between, and
  /// the detail drawn on them.
  final Color iconFrom, iconTo, iconMark;

  /// The bottom bar over [page], made solid, for phones without the blur.
  Color bar(Color page) => Color.alphaBlend(nav, page);

  /// Text on glass. Dark mode is slightly softer than plain surfaces.
  final Color text;
  final Color body;
  final Color secondary;
  final Color shadow;

  static const light = CareGlass(
    page: Color(0xFFE9F1ED),
    // Half as strong as before: it stays behind the page (product owner,
    // 2026-12-26).
    ring: Color(0x0F05804F), // 6%
    ringStrong: Color(0x3805804F), // 22%
    card: Color(0x61FFFFFF), // 38%
    cardHighlight: Color(0x8CFFFFFF), // 55%
    cardLine: Color(0x2105804F), // 13%
    edge: Color(0xD9FFFFFF), // 85%
    hero: Color(0x66DAEDE9), // 40%
    capsule: Color(0x4DFFFFFF), // 30%
    capsuleLine: Color(0x2E05804F), // 18%
    selected: Color(0x1F05804F), // 12%
    selectedLine: Color(0x8C05804F), // 55%
    selectedText: Color(0xFF015C3A),
    action: Color(0x2E05804F), // 18%
    actionLine: Color(0x8C05804F), // 55%
    actionText: Color(0xFF015C3A),
    nav: Color(0x6BFFFFFF), // 42%
    navLine: Color(0x2405804F), // 14%
    frost: Color(0x70D8F1E6), // 44%
    frostLine: Color(0xCCFFFFFF), // 80%
    iconFrom: Color(0xFF0B8F67),
    iconTo: Color(0xFF1B6C90),
    iconMark: Color(0xFFFFFFFF),
    text: Color(0xFF0B1026),
    body: Color(0xFF3B4152),
    secondary: Color(0xFF3A5149),
    shadow: Color(0x140F3D2E), // 8%
  );

  static const dark = CareGlass(
    page: Color(0xFF0D1411),
    ring: Color(0x0C4FCB91), // 5%
    ringStrong: Color(0x334FCB91), // 20%
    card: Color(0x164FCB91), // 8.5%
    cardHighlight: Color(0x0DFFFFFF), // 5%
    cardLine: Color(0x1CA7E9C8), // 11%
    edge: Color(0x0FFFFFFF), // 6%
    hero: Color(0x8C123A29), // 55%
    capsule: Color(0x0BFFFFFF), // 4.5%
    capsuleLine: Color(0x24A7E9C8), // 14%
    selected: Color(0x2E4FCB91), // 18%
    selectedLine: Color(0x8C4FCB91), // 55%
    selectedText: Color(0xFF8FE0B8),
    action: Color(0x384FCB91), // 22%
    actionLine: Color(0x994FCB91), // 60%
    actionText: Color(0xFFA6E9C8),
    nav: Color(0x9E14201A), // 62%
    navLine: Color(0x1AA7E9C8), // 10%
    frost: Color(0x8C203D31), // 55%
    frostLine: Color(0x33A7E9C8), // 20%
    iconFrom: Color(0xFF4FCB91),
    iconTo: Color(0xFF62B4DC),
    iconMark: Color(0xFF0D1411),
    text: Color(0xFFDCE6E1),
    body: Color(0xFFB9C6C0),
    secondary: Color(0xFFAEBEB7),
    shadow: Color(0x00000000),
  );

  @override
  CareGlass copyWith() => this;

  @override
  CareGlass lerp(covariant CareGlass? other, double t) {
    if (other == null) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return CareGlass(
      page: l(page, other.page),
      ring: l(ring, other.ring),
      ringStrong: l(ringStrong, other.ringStrong),
      card: l(card, other.card),
      cardHighlight: l(cardHighlight, other.cardHighlight),
      cardLine: l(cardLine, other.cardLine),
      edge: l(edge, other.edge),
      hero: l(hero, other.hero),
      capsule: l(capsule, other.capsule),
      capsuleLine: l(capsuleLine, other.capsuleLine),
      selected: l(selected, other.selected),
      selectedLine: l(selectedLine, other.selectedLine),
      selectedText: l(selectedText, other.selectedText),
      action: l(action, other.action),
      actionLine: l(actionLine, other.actionLine),
      actionText: l(actionText, other.actionText),
      nav: l(nav, other.nav),
      navLine: l(navLine, other.navLine),
      frost: l(frost, other.frost),
      frostLine: l(frostLine, other.frostLine),
      iconFrom: l(iconFrom, other.iconFrom),
      iconTo: l(iconTo, other.iconTo),
      iconMark: l(iconMark, other.iconMark),
      text: l(text, other.text),
      body: l(body, other.body),
      secondary: l(secondary, other.secondary),
      shadow: l(shadow, other.shadow),
    );
  }
}

extension CareGlassContext on BuildContext {
  /// The frosted-glass colours of the nearest theme (light when unset).
  CareGlass get glass =>
      Theme.of(this).extension<CareGlass>() ?? CareGlass.light;
}
