import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/device/light_mode.dart';
import 'package:hellodoctor_mobile/core/theme/care_colors.dart';
import 'package:hellodoctor_mobile/core/theme/care_glass.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/nav_icons.dart';

/// The app's own tab icons (product owner, 2026-12-26): the chosen one fills
/// and moves once, then rests; weak phones and "remove animations" get the
/// change at once; and they stay easy to see in light and dark.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  tearDown(() => LightMode.on = false);

  Widget bar(int selected, {bool still = false}) => MaterialApp(
      theme: DoctorTokens.doctorTheme(),
      home: Builder(
          builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: still),
              child: Scaffold(
                  bottomNavigationBar: DoctorBottomNav(
                      selected: selected, onSelected: (_) {})))));

  List<double> filled(WidgetTester tester) => [
        for (final p in tester.widgetList<CustomPaint>(find.descendant(
            of: find.byType(AfyaNavIcon), matching: find.byType(CustomPaint))))
          (p.painter! as NavIconPainter).t
      ];

  testWidgets('the chosen icon fills once and comes to rest', (tester) async {
    await tester.pumpWidget(bar(0));
    expect(filled(tester), [1, 0, 0, 0, 0]);
    await tester.pumpWidget(bar(2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(filled(tester)[2], inExclusiveRange(0, 1));
    await tester.pump(const Duration(milliseconds: 500));
    expect(filled(tester), [0, 0, 1, 0, 0]);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('without animations, or on a weak phone, it changes at once',
      (tester) async {
    for (final weak in [false, true]) {
      LightMode.on = weak;
      await tester.pumpWidget(bar(0, still: !weak));
      await tester.pumpWidget(bar(4, still: !weak));
      await tester.pump();
      expect(filled(tester), [0, 0, 0, 0, 1], reason: 'weak: $weak');
      expect(tester.hasRunningAnimations, isFalse);
    }
  });

  testWidgets('every step of every icon can be drawn', (tester) async {
    for (final icon in NavIcon.values) {
      for (var t = 0.0; t <= 1; t += .05) {
        await tester.pumpWidget(CustomPaint(
            size: const Size.square(26),
            painter: NavIconPainter(icon, t,
                color: Colors.black,
                from: Colors.green,
                to: Colors.blue,
                mark: Colors.white)));
        expect(tester.takeException(), isNull);
      }
    }
  });

  for (final (name, doctor, peer) in [
    ('light', DoctorTokens.doctorTheme(), DoctorTokens.theme()),
    ('dark', DoctorTokens.doctorDarkTheme(), DoctorTokens.darkTheme()),
  ]) {
    test('the icons are easy to see ($name)', () {
      final glass = doctor.extension<CareGlass>()!;
      final care = peer.extension<CareColors>()!;
      final peerGlass = peer.extension<CareGlass>() ?? CareGlass.light;
      final doctorBar = glass.bar(glass.page),
          peerBar = peerGlass.bar(care.screen);
      for (final (role, g, capsule, bar, line) in [
        (
          'doctor',
          glass,
          Color.alphaBlend(glass.selected, doctorBar),
          doctorBar,
          glass.secondary
        ),
        (
          'peer',
          peerGlass,
          Color.alphaBlend(care.mint, peerBar),
          peerBar,
          care.navy
        ),
      ]) {
        // Shapes need 3:1 (WCAG 1.4.11).
        for (final ink in [g.iconFrom, g.iconTo]) {
          expect(_contrast(ink, capsule), greaterThanOrEqualTo(3),
              reason: '$role: chosen icon on its capsule');
          expect(_contrast(g.iconMark, ink), greaterThanOrEqualTo(3),
              reason: '$role: detail on the chosen icon');
        }
        expect(_contrast(line, bar), greaterThanOrEqualTo(3),
            reason: '$role: other icons on the bar');
      }
    });
  }
}
