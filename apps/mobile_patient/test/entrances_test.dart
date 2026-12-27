// A screen's contents glide in the first time it is opened after the app
// starts, and are simply there every later time (product owner, 2026-12-26).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/appear.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/entrances.dart';

class _First extends StatefulWidget {
  const _First();
  @override
  State<_First> createState() => _FirstState();
}

class _FirstState extends State<_First> {
  var tab = 0;
  @override
  Widget build(BuildContext context) => Scaffold(
          body: Column(children: [
        TextButton(
            onPressed: () => setState(() => tab = 1 - tab),
            child: const Text('switch')),
        // Neither a key nor an index tells these two apart.
        const Appear(child: Text('one')),
        const Appear(child: Text('two')),
        Appear(key: ValueKey(tab), index: 1, child: Text('tab $tab')),
      ]));
}

class _Second extends StatelessWidget {
  const _Second();
  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Column(children: [Appear(child: Text('other'))]));
}

void main() {
  final navigator = GlobalKey<NavigatorState>();

  Future<void> show(WidgetTester tester, Widget page) async {
    navigator.currentState!.push(PageRouteBuilder<void>(
        transitionDuration: Duration.zero, pageBuilder: (_, __, ___) => page));
    await tester.pump();
    await tester.pump();
  }

  Future<void> leave(WidgetTester tester) async {
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
  }

  /// How far below its place the entrance still holds [text].
  double below(WidgetTester tester, String text) => tester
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

  Future<void> start(WidgetTester tester) => tester.pumpWidget(MaterialApp(
      navigatorKey: navigator, home: const Scaffold(body: Text('start'))));

  testWidgets('a screen is revealed once, each screen for itself',
      (tester) async {
    await start(tester);
    await show(tester, const _First());
    for (final text in ['one', 'two', 'tab 0']) {
      expect(below(tester, text), greaterThan(0), reason: text);
    }
    await tester.pumpAndSettle();
    await leave(tester);

    await show(tester, const _First());
    for (final text in ['one', 'two', 'tab 0']) {
      expect(below(tester, text), 0, reason: text);
    }
    expect(tester.hasRunningAnimations, isFalse);

    // Another screen still has its own.
    await show(tester, const _Second());
    expect(below(tester, 'other'), greaterThan(0));
    await tester.pumpAndSettle();
    await leave(tester);
    await show(tester, const _Second());
    expect(below(tester, 'other'), 0);
  });

  testWidgets('a tab of the screen is revealed the first time it is chosen',
      (tester) async {
    await start(tester);
    await show(tester, const _First());
    await tester.pumpAndSettle();
    Future<void> change() async {
      await tester.tap(find.text('switch'));
      await tester.pump();
    }

    await change();
    expect(below(tester, 'tab 1'), greaterThan(0));
    await tester.pumpAndSettle();
    await change();
    expect(below(tester, 'tab 0'), 0);
    await tester.pumpAndSettle();
    await change();
    expect(below(tester, 'tab 1'), 0);
    await tester.pumpAndSettle();
  });

  testWidgets('the app started again reveals its screens again',
      (tester) async {
    await start(tester);
    await show(tester, const _Second());
    await tester.pumpAndSettle();
    await leave(tester);
    Entrances.forget();
    await show(tester, const _Second());
    expect(below(tester, 'other'), greaterThan(0));
    await tester.pumpAndSettle();
  });

  testWidgets('what comes in place of a spinner glides in once too',
      (tester) async {
    Widget page(bool ready) => MaterialApp(
        home: Scaffold(
            body: Appear(
                child: ready
                    ? const Text('content')
                    : const SizedBox(width: 9, height: 9))));
    await tester.pumpWidget(page(false));
    await tester.pumpAndSettle();
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(below(tester, 'content'), greaterThan(0));
    await tester.pumpAndSettle();
    // A reload shows the spinner and the content again, now without it.
    await tester.pumpWidget(page(false));
    await tester.pump();
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(below(tester, 'content'), 0);
  });
}
