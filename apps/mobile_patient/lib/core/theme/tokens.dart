// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'patient_glass.dart';
import 'page_transitions.dart';

/// Clock and battery icons that stay readable: dark on the app's light pages,
/// white [onBlack] (photo viewers and calls). Without it Android keeps the
/// last screen's icons, and Flutter reads the see-through app bar as dark.
SystemUiOverlayStyle patientOverlayStyle({bool onBlack = false}) =>
    SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: onBlack ? Brightness.light : Brightness.dark,
      statusBarBrightness: onBlack ? Brightness.dark : Brightness.light,
    );

/// Shared Patient visual system. Keep screen styling in these tokens.
abstract final class PatientTokens {
  // Values below marked "ref" were sampled from
  // docs/design/afyamkononi-patient-ui-reference.jpeg (a 1214 x 1295 JPEG,
  // about 216 px per phone), so they are close estimates, not exact specs.
  /// Screens are see-through: the frosted page and beadwork ring behind
  /// them come from the screen transition (FrostBackdrop, premium layer
  /// 2026-12-22).
  static const bg = Colors.transparent;
  static const surface = Colors.white;
  static const surfaceSubtle = Color(0xFFF1F5F3);
  static const surfaceAlt = Color(0xFFEEF4F1);

  /// Buttons, links and active pills. Darker than the reference's #009A73,
  /// on which white text read at 3.6:1 (product owner, 2026-12-24).
  static const primary = Color(0xFF00765A);
  static const primaryDark = primary;

  /// The reference green, for decoration and tints only.
  static const _brandGreen = Color(0xFF009A73);
  static const primaryLight = Color(0xFFDEF5ED); // ref: greeting card
  static const text = Color(0xFF10212B);
  // Small text reads at 7:1 or better on the page (product owner, 2026-12-26).
  static const textSub = Color(0xFF43504C);
  static const border = Color(0xFFE3EAEE);
  static const muted = Color(0xFF3B5650);
  static const warning = Color(0xFFB7791F);
  static const warningLight = Color(0xFFFFF6DD);
  static const info = Color(0xFF2563EB);
  static const infoLight = Color(0xFFEFF6FF);
  static const danger = Color(0xFFB42318);
  static const dangerLight = Color(0xFFFFF1F0);
  static const rose = Color(0xFFF9738F);
  static const roseLight = Color(0xFFFFE7EB);
  static const amberText = Color(0xFF996515);
  static const roseText = Color(0xFF9F1239);

  // --- AfyaMkononi reference palette (ref) ---
  static const brandTeal = Color(0xFF17607A); // wordmark
  static const brandTealSoft = Color(0xFF275C63); // tagline
  static const navy = Color(0xFF0B2A3F); // hero headline
  static const ink = Color(0xFF22364A); // tile labels
  static const greetingSub = Color(0xFF2F524E);
  static const avatarGreen = Color(0xFF0B5A45);
  static const navActive = Color(0xFF0B7253);
  static const navInactive = Color(0xFF3C505F);
  static const hint = Color(0xFF5F6B76);
  static const heroSky = Color(0xFF85DCF0);
  static const heroSkyLight = Color(0xFFD9F2F7);
  static const heroCta = Color(0xFF09738B);
  static const tealCta = Color(0xFF007F8C);
  static const mintCard = Color(0xFFE5F8F2);
  static const infoCard = Color(0xFFE9F6FC);
  static const urgentCard = Color(0xFFFCF0F2);
  static const urgentIcon = Color(0xFFDB3B43);
  static const amberCard = Color(0xFFFEF0D6);
  static const infoAccent = Color(0xFF1F5FA8); // info-card titles
  static const introBlue = Color(0xFF1D4FB8); // support-chat intro
  static const cardTint = Color(0xFFF5F7FC); // faint lilac-grey cards
  static const doctorCard = Color(0xFFEAF2FB); // video-consultation hero
  static const doctorPanel = Color(0xFFD3E4F8);
  // Service-tile icon / background pairs.
  static const tileGreen = Color(0xFF1B8A5E);
  static const tileGreenBg = Color(0xFFDFF5EA);
  static const tileBlue = Color(0xFF3075F4);
  static const tileBlueBg = Color(0xFFE4EEFD);
  static const tileRed = Color(0xFFEA324E);
  static const tileRedBg = Color(0xFFFDE8EB);
  static const tileAmber = Color(0xFFF8A626);
  static const tileAmberBg = Color(0xFFFDF0D2);
  static const tilePurple = Color(0xFF8450CF);
  static const tilePurpleBg = Color(0xFFF0E6FB);
  static const tileSlateBlue = Color(0xFF3866AB);
  static const tileSlateBlueBg = Color(0xFFE6F1F9);
  // Frosted look approved for the apps on 22 Dec 2026; the splash uses it.
  static const frostPage = Color(0xFFE9F1ED);
  static const ringStrong = Color(0x38009A73); // brand green at 22%
  static const capsule = Color(0x4DFFFFFF); // white at 30%
  static const capsuleLine = Color(0x2E009A73); // brand green at 18%

  static const softShadow = [
    BoxShadow(color: Color(0x14102A43), blurRadius: 14, offset: Offset(0, 3)),
  ];
  static const radius = 12.0;

  /// Every card, glass or solid, has these corners and stands this far from
  /// the next (product owner, 2026-12-26).
  static const cardRadius = 20.0;
  static const cardGap = 12.0;
  static const chipRadius = 9.0;
  static const navHeight = 60.0;
  static const inputHeight = 52.0;
  static const pad = 20.0;

  static const _tabular = [FontFeature.tabularFigures()];

  static ThemeData theme() {
    final scheme = ColorScheme.fromSeed(
        seedColor: _brandGreen, brightness: Brightness.light, surface: surface);
    return ThemeData(
      useMaterial3: true,
      pageTransitionsTheme: fastPageTransitions,
      scaffoldBackgroundColor: bg,
      colorScheme: scheme.copyWith(
          primary: primary,
          onPrimary: Colors.white,
          surface: surface,
          onSurface: text,
          outline: border),
      fontFamily: 'Plus Jakarta Sans',
      // One type scale (premium layer A5, 2026-12-22): 24 screen titles,
      // 17 headings, 15 body, 13 small; headings a touch tighter; digits
      // evenly spaced wherever text inherits these styles (times, counts).
      textTheme: const TextTheme(
        headlineSmall: TextStyle(
            fontSize: 24,
            height: 1.15,
            letterSpacing: -.3,
            fontWeight: FontWeight.w800,
            fontFeatures: _tabular,
            color: text),
        titleLarge: TextStyle(
            fontSize: 17,
            height: 1.25,
            letterSpacing: -.2,
            fontWeight: FontWeight.w700,
            fontFeatures: _tabular,
            color: text),
        titleMedium: TextStyle(
            fontSize: 15,
            height: 1.3,
            fontWeight: FontWeight.w600,
            fontFeatures: _tabular,
            color: text),
        bodyLarge: TextStyle(
            fontSize: 15, height: 1.45, fontFeatures: _tabular, color: text),
        bodyMedium: TextStyle(
            fontSize: 14, height: 1.45, fontFeatures: _tabular, color: textSub),
        labelLarge: TextStyle(
            fontFamily: 'Plus Jakarta Sans',
            fontSize: 15,
            fontWeight: FontWeight.w600),
      ),
      extensions: const [PatientGlass.light],
      appBarTheme: AppBarTheme(
          backgroundColor: bg,
          systemOverlayStyle: patientOverlayStyle(),
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          foregroundColor: text,
          elevation: 0,
          centerTitle: false,
          // The same 17 as the module headers (type scale, A5).
          titleTextStyle: const TextStyle(
              fontFamily: 'Plus Jakarta Sans',
              fontSize: 17,
              letterSpacing: -.2,
              fontWeight: FontWeight.w800,
              color: text)),
      bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: surface, surfaceTintColor: surface),
      cardTheme: const CardThemeData(
          color: surface, elevation: 0, margin: EdgeInsets.zero),
      dividerTheme:
          const DividerThemeData(color: border, thickness: 1, space: 1),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(radius),
            borderSide: const BorderSide(color: border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(radius),
            borderSide: const BorderSide(color: border)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(radius),
            borderSide: const BorderSide(color: primary, width: 1.5)),
        errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(radius),
            borderSide: const BorderSide(color: danger)),
        focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(radius),
            borderSide: const BorderSide(color: danger, width: 1.5)),
        hintStyle: const TextStyle(color: textSub, fontSize: 15),
      ),
      filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
              backgroundColor: primary,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(50),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(radius)),
              textStyle: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 15,
                  fontWeight: FontWeight.w600))),
      outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
              foregroundColor: primaryDark,
              minimumSize: const Size.fromHeight(50),
              side: const BorderSide(color: border),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(radius)),
              textStyle: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 15,
                  fontWeight: FontWeight.w600))),
    );
  }
}
