import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/device/light_mode.dart';
import 'package:hellodoctor_mobile/core/notifications/unread_chats.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/unread_badge.dart';

/// The red number of unread messages (product owner, 2026-12-26): what the
/// server says, gone at once when a chat is read, and never made up.
void main() {
  Map<String, UnreadChat> one(String id, int n, [String? appointment]) =>
      {id: (count: n, appointment: appointment)};

  group('the count', () {
    late UnreadChats unread;
    tearDown(() => unread.dispose());

    testWidgets('adds up its sources, and asks nothing before it starts',
        (tester) async {
      var asked = 0;
      unread = UnreadChats([
        () async {
          asked++;
          return one('a', 2, 'visit');
        },
        () async => one('p', 1),
      ]);
      await unread.refresh();
      expect((asked, unread.total), (0, 0));
      unread.start();
      await tester.pump();
      expect((asked, unread.total), (1, 3));
      expect(unread.of('p'), 1);
      expect(unread.ofAppointment('visit'), 2);
      expect(unread.ofAppointment('another'), 0);
    });

    testWidgets('keeps the last answer of a source that fails', (tester) async {
      var fails = false;
      unread = UnreadChats([
        () async => fails ? throw StateError('offline') : one('a', 2),
        () async => fails ? one('p', 5) : one('p', 1),
      ])
        ..start();
      await tester.pump();
      fails = true;
      await unread.refresh();
      expect((unread.of('a'), unread.of('p')), (2, 5));
    });

    testWidgets(
        'a read chat goes at once, and an older answer never returns it',
        (tester) async {
      final answers = <Completer<Map<String, UnreadChat>>>[];
      unread = UnreadChats([
        () => (answers..add(Completer<Map<String, UnreadChat>>())).last.future
      ])
        ..start();
      await tester.pump();
      answers[0].complete({...one('a', 2), ...one('b', 1)});
      await tester.pump();
      expect(unread.total, 3);

      final asking = unread.refresh();
      unread.read('a'); // while the question is on its way
      expect(unread.total, 1);
      answers[1].complete({...one('a', 2), ...one('b', 1)});
      await tester.pump();
      expect(unread.total, 1, reason: 'that answer was from before the read');
      answers[2].complete(one('b', 1));
      await asking;
      expect((answers.length, unread.total), (3, 1));
    });

    testWidgets('asks again when the app comes back, and not after sign-out',
        (tester) async {
      var asked = 0;
      unread = UnreadChats([
        () async {
          asked++;
          return const {};
        }
      ])
        ..start();
      await tester.pump();
      unread.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(asked, 1);
      unread.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(asked, 2);
      final gone = unread;
      expect(UnreadChats.current, gone);
      gone.dispose();
      expect(UnreadChats.current, isNull);
      await gone.refresh();
      gone.read('a');
      expect(asked, 2);
      unread = UnreadChats(const []);
    });
  });

  group('the badge', () {
    Widget shown(int count, {bool still = false}) => MaterialApp(
        home: MediaQuery(
            data: MediaQueryData(disableAnimations: still),
            child: Center(child: UnreadBadge(count))));
    final paint = find.descendant(
        of: find.byType(UnreadBadge), matching: find.byType(CustomPaint));

    testWidgets('moves once and rests; nothing is left at zero',
        (tester) async {
      await tester.pumpWidget(shown(0));
      expect(paint, findsNothing);
      for (final count in [1, 3, 120]) {
        await tester.pumpWidget(shown(count));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.hasRunningAnimations, isTrue);
        expect(paint, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.hasRunningAnimations, isFalse);
      }
      expect(UnreadBadge.label(99), '99');
      expect(UnreadBadge.label(120), '99+');
      await tester.pumpWidget(shown(0));
      await tester.pump(const Duration(milliseconds: 100));
      expect(paint, findsOneWidget);
      await tester.pumpAndSettle();
      expect(paint, findsNothing);
    });

    testWidgets('without animations the number changes at once',
        (tester) async {
      await tester.pumpWidget(shown(0, still: true));
      await tester.pumpWidget(shown(4, still: true));
      expect(tester.hasRunningAnimations, isFalse);
      expect(paint, findsOneWidget);
      await tester.pumpWidget(shown(0, still: true));
      await tester.pump();
      expect(paint, findsNothing);
    });

    test('white on its red reads well', () {
      final red = UnreadBadge.color.computeLuminance();
      expect(1.05 / (red + .05), greaterThanOrEqualTo(4.5));
    });
  });

  testWidgets('a weak phone changes the number at once', (tester) async {
    LightMode.on = true;
    addTearDown(() => LightMode.on = false);
    for (final count in [0, 2]) {
      await tester
          .pumpWidget(MaterialApp(home: Center(child: UnreadBadge(count))));
    }
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets("the doctors' bar shows it on Chats only, and says it",
      (tester) async {
    final handle = tester.ensureSemantics();
    for (final (count, said) in [
      (0, ''),
      (1, '1 unread message'),
      (4, '4 unread messages')
    ]) {
      await tester.pumpWidget(MaterialApp(
          theme: DoctorTokens.doctorTheme(),
          home: Scaffold(
              bottomNavigationBar: DoctorBottomNav(
                  selected: 1, unread: count, onSelected: (_) {}))));
      await tester.pumpAndSettle();
      expect(
          tester
              .widgetList<UnreadBadge>(find.byType(UnreadBadge))
              .map((b) => b.count),
          [0, 0, count, 0, 0]);
      expect(
          tester
              .getSemantics(find.descendant(
                  of: find.byTooltip('Chats'), matching: find.byType(InkWell)))
              .value,
          said);
    }
    handle.dispose();
  });
}
