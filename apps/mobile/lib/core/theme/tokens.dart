// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'care_colors.dart';
import 'care_glass.dart';
import 'page_transitions.dart';

abstract final class DoctorTokens {
  static const bg = Color(0xFFF5F9F7);
  static const surface = Colors.white;
  static const surfaceSubtle = Color(0xFFF0F6F3);
  // Doctor reference board, panel 1 "Sign In" button: #058152 (top) to
  // #01764B (bottom), #128359 through the label. One flat value is used.
  static const primary = Color(0xFF05804F);
  static const primaryDark = Color(0xFF01764B);
  // Board headings ("Welcome, Doctor") and body copy.
  static const navy = Color(0xFF0B1026);
  // Small text reads at 7:1 or better on the page (product owner, 2026-12-26).
  static const slate = Color(0xFF3B4152);
  static const fieldText = Color(0xFF37394A);
  static const fieldBorder = Color(0xFFE1E6EB);
  static const noticeBg = Color(0xFFE1F1F5);
  static const screen = Color(0xFFFDFDFD);
  static const primaryLight = Color(0xFFD1FAE5);
  static const text = Color(0xFF0F291E);
  static const textSub = Color(0xFF789A90);
  static const border = Color(0xFFDFECE6);
  static const muted = Color(0xFF52796F);
  static const warning = Color(0xFFF59E0B);
  static const warningLight = Color(0xFFFEF3C7);
  static const info = Color(0xFF2563EB);
  static const infoLight = Color(0xFFEFF6FF);
  static const rose = Color(0xFFFB7185);
  static const roseLight = Color(0xFFFFE4E6);
  static const danger = Color(0xFFDC2626);
  static const radius = 16.0;
  static const cardRadius = 16.0;
  static const chipRadius = 30.0;
  static const navHeight = 80.0;
  static const inputHeight = 44.0;
  static const pad = 18.0;
  static ThemeData theme() => ThemeData(
        useMaterial3: true,
        pageTransitionsTheme: fastPageTransitions,
        scaffoldBackgroundColor: screen,
        colorScheme: ColorScheme.fromSeed(seedColor: primary, surface: surface),
        fontFamily: 'Plus Jakarta Sans',
        extensions: const [CareColors.light, CareGlass.light],
        appBarTheme: const AppBarTheme(
            backgroundColor: screen,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            foregroundColor: navy,
            titleTextStyle: TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: navy)),
        filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 50),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                textStyle: const TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 16,
                    fontWeight: FontWeight.w800))),
        textButtonTheme: TextButtonThemeData(
            style: TextButton.styleFrom(
                foregroundColor: primaryDark,
                textStyle: const TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontWeight: FontWeight.w700))),
        cardTheme: const CardThemeData(
            color: surface, elevation: 0, margin: EdgeInsets.zero),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: surface,
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: border)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: border)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: primary, width: 1.5)),
        ),
      );

  /// The signed-in Doctor app: [theme] on the frosted page with the Kenyan
  /// ring (product owner, 2026-12-24). Peer Navigator, sign-in, registration
  /// and onboarding screens keep [theme].
  static ThemeData doctorTheme() => _frosted(theme(), CareColors.lightFrosted);

  /// Dark counterpart of [doctorTheme].
  static ThemeData doctorDarkTheme() =>
      _frosted(darkTheme(), CareColors.darkFrosted);

  /// See-through page and app bar over the backdrop every route carries. The
  /// see-through colour is the page's own, not black: an AppBar picks dark or
  /// light status bar icons from it.
  static ThemeData _frosted(ThemeData base, CareColors colors) {
    final glass = base.extension<CareGlass>()!;
    final clear = glass.page.withValues(alpha: 0);
    return base.copyWith(
      pageTransitionsTheme: frostedPageTransitions,
      scaffoldBackgroundColor: clear,
      appBarTheme: base.appBarTheme.copyWith(backgroundColor: clear),
      extensions: [colors, glass],
    );
  }

  /// Dark counterpart of [theme], built from the approved [CareDark] roles.
  static ThemeData darkTheme() {
    final scheme = ColorScheme.fromSeed(
            seedColor: primary,
            brightness: Brightness.dark,
            surface: CareDark.surface)
        .copyWith(
      primary: CareDark.primaryText,
      onPrimary: CareDark.onPrimaryText,
      surface: CareDark.surface,
      onSurface: CareDark.text,
      onSurfaceVariant: CareDark.secondary,
      surfaceContainerLowest: CareDark.bg,
      surfaceContainerLow: CareDark.surface,
      surfaceContainer: CareDark.raised,
      surfaceContainerHigh: CareDark.raised,
      surfaceContainerHighest: const Color(0xFF24302B),
      outline: CareDark.fieldBorder,
      outlineVariant: CareDark.border,
      error: CareDark.danger,
      errorContainer: CareDark.dangerContainer,
      onErrorContainer: CareDark.onDanger,
    );
    OutlineInputBorder outline(Color color, [double width = 1]) =>
        OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: color, width: width));
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      pageTransitionsTheme: fastPageTransitions,
      scaffoldBackgroundColor: CareDark.bg,
      colorScheme: scheme,
      fontFamily: 'Plus Jakarta Sans',
      extensions: const [CareColors.dark, CareGlass.dark],
      appBarTheme: const AppBarTheme(
          backgroundColor: CareDark.bg,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          foregroundColor: CareDark.text,
          titleTextStyle: TextStyle(
              fontFamily: 'Plus Jakarta Sans',
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: CareDark.text)),
      filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
              backgroundColor: CareDark.primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 50),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
              textStyle: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 16,
                  fontWeight: FontWeight.w800))),
      textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
              foregroundColor: CareDark.primaryText,
              textStyle: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontWeight: FontWeight.w700))),
      cardTheme: const CardThemeData(
          color: CareDark.surface, elevation: 0, margin: EdgeInsets.zero),
      dividerTheme: const DividerThemeData(color: CareDark.border),
      bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: CareDark.raised,
          surfaceTintColor: Colors.transparent),
      dialogTheme: const DialogThemeData(
          backgroundColor: CareDark.raised,
          surfaceTintColor: Colors.transparent),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: CareDark.surface,
        hintStyle: const TextStyle(color: CareDark.hint),
        border: outline(CareDark.fieldBorder),
        enabledBorder: outline(CareDark.fieldBorder),
        focusedBorder: outline(CareDark.primaryText, 1.5),
      ),
    );
  }
}
