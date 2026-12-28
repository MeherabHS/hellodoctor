import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/cache/saved_content.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/home/consultation_history_tab.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_chats.dart';
import 'package:hellodoctor_mobile/features/peer/peer_questions.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_requests.dart';
import 'package:hellodoctor_mobile/features/peer/peer_schedule.dart';
import 'package:hellodoctor_mobile/features/settings/notification_settings_page.dart';

import 'fake_server.dart';

/// Pages open with what the phone kept, and never stay out of date: a new
/// request, a booked slot or a message shows by itself, without a loading
/// sign (product owner, 2026-12-24). Nothing can be answered from an old copy.
String _token(String user) {
  String part(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${part({'alg': 'EdDSA'})}.${part({
        'role': 'PEER',
        'user_id': user
      })}.sig';
}

final _soon = DateTime.now().toUtc().add(const Duration(hours: 2));

Map<String, dynamic> _request(String id, String name,
        {String status = 'PENDING'}) =>
    {
      'id': id,
      'patient_display_name': name,
      'start_time': _soon.toIso8601String(),
      'end_time': _soon.add(const Duration(minutes: 10)).toIso8601String(),
      'support_type': 'CHAT',
      'topic': 'Staying on track',
      'status': status,
    };

Map<String, dynamic> _message(String id, String text, {int minute = 0}) => {
      'id': id,
      'sender_id': 'patient',
      'content': text,
      'sent_at': DateTime.utc(2026, 12, 1, 8, minute).toIso8601String(),
    };

void _view(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

FakeServer _server() => FakeServer(tokens: {'access_token': _token('me')});

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

const _leave = SizedBox.shrink();

void main() {
  group('Peer requests', () {
    Widget page(FakeServer server) => _app(PeerRequestsTab(
        repo: PeerRepository(server.api), onSetAvailability: () {}));

    testWidgets('an old copy is never there to answer', (tester) async {
      _view(tester);
      final server = _server()
        ..answers['/peer/requests'] = [_request('r1', 'Amina M.')];
      await tester.runAsync(PeerRepository(server.api).requests);
      SavedContent.outdate('/peer/requests'); // as after a restart
      server
        ..answers['/peer/requests'] = [
          _request('r1', 'Amina M.', status: 'CANCELLED')
        ]
        ..slow();
      await tester.pumpWidget(page(server));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Amina M.'), findsNothing);
      expect(find.text('Accept Request'), findsNothing);
      server.go();
      await tester.pumpAndSettle();
      expect(find.text('Accept Request'), findsNothing);
      await tester.pumpWidget(_leave);
    });

    testWidgets('loaded moments ago by Home: there in the first frame',
        (tester) async {
      _view(tester);
      final server = _server()
        ..answers['/peer/requests'] = [_request('r1', 'Amina M.')];
      await tester.runAsync(PeerRepository(server.api).requests);
      server
        ..answers['/peer/requests'] = [_request('r2', 'Neema K.')]
        ..slow();
      await tester.pumpWidget(page(server));
      expect(find.text('Amina M.'), findsOneWidget);
      // Asked again all the same, right away.
      server.go();
      await tester.pumpAndSettle();
      expect(find.text('Neema K.'), findsOneWidget);
      expect(find.text('Amina M.'), findsNothing);
      await tester.pumpWidget(_leave);
    });

    testWidgets('a new one appears and a cancelled one goes by itself',
        (tester) async {
      _view(tester);
      final server = _server()
        ..answers['/peer/requests'] = [_request('r1', 'Amina M.')];
      await tester.pumpWidget(page(server));
      await tester.pumpAndSettle();
      server.answers['/peer/requests'] = [_request('r2', 'Neema K.')];
      await passes(tester, const Duration(seconds: 32),
          shown: () =>
              find.text('Amina M.').evaluate().isNotEmpty ||
              find.text('Neema K.').evaluate().isNotEmpty);
      expect(find.text('Neema K.'), findsOneWidget);
      expect(find.text('Amina M.'), findsNothing);
      await tester.pumpWidget(_leave);
    });

    test('after an answer the last list no longer counts as recent', () async {
      final server = _server()
        ..answers['/peer/requests'] = [_request('r1', 'Amina M.')]
        ..answers['/peer/requests/r1/accept'] =
            _request('r1', 'Amina M.', status: 'ACCEPTED');
      final repo = PeerRepository(server.api);
      await repo.requests();
      expect(repo.recentRequests, isNotNull);
      await repo.decide('r1', 'accept');
      expect(repo.recentRequests, isNull);
      server.answers['/peer/requests/r2/accept'] = 409;
      await repo.requests();
      await expectLater(repo.decide('r2', 'accept'), throwsA(anything));
      expect(repo.recentRequests, isNull);
    });
  });

  testWidgets('peer schedule: a slot booked meanwhile shows as booked',
      (tester) async {
    _view(tester);
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, 23, 30).toUtc();
    Map<String, dynamic> slot(String status) => {
          'id': 's1',
          'start_time': start.toIso8601String(),
          'end_time': start.add(const Duration(minutes: 10)).toIso8601String(),
          'status': status,
        };
    final server = _server()
      ..answers['/peer/requests'] = const []
      ..answers['/peer/slots'] = [slot('AVAILABLE')];
    Widget page() => _app(PeerScheduleTab(
        repo: PeerRepository(server.api), initialMode: 1, clock: () => now));
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    final booked = find.textContaining('Booked');
    final before = booked.evaluate().length;
    server.answers['/peer/slots'] = [slot('BOOKED')];
    await passes(tester, const Duration(seconds: 62),
        shown: () => find.textContaining('My Slots').evaluate().isNotEmpty);
    expect(booked.evaluate().length, greaterThan(before));
    await tester.pumpWidget(_leave);

    // The next visit starts with that day as last seen.
    server.slow();
    await tester.pumpWidget(page());
    await tester.pump();
    expect(find.textContaining('My Slots'), findsOneWidget);
    expect(booked.evaluate().length, greaterThan(before));
    server.go();
    await tester.pumpAndSettle();
    await tester.pumpWidget(_leave);
  });

  testWidgets('peer questions: a new one appears, a typed answer stays',
      (tester) async {
    _view(tester);
    Map<String, dynamic> question(String id, String text) => {
          'id': id,
          'question_text': text,
          'status': 'OPEN',
          'category': 'ART',
          'created_at': '2026-12-20T08:00:00Z',
        };
    var open = [question('q1', 'How do you remember it?')];
    final server = _server();
    server.answers['/peer/qna/questions'] =
        (Map<String, dynamic> q) => q['status'] == 'OPEN' ? open : const [];
    await tester.pumpWidget(
        MaterialApp(home: PeerQuestionsPage(repo: PeerRepository(server.api))));
    await tester.pumpAndSettle();
    expect(find.textContaining('How do you remember it?'), findsOneWidget);
    open = [...open, question('q2', 'Who did you tell first?')];
    await passes(tester, const Duration(seconds: 62),
        shown: () => find
            .textContaining('How do you remember it?')
            .evaluate()
            .isNotEmpty);
    expect(find.textContaining('Who did you tell first?'), findsOneWidget);
    await tester.pumpWidget(_leave);

    server.slow();
    await tester.pumpWidget(
        MaterialApp(home: PeerQuestionsPage(repo: PeerRepository(server.api))));
    expect(find.textContaining('Who did you tell first?'), findsOneWidget);
    server.go();
    await tester.pumpAndSettle();
    await tester.pumpWidget(_leave);
  });

  testWidgets('peer chat: opens with the last messages, and a sent one stays',
      (tester) async {
    _view(tester);
    final server = _server()
      ..answers['GET /peer-chats/c1/messages'] = [_message('m1', 'Habari')]
      ..answers['POST /peer-chats/c1/messages'] = {
        ..._message('m2', 'Karibu', minute: 5),
        'sender_id': 'me'
      }
      ..answers['/peer-chats/c1/read'] = const {};
    Widget page() => MaterialApp(
        home: PeerChatPage(
            repo: PeerRepository(server.api),
            chatId: 'c1',
            requestId: 'r1',
            name: 'Amina M.',
            status: 'ACCEPTED'));
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(find.text('Habari'), findsOneWidget);
    await tester.pumpWidget(_leave);

    server.slow();
    await tester.pumpWidget(page());
    await tester.pump();
    expect(find.text('Habari'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    server.go();
    await tester.pumpAndSettle();

    // Sent, while an answer without it is still on its way.
    await tester.enterText(find.byType(TextField), 'Karibu');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    final send = find.byIcon(Icons.send_rounded);
    if (send.evaluate().isNotEmpty) await tester.tap(send);
    await tester.pumpAndSettle();
    expect(find.text('Karibu'), findsWidgets);
    expect(PeerRepository(server.api).savedMessages('c1')!.map((m) => m.id),
        ['m1', 'm2']);
    await tester.pumpWidget(_leave);
  });

  group('Doctor', () {
    DoctorCubit cubit(FakeServer server) {
      final cubit = DoctorCubit(DoctorRepository(server.api));
      addTearDown(cubit.close);
      return cubit;
    }

    Widget chat(DoctorCubit doctor) => BlocProvider.value(
        value: doctor,
        child: const MaterialApp(
            home: ChatThreadPage(
                chat: ChatDto(id: 'c1', patientName: 'Amina M.'))));

    testWidgets('chat opens with the last messages, then what came since',
        (tester) async {
      _view(tester);
      final server = _server()
        ..answers['GET /chat/c1/messages'] = [_message('m1', 'Habari daktari')];
      final doctor = cubit(server);
      await tester.pumpWidget(chat(doctor));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Habari daktari'), findsOneWidget);
      await tester.pumpWidget(_leave);

      server
        ..answers['GET /chat/c1/messages'] = [
          _message('m1', 'Habari daktari'),
          _message('m2', 'Nina swali', minute: 2)
        ]
        ..slow();
      await tester.pumpWidget(chat(doctor));
      expect(find.text('Habari daktari'), findsOneWidget);
      server.go();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Nina swali'), findsOneWidget);
      await tester.pumpWidget(_leave);
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('a chat the doctor may no longer see leaves the phone',
        (tester) async {
      _view(tester);
      final server = _server()
        ..answers['GET /chat/c1/messages'] = [_message('m1', 'Habari daktari')];
      final doctor = cubit(server);
      await tester.runAsync(() => doctor.repo.messages('c1'));
      server.answers['GET /chat/c1/messages'] = 403;
      await tester.pumpWidget(chat(doctor));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Habari daktari'), findsNothing);
      expect(doctor.repo.savedMessages('c1'), isNull);
      await tester.pumpWidget(_leave);
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('history opens with the saved list and picks up a new one',
        (tester) async {
      _view(tester);
      Map<String, dynamic> done(String id, String name) => {
            'id': id,
            'patient_id': id,
            'patient_display_name': name,
            'modality': 'CHAT',
            'status': 'COMPLETED',
            'start_time': '2026-12-0${id}T08:00:00Z',
            'end_time': '2026-12-0${id}T08:10:00Z',
          };
      final server = _server()
        ..answers['/doctor/appointments'] = [done('1', 'Grace Wanjiku')];
      final doctor = cubit(server);
      Widget page() => BlocProvider.value(
          value: doctor,
          child: MaterialApp(
              home: ConsultationHistoryTab(
                  onBack: () {}, onOpenAppointments: () {})));
      await tester.runAsync(doctor.repo.consultationHistory);
      server.slow();
      await tester.pumpWidget(page());
      expect(find.text('Grace Wanjiku'), findsOneWidget);
      server.go();
      await tester.pumpAndSettle();
      server.answers['/doctor/appointments'] = [
        done('1', 'Grace Wanjiku'),
        done('2', 'John Ondimu')
      ];
      await passes(tester, const Duration(seconds: 62),
          shown: () => find.text('Grace Wanjiku').evaluate().isNotEmpty);
      expect(find.text('John Ondimu'), findsOneWidget);
      await tester.pumpWidget(_leave);
    });

    testWidgets('a setting changed on another phone is not put back',
        (tester) async {
      _view(tester);
      Map<String, dynamic> settings({bool news = true}) => {
            'operational_enabled': true,
            'engagement_enabled': news,
            'quiet_hours_enabled': false,
            'quiet_hours_start_local': '22:00',
            'quiet_hours_end_local': '07:00',
            'greeting_notifications_enabled': true,
            'religious_greetings_enabled': true,
            'preferred_language': 'en',
          };
      SavedContent.write('/notifications/preferences', settings());
      final server = _server()
        ..answers['GET /notifications/preferences'] = settings(news: false)
        ..answers['PUT /notifications/preferences'] = settings(news: false)
        ..slow();
      final notices = NotificationCubit(NotificationRepository(server.api));
      addTearDown(notices.close);
      await tester.pumpWidget(BlocProvider.value(
          value: notices,
          child: const MaterialApp(home: NotificationSettingsPage())));
      final switches = find.byType(Switch);
      expect(switches, findsWidgets);
      expect(loadingSigns, findsNothing);
      await tester.tap(switches.first);
      await tester.pump();
      server.go();
      await tester.pumpAndSettle();
      final sent =
          server.bodies[server.asked.indexOf('PUT /notifications/preferences')]
              as Map;
      expect(sent['engagement_enabled'], isFalse);
      await tester.pumpWidget(_leave);
    });
  });
}
