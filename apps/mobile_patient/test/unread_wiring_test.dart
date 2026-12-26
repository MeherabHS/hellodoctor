import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/app.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/unread_chats.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/unread_badge.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/patient_chat_list_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/afya_module_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_repository.dart';

import 'fake_server.dart';

/// The number on Messages, in the whole signed-in app, against a server whose
/// answers change: a message from a doctor or a Peer Navigator shows a number
/// on the bar and beside its chat, until it is read (product owner,
/// 2026-12-26).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({onboardingSeenKey: '1'});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        (_) async => ['wifi']);
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
        (_) async => null);
  });

  Future<void> pass(WidgetTester tester, [int tenths = 15]) async {
    for (var i = 0; i < tenths; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  // What the server knows; each test changes it.
  late Map<String, int> doctorChats;
  late int peerUnread, notices;
  late FakeServer server;

  Map<String, Object?> visit(String id, String modality, String status) => {
        'id': id,
        'appointment_number': 'AFY-$id',
        'doctor_id': 'd-$id',
        'doctor_display_name': 'Dr. $id',
        'primary_specialty': 'General Practice',
        'modality': modality,
        'status': status,
        'chat_locked': false,
        'start_time': '2026-12-26T09:00:00Z',
        'end_time': '2026-12-26T09:10:00Z',
      };

  Map<String, Object?> unreadAnswer(Map<String, dynamic> query) {
    final mine = query['profile_id'] == 'child' ? {'kid': 7} : doctorChats;
    return {
      'total': mine.values.fold<int>(0, (a, b) => a + b),
      'conversations': [
        for (final e in mine.entries)
          if (e.value > 0)
            {
              'conversation_id': 'conv-${e.key}',
              'appointment_id': e.key,
              'unread_count': e.value
            }
      ]
    };
  }

  Future<void> signedIn(WidgetTester tester) async {
    Map<String, Object?> person(String id, String name, [String? guardian]) => {
          'id': id,
          'user_id': guardian == null ? 'me' : null,
          'guardian_patient_id': guardian,
          'full_name': name,
          'date_of_birth': '1996-01-01',
          'gender': 'OTHER',
        };
    server = FakeServer()
      ..answers.addAll({
        '/patients/me': person('self', 'Amina Test'),
        '/patients/me/profiles': [
          person('self', 'Amina Test'),
          person('child', 'Little One', 'self')
        ],
        '/patients/me/appointments': (Map<String, dynamic> q) =>
            q['profile_id'] == 'child'
                ? [visit('kid', 'CHAT', 'CONFIRMED')]
                : [
                    visit('chat', 'CHAT', 'CONFIRMED'),
                    visit('video', 'VIDEO', 'CONFIRMED'),
                    visit('quiet', 'VIDEO', 'CONFIRMED'),
                    visit('old', 'CHAT', 'COMPLETED'),
                  ],
        '/chat/unread': unreadAnswer,
        '/peer-chats': (Map<String, dynamic> _) => [
              {
                'id': 'peer-1',
                'request_id': 'r1',
                'counterpart_name': 'Wanjiku',
                'support_type': 'CHAT',
                'request_status': 'ACCEPTED',
                'start_time': '2026-12-26T09:00:00Z',
                'last_message': 'Hello',
                'last_message_at': '2026-12-26T09:05:00Z',
                'unread_count': peerUnread,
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
        '/articles': const [],
        'POST /chat/conv-chat/read': const {},
        'POST /peer-chats/peer-1/read': const {},
      });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester
        .pumpWidget(HelloDoctorPatientApp(apiClientFactory: (_) => server.api));
    await pass(tester);
    tester
        .element(find.byType(AuthEntryPage))
        .read<AuthCubit>()
        .emit(const SignedIn());
    await pass(tester, 40);
  }

  List<int> numbersIn(WidgetTester tester, Finder where) => [
        for (final b in tester.widgetList<UnreadBadge>(
            find.descendant(of: where, matching: find.byType(UnreadBadge))))
          if (b.count > 0) b.count
      ];
  List<int> onBar(WidgetTester tester) =>
      numbersIn(tester, find.byType(PatientBottomNav));
  List<int> onPage(WidgetTester tester) =>
      numbersIn(tester, find.byType(PatientChatListPage));

  setUp(() {
    doctorChats = {'chat': 2, 'video': 1, 'old': 3};
    peerUnread = 1;
    notices = 1;
  });

  testWidgets(
      'a doctor’s and a peer’s messages count on the bar and in the list',
      (tester) async {
    await signedIn(tester);
    expect(onBar(tester), [7]);

    await tester.tap(find.descendant(
        of: find.byType(PatientBottomNav),
        matching: find.byTooltip('Messages')));
    await pass(tester);
    // The peer chat, the chat consultation, and the video consultation whose
    // messages could not be found otherwise; the quiet video one stays away.
    expect(onPage(tester)..sort(), [1, 1, 2]);
    expect(find.text('Dr. video'), findsOneWidget);
    expect(find.text('Dr. quiet'), findsNothing);
    await tester.tap(find.text('Past (3)'));
    await pass(tester);
    expect(onPage(tester), [3]);

    // Read: gone at once, on the bar too, before any new answer.
    final asked = server.asked.length;
    unawaited(ChatRepository(server.api).markRead('conv-chat', 'm1'));
    unawaited(PatientPeerRepository(server.api).markRead('peer-1'));
    await pass(tester, 10);
    expect(onBar(tester), [4]);
    expect(
        server.asked.skip(asked).where((r) => r.contains('unread')), isEmpty);
  });

  testWidgets('a new message changes the number while the app is open',
      (tester) async {
    await signedIn(tester);
    doctorChats['chat'] = 5;
    await pass(tester, 20);
    expect(onBar(tester), [7], reason: 'nobody said that anything changed');
    notices = 2; // every message makes a notice; the app polls for those
    await tester.pump(const Duration(seconds: 61));
    await pass(tester);
    expect(onBar(tester), [10]);
  });

  testWidgets('the number is on the bar of the pages inside Services too',
      (tester) async {
    await signedIn(tester);
    Future<void> tab(String name) async {
      await tester.tap(find.descendant(
          of: find.byType(PatientBottomNav), matching: find.byTooltip(name)));
      await pass(tester);
    }

    await tab('Services');
    await tester.tap(find.text('Reminders').last);
    await pass(tester);
    expect(find.byType(AfyaModuleScaffold), findsOneWidget);
    expect(onBar(tester), [7]);

    // It follows what is read meanwhile, and its Messages opens the chats.
    UnreadChats.current!.read('conv-chat');
    await pass(tester);
    expect(onBar(tester), [5]);
    await tab('Messages');
    expect(find.byType(AfyaModuleScaffold), findsNothing);
    expect(find.byType(PatientChatListPage), findsOneWidget);
  });

  testWidgets(
      'another family profile shows its own chats, never the last one’s',
      (tester) async {
    await signedIn(tester);
    final family = tester
        .element(find.byType(PatientBottomNav))
        .read<FamilyProfilesCubit>();
    server.answers['/chat/unread'] = 503;
    family.setActiveProfile('child');
    await pass(tester);
    expect(onBar(tester), isEmpty, reason: 'unknown is not the other number');
    server.answers['/chat/unread'] = unreadAnswer;
    UnreadChats.current!.start();
    await pass(tester);
    expect(onBar(tester), [7]);
    expect(UnreadChats.current!.value.keys, ['conv-kid'],
        reason: 'peer chats are the account holder’s own');
  });

  testWidgets('a server without the count still shows the peers’ messages',
      (tester) async {
    doctorChats = {};
    await signedIn(tester);
    expect(onBar(tester), [1]);
    server.answers.remove('/chat/unread'); // answers 404 from now on
    peerUnread = 2;
    UnreadChats.current!.start();
    await pass(tester);
    expect(onBar(tester), [2]);
    expect(tester.takeException(), isNull);
  });
}
