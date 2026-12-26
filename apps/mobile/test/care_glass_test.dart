// The frosted Doctor pages (2026-12-24): one theme puts the page and the
// Kenyan ring behind every signed-in Doctor screen, Peer Navigators keep the
// plain theme, and text stays readable even on top of the ring.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/theme/care_colors.dart';
import 'package:hellodoctor_mobile/core/theme/care_glass.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/kenyan_ring.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  for (final (name, theme) in [
    ('light', DoctorTokens.doctorTheme()),
    ('dark', DoctorTokens.doctorDarkTheme()),
  ]) {
    test('text reads on the frosted page, on glass and on the ring ($name)',
        () {
      final care = theme.extension<CareColors>()!;
      final glass = theme.extension<CareGlass>()!;
      final page = glass.page;
      final ring = Color.alphaBlend(glass.ring, page);
      final surfaces = {
        'page': page,
        'ring': ring,
        'card': Color.alphaBlend(glass.card, page),
        'card over the ring': Color.alphaBlend(glass.card, ring),
      };
      final inks = {
        'navy': care.navy,
        'slate': care.slate,
        'fieldText': care.fieldText,
        'text': care.text,
        'textSub': care.textSub,
        'muted': care.muted,
        'grey': care.grey,
        'primaryInk': care.primaryInk,
        'primaryDark': care.primaryDark,
        'danger': care.danger,
        'info': care.info,
        'selected tab': glass.selectedText,
      };
      for (final ink in inks.entries) {
        for (final surface in surfaces.entries) {
          expect(_contrast(ink.value, surface.value), greaterThanOrEqualTo(4.5),
              reason: '${ink.key} on ${surface.key}');
        }
      }
      expect(_contrast(Colors.white, care.primary), greaterThanOrEqualTo(4.5));
    });

    // The page shows through the bottom bar, so its icons and the chosen tab's
    // name must read on the strongest colours that can slide behind it.
    test('the bottom bar reads over anything ($name)', () {
      final care = theme.extension<CareColors>()!;
      final g = theme.extension<CareGlass>()!;
      for (final behind in [
        care.primary,
        care.surface,
        g.page,
        const Color(0xFF6A2C91), // the artwork's purple
        const Color(0xFF17110F), // and its black hair
        const Color(0xFFE03131),
      ]) {
        final bar = Color.alphaBlend(g.frost, behind);
        expect(_contrast(g.text, bar), greaterThanOrEqualTo(3),
            reason: 'icon over $behind');
        for (final (tint, ink) in [
          (g.selected, g.selectedText),
          (care.mint.withValues(alpha: .6), care.peerGreenInk),
        ]) {
          expect(_contrast(ink, Color.alphaBlend(g.pill(tint), bar)),
              greaterThanOrEqualTo(3.8),
              reason: 'name over $behind');
        }
      }
    });
  }

  Future<void> open(WidgetTester tester, ThemeData theme) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        theme: theme,
        home: const Scaffold(body: Text('Home'))));
    navigator.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Next'))));
    await tester.pumpAndSettle();
  }

  testWidgets('every Doctor page sits on the frosted page and ring',
      (tester) async {
    await open(tester, DoctorTokens.doctorTheme());
    expect(
        find.ancestor(
            of: find.text('Next'), matching: find.byType(KenyanRingBackdrop)),
        findsOneWidget);
    expect(DoctorTokens.doctorTheme().scaffoldBackgroundColor.a, 0);
    expect(DoctorTokens.doctorDarkTheme().scaffoldBackgroundColor.a, 0);
  });

  testWidgets('Peer, sign-in and onboarding pages stay plain', (tester) async {
    await open(tester, DoctorTokens.theme());
    expect(find.byType(KenyanRingBackdrop), findsNothing);
    expect(DoctorTokens.theme().scaffoldBackgroundColor, DoctorTokens.screen);
    expect(DoctorTokens.theme().extension<CareColors>(), CareColors.light);
  });
}
