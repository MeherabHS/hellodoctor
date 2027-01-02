// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_pages.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'fake_server.dart';

/// Edge cases 2027-01-01, EC-11 and EC-12: the server lists 50 messages at a
/// time. Neither app asked for the ones before, and a new message in such a
/// chat was not noticed as new, so it stayed unread.
void main() {
  final day = DateTime.utc(2027, 1, 1, 6);
  final all = <Map<String, dynamic>>[];
  void say(int n) => all.add({
        'id': 'm${'$n'.padLeft(4, '0')}',
        'sender_id': n.isEven ? 'me' : 'other',
        'content': 'Message $n',
        'sent_at': day.add(Duration(minutes: n)).toIso8601String(),
      });

  late FakeServer server;
  Future<void> open(WidgetTester tester, int count) async {
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    all.clear();
    for (var n = 1; n <= count; n++) {
      say(n);
    }
    server = FakeServer()
      ..answers['/peer-chats/c1/read'] = const {}
      ..answers['GET /peer-chats/c1/messages'] = (Map<String, dynamic> q) {
        final before = q['before_id'] as String?;
        final rows = [
          for (final m in all)
            if (before == null || (m['id'] as String).compareTo(before) < 0) m
        ];
        return rows.length > 50 ? rows.sublist(rows.length - 50) : rows;
      };
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PatientPeerChatPage(
            repo: PatientPeerRepository(server.api),
            bookingRepo: BookingRepository(server.api),
            chatId: 'c1',
            requestId: 'r1',
            peerName: 'Joy A.',
            requestStatus: 'ACCEPTED',
            myUserId: 'me')));
    await tester.pumpAndSettle();
  }

  int reads() =>
      server.asked.where((a) => a == 'POST /peer-chats/c1/read').length;
  final older = find.byKey(const ValueKey('peer-chat-older'));
  Future<void> toTheTop(WidgetTester tester, Finder last) async {
    await tester.scrollUntilVisible(last, 300,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first,
        maxScrolls: 200);
    await tester.pumpAndSettle();
  }

  testWidgets('a long chat can be read back to its first message',
      (tester) async {
    await open(tester, 120);
    expect(find.text('Message 120'), findsOneWidget,
        reason: 'opens at its end');
    await toTheTop(tester, find.text('Message 71'));
    final place = tester.getTopLeft(find.text('Message 71'));

    // What comes in goes below: the one being read stays where it is, and the
    // older ones that came on the way up are kept (EC-44).
    say(121);
    await tester.pump(const Duration(seconds: 40));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Message 71')), place);
    await toTheTop(tester, find.text('Message 1'));
    expect(older, findsNothing, reason: 'the whole chat is here');
    await tester.tap(find.byKey(const ValueKey('chat-to-newest')));
    await tester.pumpAndSettle();
    expect(find.text('Message 121'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a short chat has no button', (tester) async {
    await open(tester, 3);
    expect(find.text('Message 1'), findsOneWidget);
    expect(older, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a new message in a long chat is marked read', (tester) async {
    await open(tester, 50);
    expect(reads(), 1);
    await tester.pump(const Duration(seconds: 40));
    expect(reads(), 1, reason: 'nothing new');
    say(51);
    await tester.pump(const Duration(seconds: 40));
    await tester.pumpAndSettle();
    expect(find.text('Message 51'), findsOneWidget);
    expect(reads(), 2);

    // Not heard by the server: told again at the next look.
    server.answers['/peer-chats/c1/read'] = 503;
    say(53);
    await tester.pump(const Duration(seconds: 40));
    await tester.pumpAndSettle();
    final failed = reads();
    server.answers['/peer-chats/c1/read'] = const {};
    await tester.pump(const Duration(seconds: 40));
    await tester.pumpAndSettle();
    expect(reads(), greaterThan(failed));
    final told = reads();
    await tester.pump(const Duration(seconds: 40));
    expect(reads(), told);
    await tester.pumpWidget(const SizedBox());
  });

  test('what the newest 50 do to what is shown', () {
    PeerChatMessageDto m(int n) => PeerChatMessageDto(
        id: 'm$n',
        senderId: 'x',
        content: '',
        sentAt: day.add(Duration(minutes: n)),
        hasImage: false);
    List<PeerChatMessageDto> span(int a, int b) =>
        [for (var n = a; n <= b; n++) m(n)];
    List<String> ids(List<PeerChatMessageDto> l) => [for (final x in l) x.id];
    expect(ids(withNewestPeerMessages(null, span(3, 5))), ['m3', 'm4', 'm5']);
    expect(ids(withNewestPeerMessages(span(1, 4), span(3, 5))),
        ['m1', 'm2', 'm3', 'm4', 'm5']);
    expect(ids(withNewestPeerMessages(span(1, 2), span(8, 9))), ['m8', 'm9'],
        reason: 'the ones in between are not known');
  });
}
