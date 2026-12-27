import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/l10n/doctor_locale.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/network/screen_refresh.dart';
import 'package:hellodoctor_mobile/core/notifications/unread_chats.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/pill_bottom_nav.dart';
import 'package:hellodoctor_mobile/core/widgets/unread_badge.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_pages.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

import 'fake_server.dart';

class _NoStore implements TokenStore {
  const _NoStore();
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

/// The number of unread messages in the whole signed-in app: patients'
/// messages to a doctor and to a Peer Navigator (product owner, 2026-12-26).
void main() {
  late Map<String, int> waiting;
  late int notices;
  late String verification;
  late FakeServer server;
  setUp(() {
    waiting = {'c1': 2, 'c2': 1};
    notices = 1;
    verification = 'VERIFIED';
  });

  Future<void> pass(WidgetTester tester, [int tenths = 25]) async {
    for (var i = 0; i < tenths; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  String part(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');

  Future<void> open(WidgetTester tester, {required bool peer}) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    server = FakeServer(tokens: {
      if (peer)
        'access_token': '${part({'alg': 'none'})}.'
            '${part({'role': 'PEER', 'user_id': 'me'})}.x'
    })
      ..answers.addAll({
        '/doctor/profile': (Map<String, dynamic> _) => {
              'user_id': 'me',
              'full_name': 'Dr. Grace Otieno',
              'license_number': 'A12345',
              'primary_specialty': 'General Practice',
              'professional_verification_status': verification,
              'qualifications': ['MBChB'],
            },
        '/doctor/duty': const {'is_on_duty': true},
        '/doctor/appointments': const [],
        '/doctor/slots': const [],
        '/doctor/qna/questions': const [],
        '/doctor/articles': const [],
        '/doctor/chats': [
          for (final id in ['c1', 'c2', 'c3'])
            {
              'id': id,
              'appointment_id': 'a-$id',
              'patient_id': 'p-$id',
              'patient_display_name': 'Patient $id',
              'last_message_at': '2026-12-26T09:00:00Z',
              'expires_at': DateTime.now()
                  .add(const Duration(hours: 5))
                  .toIso8601String(),
              'is_locked': false,
              'modality': 'CHAT',
            }
        ],
        '/chat/unread': (Map<String, dynamic> _) => {
              'conversations': [
                for (final e in waiting.entries)
                  {
                    'conversation_id': e.key,
                    'appointment_id': 'a-${e.key}',
                    'unread_count': e.value
                  }
              ]
            },
        '/peer/profile': const {
          'id': 'peer-1',
          'full_name': 'Grace Wanjiku',
          'county': 'Kisumu',
          'approval_status': 'APPROVED',
        },
        '/peer/requests': const [],
        '/peer/slots': const [],
        '/peer/qna/questions': const [],
        '/peer-chats': (Map<String, dynamic> _) => [
              for (final id in ['c1', 'c2', 'c3'])
                {
                  'id': id,
                  'request_id': 'r-$id',
                  'counterpart_name': 'Patient $id',
                  'support_type': 'CHAT',
                  'request_status': 'ACCEPTED',
                  'start_time': '2026-12-26T09:00:00Z',
                  'last_message': 'Hello',
                  'last_message_at': '2026-12-26T09:05:00Z',
                  'unread_count': waiting[id] ?? 0,
                }
            ],
        '/notifications': (Map<String, dynamic> _) => [
              for (var i = notices; i > 0; i--)
                {
                  'id': 'n$i',
                  'user_id': 'me',
                  'type': 'NEW_CHAT_MESSAGE',
                  'title': 'New message',
                  'body': 'Open the chat to read it.',
                  'created_at': '2026-12-26T09:0$i:00Z',
                  'delivery_status': 'SENT',
                }
            ],
        '/notifications/unread-count': const {'unread_count': 0},
        'POST /chat/c1/read': const {},
        'POST /peer-chats/c1/read': const {},
      });
    final api = server.api;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(DoctorLocaleScope(
        controller: DoctorLocaleController(const _NoStore()),
        child: MultiBlocProvider(
            providers: [
              BlocProvider<AuthCubit>(create: (_) => AuthCubit(api)),
              BlocProvider<DoctorCubit>(
                  create: (_) => DoctorCubit(DoctorRepository(api))),
              BlocProvider<NotificationCubit>(
                  create: (_) => NotificationCubit(NotificationRepository(api))
                    ..startPolling()),
            ],
            child: MaterialApp(
                theme: peer ? DoctorTokens.theme() : DoctorTokens.doctorTheme(),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                navigatorObservers: [screenRouteObserver],
                home: peer
                    ? PeerApp(repo: PeerRepository(api))
                    : const DoctorShell()))));
    await pass(tester);
  }

  List<int> numbers(WidgetTester tester, Finder where) => [
        for (final b in tester.widgetList<UnreadBadge>(
            find.descendant(of: where, matching: find.byType(UnreadBadge))))
          if (b.count > 0) b.count
      ];
  final bar = find.byType(PillBottomNav);

  for (final peer in [false, true]) {
    final who = peer ? 'peer' : 'doctor';
    testWidgets('$who: the number is on the bar and follows new messages',
        (tester) async {
      await open(tester, peer: peer);
      expect(numbers(tester, bar), [3]);
      expect(
          numbers(tester,
              find.descendant(of: bar, matching: find.byTooltip('Chats'))),
          [3]);
      waiting['c3'] = 4;
      notices = 2; // every message makes a notice; the app polls for those
      await tester.pump(const Duration(seconds: 61));
      await pass(tester);
      expect(numbers(tester, bar), [7]);

      final asked = server.asked.length;
      unawaited(peer
          ? PeerRepository(server.api).markRead('c1')
          : DoctorRepository(server.api).markChatRead('c1', 'm1'));
      await pass(tester, 10);
      expect(numbers(tester, bar), [5], reason: 'read: gone at once');
      expect(server.asked.skip(asked).where((r) => r.contains('/unread')),
          isEmpty);
    });
  }

  testWidgets('doctor: Home and the chat list say which chats wait',
      (tester) async {
    await open(tester, peer: false);
    expect(find.text('3 unread messages'), findsOneWidget);
    await tester.tap(find.text('Chat Consultations'));
    await pass(tester);
    expect(numbers(tester, find.byType(ChatPage))..sort(), [1, 2]);
  });

  // One place for the doctors' chats (product owner, 2026-12-26): every way
  // there opens the tab, with the bar still in reach.
  testWidgets('doctor: every way to the chats opens the Chats tab',
      (tester) async {
    await open(tester, peer: false);
    Finder tab(String name) =>
        find.descendant(of: bar, matching: find.byTooltip(name));
    for (final (from, way) in [
      ('Home', tab('Chats')),
      ('Home', find.text('Chat Consultations')),
      ('Appointments', find.byTooltip('Consultation chats')),
      ('More', find.text('Consultation Chats')),
    ]) {
      await tester.tap(tab(from));
      await pass(tester);
      await tester.ensureVisible(way);
      await pass(tester);
      await tester.tap(way);
      await pass(tester);
      expect(find.byType(ChatPage), findsOneWidget, reason: from);
      expect(tester.widget<PillBottomNav>(bar).selected, DoctorShell.chats);
      expect(find.byTooltip('Back'), findsNothing, reason: from);
      expect(Navigator.of(tester.element(bar)).canPop(), isFalse);
    }
  });

  testWidgets('peer: each chat shows its own number', (tester) async {
    await open(tester, peer: true);
    await tester
        .tap(find.descendant(of: bar, matching: find.byTooltip('Chats')));
    await pass(tester);
    expect(numbers(tester, find.byType(PeerApp))..sort(), [1, 2, 3]);
    // What the list was told also goes to the bar, without asking twice.
    waiting = {'c1': 1};
    await tester.pump(const Duration(seconds: 61));
    await pass(tester);
    expect(numbers(tester, bar), [1]);
  });

  testWidgets('a doctor who is not verified yet is never asked for',
      (tester) async {
    verification = 'PENDING';
    await open(tester, peer: false);
    expect(server.asked, isNot(contains('GET /chat/unread')));
    expect(numbers(tester, bar), isEmpty);
    expect(UnreadChats.current, isNotNull);
  });
}
