import 'package:flutter/cupertino.dart';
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
      isA<CupertinoPageTransitionsBuilder>(),
    );
  });

  testWidgets('a pushed screen is fully shown after 220 ms', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: PatientTokens.theme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const Text('Next')),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    // The first frame builds the new screen offstage (hero measuring).
    final next = find.text('Next', skipOffstage: false);
    final route = ModalRoute.of(tester.element(next))!;
    expect(route.transitionDuration, const Duration(milliseconds: 220));
    expect(
      route.reverseTransitionDuration,
      const Duration(milliseconds: 180),
    );
    // The animation's clock starts on the next frame.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 219));
    expect(route.animation!.status, AnimationStatus.forward);
    await tester.pump(const Duration(milliseconds: 1));
    expect(route.animation!.status, AnimationStatus.completed);
    expect(find.text('Next'), findsOneWidget);

    Navigator.of(tester.element(find.text('Next'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(route.animation!.status, AnimationStatus.dismissed);
    await tester.pump();
    expect(find.text('Next'), findsNothing);
    expect(find.text('Open'), findsOneWidget);
  });
}
