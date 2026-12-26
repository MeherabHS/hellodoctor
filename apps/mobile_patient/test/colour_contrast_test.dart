// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/theme/patient_glass.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_scene.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_widgets.dart';

double contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance(), b.computeLuminance());
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

// Product owner, 2026-12-24: darker green buttons and grey text, so that
// both read at 4.5:1 or better.
void main() {
  test('white text reads on every green button', () {
    for (final green in [
      PatientTokens.primary,
      AuthColors.buttonTop,
      AuthColors.buttonBottom,
      AuthColors.resetButton,
      FacColors.chipOn,
    ]) {
      expect(contrast(Colors.white, green), greaterThanOrEqualTo(4.5));
    }
  });

  test('green and grey text read on the page, glass and tinted cards', () {
    const page = PatientTokens.frostPage;
    for (final behind in [
      page,
      Color.alphaBlend(PatientGlass.light.card, page),
      Colors.white,
      PatientTokens.surfaceSubtle,
      PatientTokens.primaryLight,
      PatientTokens.mintCard,
      PatientTokens.amberCard,
    ]) {
      for (final ink in [
        PatientTokens.primary,
        PatientTokens.textSub,
        AuthColors.link,
        FacColors.open,
        FacColors.muted,
      ]) {
        expect(contrast(ink, behind), greaterThanOrEqualTo(4.5),
            reason: '$ink on $behind');
      }
    }
  });

  // The page shows through the bottom bar, so its icons and the chosen tab's
  // name must read on the strongest colours that can slide behind it.
  test('the bottom bar reads over anything', () {
    const g = PatientGlass.light;
    for (final behind in const [
      Colors.white,
      PatientTokens.primary,
      Color(0xFF6A2C91), // the artwork's purple
      Color(0xFF17110F), // and its black hair
      Color(0xFFFFC62E),
      Color(0xFFE03131),
    ]) {
      final bar = Color.alphaBlend(g.frost, behind);
      expect(contrast(PatientTokens.text, bar), greaterThanOrEqualTo(3),
          reason: 'icon over $behind');
      expect(
          contrast(g.selectedText, Color.alphaBlend(g.pill(g.selected), bar)),
          greaterThanOrEqualTo(3.8),
          reason: 'name over $behind');
    }
  });
}
