// The Care motion kit (2026-12-24): decorative, played once, and still when
// the phone's "remove animations" setting is on.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';

Widget _app(Widget child, {bool still = false}) => MaterialApp(
    home: MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: Scaffold(body: Center(child: child))));

/// How far below its place the entrance still holds [text]: 0 once it rests.
double _below(WidgetTester tester, String text) => tester
    .widget<Transform>(find
        .descendant(
            of: find
                .ancestor(of: find.text(text), matching: find.byType(Appear))
                .first,
            matching: find.byType(Transform))
        .first)
    .transform
    .getTranslation()
    .y;

void main() {
  testWidgets('content is there from the first frame and ends in place',
      (tester) async {
    await tester.pumpWidget(
        _app(const Appear(index: 3, child: Text('Card', key: Key('card')))));
    expect(find.text('Card'), findsOneWidget);
    // Never see-through: a fade showed an empty page first.
    expect(
        find.descendant(
            of: find.byType(Appear),
            matching: find.byWidgetPredicate((w) =>
                w is FadeTransition || w is Opacity || w is AnimatedOpacity)),
        findsNothing);
    expect(_below(tester, 'Card'), 16);
    await tester.pumpAndSettle();
    expect(_below(tester, 'Card'), 0);
  });

  testWidgets('a list starts together and settles in order', (tester) async {
    await tester.pumpWidget(_app(const Column(children: [
      Appear(child: Text('first')),
      Appear(index: 4, child: Text('fifth')),
    ])));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_below(tester, 'first'), greaterThan(0));
    expect(_below(tester, 'first'), lessThan(_below(tester, 'fifth')));
    expect(_below(tester, 'fifth'), lessThan(16));
    await tester.pumpAndSettle();
    expect(_below(tester, 'fifth'), 0);
  });

  testWidgets('a refresh does not replay the entrance', (tester) async {
    await tester.pumpWidget(_app(const Appear(child: Text('Card'))));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(const Appear(child: Text('Card'))));
    await tester.pump();
    expect(_below(tester, 'Card'), 0);
  });

  testWidgets('scrolling back up does not replay the entrance', (tester) async {
    await tester.pumpWidget(_app(ListView(children: [
      for (var i = 0; i < 40; i++)
        Appear(index: i, child: SizedBox(height: 100, child: Text('Row $i')))
    ])));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -2500));
    await tester.pumpAndSettle();
    expect(find.text('Row 0'), findsNothing);
    final finger =
        await tester.startGesture(tester.getCenter(find.byType(ListView)));
    for (var i = 0; i < 30; i++) {
      await finger.moveBy(const Offset(0, 100));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('Row 0'), findsOneWidget);
    expect(_below(tester, 'Row 0'), 0);
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('"remove animations" holds everything still', (tester) async {
    await tester.pumpWidget(_app(
        still: true,
        Column(children: [
          const Appear(index: 5, child: Text('Card')),
          const PulseDot(color: Colors.green),
          const SuccessTick(color: Colors.green),
          const SizedBox(height: 200, child: Skeleton(count: 1)),
          Pressable(
              child: TextButton(onPressed: () {}, child: const Text('Go'))),
        ])));
    expect(_below(tester, 'Card'), 0);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('a number is right at once and rolls when it changes',
      (tester) async {
    await tester.pumpWidget(_app(const RollingNumber(3)));
    expect(find.text('3'), findsOneWidget);
    await tester.pumpWidget(_app(const RollingNumber(4)));
    await tester.pump();
    expect(find.text('4'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('3'), findsNothing);
  });

  testWidgets('sliding tabs report the tapped tab, also at large text',
      (tester) async {
    var index = 0;
    await tester.pumpWidget(StatefulBuilder(
        builder: (_, setState) => MaterialApp(
            home: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: Scaffold(
                    body: SizedBox(
                        width: 320,
                        child: SlidingTabs(
                            labels: const ['Overview', 'History', 'Files'],
                            index: index,
                            onChanged: (i) => setState(() => index = i),
                            track: Colors.white,
                            trackLine: Colors.grey,
                            pill: Colors.green,
                            active: Colors.white,
                            inactive: Colors.black)))))));
    await tester.tap(find.text('Files'));
    await tester.pumpAndSettle();
    expect(index, 2);
    expect(tester.takeException(), isNull);
  });
}
