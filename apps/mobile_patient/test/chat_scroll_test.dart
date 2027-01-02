import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/chat_scroll.dart';

/// Edge cases 2027-01-01, EC-44: a chat of 500 messages and more.
void main() {
  final down = find.byKey(const ValueKey('chat-to-newest'));
  late StateSetter change;
  late int first, last, asked;
  late bool mine, answers;
  String? sending;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    (first, last, asked, mine, answers, sending) =
        (471, 520, 0, false, true, null);
    void earlier() {
      asked++;
      if (answers) change(() => first = first > 50 ? first - 50 : 1);
    }

    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: StatefulBuilder(builder: (_, set) {
      change = set;
      return ChatScroll(
          ids: [for (var n = first; n <= last; n++) '$n'],
          newestLabel: (n) => '$n new',
          ownNewest: mine,
          sending: sending == null ? null : Text(sending!),
          onEarlier: first == 1 ? null : earlier,
          earlier: first == 1
              ? null
              : TextButton(onPressed: earlier, child: const Text('Earlier')),
          itemBuilder: (_, i) => SizedBox(
              height: 40 + (first + i) % 3 * 10, child: Text('M${first + i}')));
    }))));
  }

  double at(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  testWidgets('what one reads stays where it is when messages come in',
      (tester) async {
    await open(tester);
    expect(find.text('M520'), findsOneWidget, reason: 'opens at its end');
    expect(down, findsNothing);
    change(() => last++);
    await tester.pump();
    expect(find.text('M521'), findsOneWidget, reason: 'at the end it shows');

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
    await tester.pumpAndSettle();
    final place = at(tester, 'M500');
    expect(down, findsOneWidget);
    for (var n = 1; n <= 3; n++) {
      change(() => last++);
      await tester.pump();
      expect(at(tester, 'M500'), place);
    }
    expect(find.byTooltip('3 new'), findsOneWidget);

    // All the way down by hand: they are there, in their order, and seen.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(at(tester, 'M524'), greaterThan(at(tester, 'M521')));
    expect(at(tester, 'M521'), greaterThan(at(tester, 'M520')));
    expect(down, findsNothing);
    change(() => last++);
    await tester.pump();
    expect(find.text('M525'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
    await tester.pumpAndSettle();
    expect(find.byTooltip('0 new'), findsOneWidget);
    await tester.tap(down);
    await tester.pumpAndSettle();
    expect(find.text('M525'), findsOneWidget);
    expect(down, findsNothing);
  });

  testWidgets('scrolling up brings the older ones, to the very first',
      (tester) async {
    await open(tester);
    await tester.scrollUntilVisible(find.text('M1'), 400, maxScrolls: 200);
    expect(asked, 10, reason: 'nobody tapped');
    await tester.pumpAndSettle();
    expect(find.text('Earlier'), findsNothing);
    await tester.tap(down);
    await tester.pumpAndSettle();
    expect(find.text('M520'), findsOneWidget);
  });

  testWidgets('without an answer only the button asks again', (tester) async {
    await open(tester);
    answers = false;
    await tester.scrollUntilVisible(find.text('Earlier'), 300);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(asked, 1, reason: 'not once more with every move');
    answers = true;
    await tester.tap(find.text('Earlier'));
    await tester.pumpAndSettle();
    expect(find.text('M471'), findsOneWidget, reason: 'nothing moved');
  });

  testWidgets('what one writes is shown at once', (tester) async {
    await open(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
    await tester.pumpAndSettle();
    change(() => sending = 'Sending');
    await tester.pumpAndSettle();
    expect(at(tester, 'Sending'), greaterThan(at(tester, 'M520')));

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
    await tester.pumpAndSettle();
    change(() {
      sending = null;
      mine = true;
      last++;
    });
    await tester.pumpAndSettle();
    expect(find.text('M521'), findsOneWidget);
    expect(down, findsNothing);
  });
}
