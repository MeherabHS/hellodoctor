import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/afya_bottom_nav.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/nav_icons.dart';

import 'patient_discovery_qna_correction_test.dart' show host;

/// The app's own tab icons (product owner, 2026-12-26): the chosen one fills
/// and moves once, then rests; "remove animations" is followed.
void main() {
  Widget bar(int selected, {bool still = false}) => host(Builder(
      builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: Scaffold(
              bottomNavigationBar:
                  PatientBottomNav(selected: selected, onSelected: (_) {})))));

  List<double> filled(WidgetTester tester) => [
        for (final p in tester.widgetList<CustomPaint>(find.descendant(
            of: find.byType(AfyaNavIcon), matching: find.byType(CustomPaint))))
          (p.painter! as NavIconPainter).t
      ];

  testWidgets('the chosen icon fills once and comes to rest', (tester) async {
    await tester.pumpWidget(bar(0));
    expect(filled(tester), [1, 0, 0, 0]);
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(bar(2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(filled(tester)[2], inExclusiveRange(0, 1));
    await tester.pump(const Duration(milliseconds: 500));
    expect(filled(tester), [0, 0, 1, 0]);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('without animations it changes at once', (tester) async {
    await tester.pumpWidget(bar(0, still: true));
    await tester.pumpWidget(bar(3, still: true));
    await tester.pump();
    expect(filled(tester), [0, 0, 0, 1]);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('every step of every icon can be drawn', (tester) async {
    for (final icon in NavIcon.values) {
      for (var t = 0.0; t <= 1; t += .05) {
        await tester.pumpWidget(CustomPaint(
            size: const Size.square(26),
            painter: NavIconPainter(icon, t,
                color: Colors.black, from: Colors.green, to: Colors.blue)));
        expect(tester.takeException(), isNull);
      }
    }
  });
}
