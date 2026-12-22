import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/theme/page_transitions.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';

/// Screen changes finish in about 0.2 s instead of Flutter's 800 ms default.
void main() {
  test('Android uses the fast transition', () {
    final builders = PatientTokens.theme().pageTransitionsTheme.builders;
    expect(
      builders[TargetPlatform.android],
      isA<FastPageTransitionsBuilder>(),
    );
    expect(
      builders[TargetPlatform.iOS],
      // Cupertino's slide and swipe-back, over the frosted page.
      isA<FrostCupertinoPageTransitionsBuilder>(),
    );
  });

  testWidgets('opening and closing a screen each settle in under 0.3 s',
      (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: PatientTokens.theme(),
        home: const Text('Home'),
      ),
    );

    /// Fake time from now until no animation is left running.
    Future<Duration> settle() async {
      final start = tester.binding.clock.now();
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      return tester.binding.clock.now().difference(start);
    }

    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Text('Next')),
    );
    final opening = await settle();
    expect(find.text('Next'), findsOneWidget);
    final route = ModalRoute.of(tester.element(find.text('Next')))!;
    expect(route.transitionDuration, const Duration(milliseconds: 220));
    expect(
      route.reverseTransitionDuration,
      const Duration(milliseconds: 180),
    );
    expect(opening, greaterThanOrEqualTo(const Duration(milliseconds: 200)));
    expect(opening, lessThan(const Duration(milliseconds: 300)));

    navigator.currentState!.pop();
    final closing = await settle();
    expect(find.text('Next'), findsNothing);
    expect(find.text('Home'), findsOneWidget);
    expect(closing, greaterThanOrEqualTo(const Duration(milliseconds: 160)));
    expect(closing, lessThan(const Duration(milliseconds: 300)));
  });
}
