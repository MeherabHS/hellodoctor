import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/theme/page_transitions.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';

/// On Android the new screen replaces the old one in one frame: fading them
/// over each other showed both, and made the phone draw two screens at once.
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

  testWidgets('opening and closing never show two screens at once',
      (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: PatientTokens.theme(),
        home: const Text('Home'),
      ),
    );

    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Text('Next')),
    );
    // The very first frame is the new screen alone, with nothing moving.
    await tester.pump();
    expect(find.text('Next'), findsOneWidget);
    expect(find.text('Home'), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
    final route = ModalRoute.of(tester.element(find.text('Next')))!;
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);

    navigator.currentState!.pop();
    await tester.pump();
    expect(find.text('Next'), findsNothing);
    expect(find.text('Home'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
