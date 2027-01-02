// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// The Peer app opens with the profile its phone kept, and the server's answer
// decides as soon as it is here (product owner, 2026-12-26: "optimizing
// speed"). Before, every start waited on an empty page.
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/cache/saved_content.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/peer/peer_pages.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';

import 'fake_server.dart';

Map<String, Object?> _profile(String name, [String status = 'APPROVED']) => {
      'id': 'peer-1',
      'full_name': name,
      'county': 'Kisumu',
      'approval_status': status,
    };

void main() {
  late FakeServer server;

  Future<void> pass(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Opens the app while the server takes its time.
  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    server = FakeServer()
      ..answers.addAll({
        for (final list in [
          '/peer/requests',
          '/peer/slots',
          '/peer/qna/questions',
          '/peer-chats',
          '/notifications'
        ])
          list: const <Object>[],
        '/peer/referral-doctors': const {
          'total': 0,
          'specialties': <Object>[],
          'doctors': <Object>[],
        },
        '/notifications/unread-count': const {'unread_count': 0},
      })
      ..slow();
    await tester.pumpWidget(BlocProvider(
        create: (_) => AuthCubit(server.api),
        child: MaterialApp(home: PeerApp(repo: PeerRepository(server.api)))));
    await pass(tester);
  }

  /// [value]: a profile, a refusal's number, or null for no connection.
  Future<void> answer(WidgetTester tester, Object? value) async {
    server.lost = value == null;
    server.answers['/peer/profile'] = value;
    server.go();
    await pass(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
  }

  final waiting = find.byType(CircularProgressIndicator);
  final home = find.textContaining('Welcome,');

  testWidgets('opens at once, then shows what the server says now',
      (tester) async {
    SavedContent.write('/peer/profile', _profile('Joy Akinyi'));
    await open(tester);
    expect(home, findsOneWidget);
    expect(find.textContaining('Joy'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('peer-tab-Profile')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Joy Akinyi'), findsWidgets);
    await answer(tester, _profile('Joy Atieno'));
    expect(find.text('Joy Atieno'), findsWidgets);
    expect(find.text('Joy Akinyi'), findsNothing);
    await close(tester);
  });

  testWidgets('an account paused since then is closed by the answer',
      (tester) async {
    SavedContent.write('/peer/profile', _profile('Joy Akinyi'));
    await open(tester);
    expect(home, findsOneWidget);
    await answer(tester, _profile('Joy Akinyi', 'SUSPENDED'));
    expect(find.text('Account paused'), findsOneWidget);
    expect(home, findsNothing);
    await close(tester);

    // And the phone remembers that: the next start does not open it.
    await open(tester);
    expect(waiting, findsOneWidget);
    expect(home, findsNothing);
    await answer(tester, _profile('Joy Akinyi'));
    expect(home, findsOneWidget);
    await close(tester);
  });

  testWidgets('a refusal closes it, a lost connection does not',
      (tester) async {
    SavedContent.write('/peer/profile', _profile('Joy Akinyi'));
    await open(tester);
    await answer(tester, 403);
    expect(find.text('Unable to load your account'), findsOneWidget);
    expect(home, findsNothing);
    await close(tester);

    for (final lost in [null, 503]) {
      await open(tester);
      await answer(tester, lost);
      expect(home, findsOneWidget, reason: '$lost');
      expect(find.text('Unable to load your account'), findsNothing);
      await close(tester);
    }
  });

  testWidgets('nothing saved: waits for the server, and can ask again',
      (tester) async {
    await open(tester);
    expect(waiting, findsOneWidget);
    await answer(tester, null);
    expect(find.text('Unable to load your account'), findsOneWidget);

    server.slow();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(waiting, findsOneWidget);
    await answer(tester, _profile('Joy Akinyi'));
    expect(home, findsOneWidget);
    await close(tester);
  });
}
