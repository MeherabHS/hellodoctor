// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import 'peer_tokens.dart';
import 'tokens.dart';

/// Dark-mode colour roles, approved 2026-12-22 (Care dark palette review).
/// Every pair used for text meets WCAG AA (4.5:1) on [surface].
abstract final class CareDark {
  static const bg = Color(0xFF0D1411);
  static const surface = Color(0xFF141D19);
  static const subtle = Color(0xFF1A2520);
  static const raised = Color(0xFF1D2924);
  static const border = Color(0xFF2A3833);
  static const fieldBorder = Color(0xFF3A4B44);
  static const text = Color(0xFFE7EFEB);
  static const body = Color(0xFFC3CFCA);
  static const secondary = Color(0xFF93A59E);
  static const hint = Color(0xFF7D9089);
  // Button fills keep the brand green; white text on it is 5.0:1.
  static const primary = Color(0xFF05804F);
  static const primaryText = Color(0xFF4FCB91);
  static const onPrimaryText = Color(0xFF06251A);
  static const highlight = Color(0xFF123A29);
  static const highlightSoft = Color(0xFF16261F);
  static const highlightLine = Color(0xFF285240);
  static const onHighlight = Color(0xFFA6E9C8);
  static const wordmark = Color(0xFF8ED8CB);
  static const warning = Color(0xFFF2B544);
  static const warningContainer = Color(0xFF3A2D10);
  static const onWarning = Color(0xFFF6D58A);
  static const info = Color(0xFF79A8FF);
  static const infoContainer = Color(0xFF16294A);
  static const onInfo = Color(0xFFB4CDFF);
  static const danger = Color(0xFFF47C7C);
  static const dangerContainer = Color(0xFF3E1A1C);
  static const onDanger = Color(0xFFF8B4B4);
  static const rose = Color(0xFFF78DA2);
  static const roseContainer = Color(0xFF3D1B25);
  static const purple = Color(0xFFB794F6);
  static const purpleContainer = Color(0xFF2B2142);
  static const onPurple = Color(0xFFD7C4FB);
  static const peachContainer = Color(0xFF3A2718);
  static const onPeach = Color(0xFFF5C9A3);
  static const available = Color(0xFF3A2F12);
  static const onAvailable = Color(0xFFF2C95C);
  static const booked = Color(0xFF172C4A);
  static const blocked = Color(0xFF222B28);
}

/// The Care app's colours for the active theme. Screens read them through
/// `context.care`, so a theme change rebuilds them in place (no route
/// is reset). The light values are the existing [DoctorTokens] and
/// [PeerTokens] constants, so light mode is unchanged.
@immutable
class CareColors extends ThemeExtension<CareColors> {
  const CareColors({
    required this.darkness,
    required this.bg,
    required this.surface,
    required this.surfaceSubtle,
    required this.primary,
    required this.primaryInk,
    required this.primaryDark,
    required this.navy,
    required this.slate,
    required this.fieldText,
    required this.fieldBorder,
    required this.noticeBg,
    required this.screen,
    required this.primaryLight,
    required this.text,
    required this.textSub,
    required this.border,
    required this.muted,
    required this.warning,
    required this.warningLight,
    required this.info,
    required this.infoLight,
    required this.rose,
    required this.roseLight,
    required this.danger,
    required this.peerGreen,
    required this.peerGreenInk,
    required this.mint,
    required this.mintSoft,
    required this.mintLine,
    required this.grey,
    required this.line,
    required this.field,
    required this.amber,
    required this.amberText,
    required this.blue,
    required this.blueText,
    required this.purple,
    required this.purpleText,
    required this.peach,
    required this.red,
    required this.redSoft,
    required this.dangerFill,
    required this.warningFill,
    required this.infoFill,
    required this.redFill,
  });

  /// 0 in light, 1 in dark; in between while the theme animates.
  final double darkness;

  // DoctorTokens roles.
  final Color bg;
  final Color surface;
  final Color surfaceSubtle;

  /// Fills: buttons, switches, the selected segment.
  final Color primary;

  /// Text and icons drawn in the primary green on a surface.
  final Color primaryInk;
  final Color primaryDark;
  final Color navy;
  final Color slate;
  final Color fieldText;
  final Color fieldBorder;
  final Color noticeBg;
  final Color screen;
  final Color primaryLight;
  final Color text;
  final Color textSub;
  final Color border;
  final Color muted;
  final Color warning;
  final Color warningLight;
  final Color info;
  final Color infoLight;
  final Color rose;
  final Color roseLight;
  final Color danger;

  // PeerTokens roles.
  /// Fills: buttons, active tab capsule.
  final Color peerGreen;

  /// Text, numbers and icons drawn in the Peer green on a surface.
  final Color peerGreenInk;
  final Color mint;
  final Color mintSoft;
  final Color mintLine;
  final Color grey;
  final Color line;
  final Color field;
  final Color amber;
  final Color amberText;
  final Color blue;
  final Color blueText;
  final Color purple;
  final Color purpleText;
  final Color peach;
  final Color red;
  final Color redSoft;

  // Solid status fills behind white text: saturated in both themes (the
  // plain status colours turn light in dark mode, for text on dark).
  final Color dangerFill;
  final Color warningFill;
  final Color infoFill;
  final Color redFill;

  bool get isDark => darkness >= 0.5;

  /// In-app illustrations that have a dark version next to them
  /// (`<name>_dark.webp`). Sign-in and onboarding art stays light.
  static const darkIllustrations = {
    'assets/doctor/schedule_empty_illustration.webp',
    'assets/doctor/schedule_header_stethoscope.webp',
    'assets/history/history_empty_clipboard.webp',
    'assets/peer/calendar_create.webp',
    'assets/peer/calendar_schedule.webp',
    'assets/peer/empty_chats.webp',
    'assets/peer/empty_notifications.webp',
    'assets/peer/empty_requests.webp',
    'assets/peer/hero_people.webp',
  };

  /// [path], or its dark version in dark mode.
  String illustration(String path) => isDark && darkIllustrations.contains(path)
      ? path.replaceFirst(RegExp(r'\.webp$'), '_dark.webp')
      : path;

  /// A one-off colour: [light] exactly as before, [dark] in dark mode.
  Color pick(Color light, Color dark) => darkness == 0
      ? light
      : darkness == 1
          ? dark
          : Color.lerp(light, dark, darkness)!;

  static const light = CareColors(
    darkness: 0,
    bg: DoctorTokens.bg,
    surface: DoctorTokens.surface,
    surfaceSubtle: DoctorTokens.surfaceSubtle,
    primary: DoctorTokens.primary,
    primaryInk: DoctorTokens.primary,
    primaryDark: DoctorTokens.primaryDark,
    navy: DoctorTokens.navy,
    slate: DoctorTokens.slate,
    fieldText: DoctorTokens.fieldText,
    fieldBorder: DoctorTokens.fieldBorder,
    noticeBg: DoctorTokens.noticeBg,
    screen: DoctorTokens.screen,
    primaryLight: DoctorTokens.primaryLight,
    text: DoctorTokens.text,
    textSub: DoctorTokens.textSub,
    border: DoctorTokens.border,
    muted: DoctorTokens.muted,
    warning: DoctorTokens.warning,
    warningLight: DoctorTokens.warningLight,
    info: DoctorTokens.info,
    infoLight: DoctorTokens.infoLight,
    rose: DoctorTokens.rose,
    roseLight: DoctorTokens.roseLight,
    danger: DoctorTokens.danger,
    peerGreen: PeerTokens.green,
    peerGreenInk: PeerTokens.green,
    mint: PeerTokens.mint,
    mintSoft: PeerTokens.mintSoft,
    mintLine: PeerTokens.mintLine,
    grey: PeerTokens.grey,
    line: PeerTokens.line,
    field: PeerTokens.field,
    amber: PeerTokens.amber,
    amberText: PeerTokens.amberText,
    blue: PeerTokens.blue,
    blueText: PeerTokens.blueText,
    purple: PeerTokens.purple,
    purpleText: PeerTokens.purpleText,
    peach: PeerTokens.peach,
    red: PeerTokens.red,
    redSoft: PeerTokens.redSoft,
    dangerFill: DoctorTokens.danger,
    warningFill: DoctorTokens.warning,
    infoFill: DoctorTokens.info,
    redFill: PeerTokens.red,
  );

  static const dark = CareColors(
    darkness: 1,
    bg: CareDark.bg,
    surface: CareDark.surface,
    surfaceSubtle: CareDark.subtle,
    primary: CareDark.primary,
    primaryInk: CareDark.primaryText,
    primaryDark: CareDark.primaryText,
    navy: CareDark.text,
    slate: CareDark.body,
    fieldText: CareDark.body,
    fieldBorder: CareDark.fieldBorder,
    noticeBg: CareDark.infoContainer,
    screen: CareDark.bg,
    primaryLight: CareDark.highlight,
    text: CareDark.text,
    textSub: CareDark.secondary,
    border: CareDark.border,
    muted: CareDark.secondary,
    warning: CareDark.warning,
    warningLight: CareDark.warningContainer,
    info: CareDark.info,
    infoLight: CareDark.infoContainer,
    rose: CareDark.rose,
    roseLight: CareDark.roseContainer,
    danger: CareDark.danger,
    peerGreen: CareDark.primary,
    peerGreenInk: CareDark.primaryText,
    mint: CareDark.highlight,
    mintSoft: CareDark.highlightSoft,
    mintLine: CareDark.highlightLine,
    grey: CareDark.secondary,
    line: CareDark.border,
    field: CareDark.subtle,
    amber: CareDark.warningContainer,
    amberText: CareDark.onWarning,
    blue: CareDark.infoContainer,
    blueText: CareDark.onInfo,
    purple: CareDark.purpleContainer,
    purpleText: CareDark.onPurple,
    peach: CareDark.peachContainer,
    red: CareDark.danger,
    redSoft: CareDark.dangerContainer,
    dangerFill: DoctorTokens.danger,
    warningFill: DoctorTokens.warning,
    infoFill: DoctorTokens.info,
    redFill: PeerTokens.red,
  );

  /// [light] for the frosted Doctor pages: the page itself is see-through
  /// and the greens, greys, reds and blues used for text are a step darker,
  /// so they stay readable on it (see test/care_glass_test.dart).
  static const lightFrosted = CareColors(
    darkness: 0,
    bg: Colors.transparent,
    surface: DoctorTokens.surface,
    surfaceSubtle: DoctorTokens.surfaceSubtle,
    primary: DoctorTokens.primary,
    primaryInk: Color(0xFF01693F),
    primaryDark: Color(0xFF01693F),
    navy: DoctorTokens.navy,
    slate: DoctorTokens.slate,
    fieldText: DoctorTokens.fieldText,
    fieldBorder: DoctorTokens.fieldBorder,
    noticeBg: DoctorTokens.noticeBg,
    screen: Colors.transparent,
    primaryLight: DoctorTokens.primaryLight,
    text: DoctorTokens.text,
    textSub: Color(0xFF48625A),
    border: DoctorTokens.border,
    muted: Color(0xFF48625A),
    warning: DoctorTokens.warning,
    warningLight: DoctorTokens.warningLight,
    info: Color(0xFF1D4ED8),
    infoLight: DoctorTokens.infoLight,
    rose: DoctorTokens.rose,
    roseLight: DoctorTokens.roseLight,
    danger: Color(0xFFB91C1C),
    peerGreen: PeerTokens.green,
    peerGreenInk: PeerTokens.green,
    mint: PeerTokens.mint,
    mintSoft: PeerTokens.mintSoft,
    mintLine: PeerTokens.mintLine,
    grey: Color(0xFF48625A),
    line: PeerTokens.line,
    field: PeerTokens.field,
    amber: PeerTokens.amber,
    amberText: PeerTokens.amberText,
    blue: PeerTokens.blue,
    blueText: PeerTokens.blueText,
    purple: PeerTokens.purple,
    purpleText: PeerTokens.purpleText,
    peach: PeerTokens.peach,
    red: Color(0xFFB91C1C),
    redSoft: PeerTokens.redSoft,
    dangerFill: DoctorTokens.danger,
    warningFill: DoctorTokens.warning,
    infoFill: DoctorTokens.info,
    redFill: PeerTokens.red,
  );

  /// [dark] for the frosted Doctor pages; its text colours already read well.
  static const darkFrosted = CareColors(
    darkness: 1,
    bg: Colors.transparent,
    surface: CareDark.surface,
    surfaceSubtle: CareDark.subtle,
    primary: CareDark.primary,
    primaryInk: CareDark.primaryText,
    primaryDark: CareDark.primaryText,
    navy: CareDark.text,
    slate: CareDark.body,
    fieldText: CareDark.body,
    fieldBorder: CareDark.fieldBorder,
    noticeBg: CareDark.infoContainer,
    screen: Colors.transparent,
    primaryLight: CareDark.highlight,
    text: CareDark.text,
    textSub: CareDark.secondary,
    border: CareDark.border,
    muted: CareDark.secondary,
    warning: CareDark.warning,
    warningLight: CareDark.warningContainer,
    info: CareDark.info,
    infoLight: CareDark.infoContainer,
    rose: CareDark.rose,
    roseLight: CareDark.roseContainer,
    danger: CareDark.danger,
    peerGreen: CareDark.primary,
    peerGreenInk: CareDark.primaryText,
    mint: CareDark.highlight,
    mintSoft: CareDark.highlightSoft,
    mintLine: CareDark.highlightLine,
    grey: CareDark.secondary,
    line: CareDark.border,
    field: CareDark.subtle,
    amber: CareDark.warningContainer,
    amberText: CareDark.onWarning,
    blue: CareDark.infoContainer,
    blueText: CareDark.onInfo,
    purple: CareDark.purpleContainer,
    purpleText: CareDark.onPurple,
    peach: CareDark.peachContainer,
    red: CareDark.danger,
    redSoft: CareDark.dangerContainer,
    dangerFill: DoctorTokens.danger,
    warningFill: DoctorTokens.warning,
    infoFill: DoctorTokens.info,
    redFill: PeerTokens.red,
  );

  @override
  CareColors copyWith() => this;

  @override
  CareColors lerp(covariant CareColors? other, double t) {
    if (other == null) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return CareColors(
      darkness: darkness + (other.darkness - darkness) * t,
      bg: l(bg, other.bg),
      surface: l(surface, other.surface),
      surfaceSubtle: l(surfaceSubtle, other.surfaceSubtle),
      primary: l(primary, other.primary),
      primaryInk: l(primaryInk, other.primaryInk),
      primaryDark: l(primaryDark, other.primaryDark),
      navy: l(navy, other.navy),
      slate: l(slate, other.slate),
      fieldText: l(fieldText, other.fieldText),
      fieldBorder: l(fieldBorder, other.fieldBorder),
      noticeBg: l(noticeBg, other.noticeBg),
      screen: l(screen, other.screen),
      primaryLight: l(primaryLight, other.primaryLight),
      text: l(text, other.text),
      textSub: l(textSub, other.textSub),
      border: l(border, other.border),
      muted: l(muted, other.muted),
      warning: l(warning, other.warning),
      warningLight: l(warningLight, other.warningLight),
      info: l(info, other.info),
      infoLight: l(infoLight, other.infoLight),
      rose: l(rose, other.rose),
      roseLight: l(roseLight, other.roseLight),
      danger: l(danger, other.danger),
      peerGreen: l(peerGreen, other.peerGreen),
      peerGreenInk: l(peerGreenInk, other.peerGreenInk),
      mint: l(mint, other.mint),
      mintSoft: l(mintSoft, other.mintSoft),
      mintLine: l(mintLine, other.mintLine),
      grey: l(grey, other.grey),
      line: l(line, other.line),
      field: l(field, other.field),
      amber: l(amber, other.amber),
      amberText: l(amberText, other.amberText),
      blue: l(blue, other.blue),
      blueText: l(blueText, other.blueText),
      purple: l(purple, other.purple),
      purpleText: l(purpleText, other.purpleText),
      peach: l(peach, other.peach),
      red: l(red, other.red),
      redSoft: l(redSoft, other.redSoft),
      dangerFill: l(dangerFill, other.dangerFill),
      warningFill: l(warningFill, other.warningFill),
      infoFill: l(infoFill, other.infoFill),
      redFill: l(redFill, other.redFill),
    );
  }
}

extension CareColorsContext on BuildContext {
  /// The Care colours of the nearest theme (light when none is set, as in
  /// tests that pump a screen without the app theme).
  CareColors get care =>
      Theme.of(this).extension<CareColors>() ?? CareColors.light;
}
