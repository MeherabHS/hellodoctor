// One tap opens a consultation's chat (product owner, 2026-12-26): straight to
// the text box, or, when it is booked for later, to a friendly note that says
// when it unlocks. The pages and the repositories are the real ones.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/battery_optimization.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/afya_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/consultation_chat_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/consultation_status_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/patient_chat_list_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/afya_module_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;
  late Map<String, dynamic> booking;
  late List<Map<String, dynamic>> messages;

  Map<String, dynamic> visit(Duration opensIn,
      {String status = 'CONFIRMED',
      String modality = 'CHAT',
      bool lapsed = false}) {
    final now = DateTime.now().toUtc(), open = now.add(opensIn);
    final start = open.add(const Duration(minutes: 15));
    return {
      'id': 'a1',
      'appointment_number': 'HD1',
      'doctor_id': 'd1',
      'doctor_display_name': 'Sarah Chebet',
      'primary_specialty': 'Sexual & Reproductive Health',
      'modality': modality,
      'status': status,
      'lapsed': lapsed,
      'start_time': start.toIso8601String(),
      'end_time': start.add(const Duration(minutes: 10)).toIso8601String(),
      'join': {
        'eligible': false,
        'reason': modality == 'CHAT' ? 'NOT_VIDEO' : 'NOT_YET_OPEN',
        'join_open_at': open.toIso8601String(),
        'join_close_at': start.add(const Duration(hours: 1)).toIso8601String(),
        'server_time': now.toIso8601String(),
      },
    };
  }

  setUp(() {
    server = FakeServer(tokens: {'access_token': 't'});
    messages = [];
    booking = visit(const Duration(minutes: -5));
    server.answers.addAll({
      '/patients/me/appointments': (_) => [booking],
      // Like the real one, it answers with its clock as it is now.
      '/appointments/a1': (_) => {
            ...booking,
            'join': {
              ...booking['join'] as Map<String, dynamic>,
              'server_time': DateTime.now().toUtc().toIso8601String(),
            },
          },
      '/appointments/a1/conversation': {
        'id': 'c1',
        'appointment_id': 'a1',
        'is_locked': false,
        'expires_at': '2099-01-01T00:00:00Z',
      },
      '/chat/c1/messages': (_) => messages,
      '/appointments/a1/trace-ack': <String, dynamic>{},
    });
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> show(WidgetTester tester, Widget Function() page,
      {Locale locale = const Locale('en'), double scale = 1}) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    });
    await tester.pumpWidget(MaterialApp(
        theme: PatientTokens.theme(),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: page()));
    await settle(tester);
  }

  FamilyProfilesCubit family() {
    final cubit = FamilyProfilesCubit(FamilyProfilesRepository(server.api));
    addTearDown(cubit.close);
    return cubit;
  }

  Widget messagesTab() => PatientChatListPage(
      repo: ChatRepository(server.api),
      familyProfilesCubit: family(),
      myUserId: 'me',
      onBook: (_) {});
  Widget chat({bool current = false}) => ConsultationChatPage(
      appointment: AppointmentSummaryDto.fromJson(booking),
      isCurrent: current,
      repo: BookingRepository(server.api),
      familyProfilesCubit: family(),
      myUserId: 'me');

  final textBox = find.byType(TextField);
  final note = find.textContaining("You're all set!");

  for (final locale in const [Locale('en'), Locale('sw')]) {
    testWidgets('Messages: booking a chat has our own picture ($locale)',
        (tester) async {
      var booked = 0;
      await show(
          tester,
          () => PatientChatListPage(
              repo: ChatRepository(server.api),
              familyProfilesCubit: family(),
              myUserId: 'me',
              onBook: (_) => booked++),
          locale: locale,
          scale: 1.5);
      final l =
          AppLocalizations.of(tester.element(find.byType(PatientChatListPage)));
      final button = find.ancestor(
          of: find.text(l.messagesBookChat),
          matching: find.byType(AfyaPillButton));
      await tester.ensureVisible(button);
      await settle(tester);
      Finder inside(Type type) =>
          find.descendant(of: button, matching: find.byType(type));
      expect(tester.widget<AfyaTileArt>(inside(AfyaTileArt)).name, 'bookchat');
      expect(inside(Icon), findsNothing);
      await tester.tap(button);
      expect(booked, 1);
    });
  }

  testWidgets('Messages: one tap leads to the text box', (tester) async {
    await show(tester, messagesTab);
    expect(find.textContaining('Today, '), findsOneWidget);
    await tester.tap(find.text('Sarah Chebet'));
    await settle(tester);
    expect(find.byType(ConsultationStatusPage), findsNothing);
    expect(textBox, findsOneWidget);
    expect(note, findsNothing);
    expect(
        find.text('Say hello to Sarah Chebet and share what is on your mind.'),
        findsOneWidget);
    await tester.enterText(textBox, 'Hello doctor');
    server.answers['POST /chat/c1/messages'] = {
      'id': 'm1',
      'sender_id': 'me',
      'content': 'Hello doctor',
      'sent_at': DateTime.now().toUtc().toIso8601String(),
    };
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await settle(tester);
    expect(server.asked, contains('POST /chat/c1/messages'));
    expect(find.text('Hello doctor'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('Messages: a video consultation with a message opens its chat',
      (tester) async {
    booking = visit(const Duration(days: 1), modality: 'VIDEO');
    await show(tester, () => chat(current: true));
    expect(textBox, findsOneWidget);
    expect(note, findsNothing);
  });

  testWidgets('booked for tomorrow: a friendly note, and no text box yet',
      (tester) async {
    booking = visit(const Duration(days: 1, minutes: 5));
    messages = [
      {
        'id': 'm0',
        'sender_id': 'doctor',
        'content': 'See you tomorrow!',
        'sent_at': DateTime.now().toUtc().toIso8601String(),
      }
    ];
    await show(tester, messagesTab);
    await tester.tap(find.text('Sarah Chebet'));
    await settle(tester);
    expect(textBox, findsNothing);
    expect(find.byIcon(Icons.send), findsNothing);
    expect(find.text('Booked'), findsOneWidget);
    // What the doctor wrote already can be read.
    expect(find.text('See you tomorrow!'), findsOneWidget);
    await tester.dragUntilVisible(find.text('Upload documents'),
        find.byType(ListView).last, const Offset(0, -200));
    expect(note, findsOneWidget);
    expect(find.textContaining('unlocks right here, 15 minutes before'),
        findsOneWidget);
    expect(find.text("We'll let you know"), findsOneWidget);
    expect(find.textContaining('Unlocks: Tomorrow, '), findsOneWidget);
    // More than a day away: the date says enough.
    expect(find.byKey(const ValueKey('chat-opens-in')), findsNothing);
  });

  testWidgets('it unlocks by itself and says so', (tester) async {
    booking = visit(const Duration(milliseconds: 900));
    await show(tester, () => chat(current: true));
    expect(textBox, findsNothing);
    expect(find.byKey(const ValueKey('chat-opens-in')), findsOneWidget);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1000)));
    await tester.pump(const Duration(milliseconds: 1300));
    await settle(tester);
    expect(textBox, findsOneWidget);
    expect(note, findsNothing);
    expect(find.text('Your chat is open. Say hello to Sarah Chebet!'),
        findsOneWidget);
  });

  testWidgets('a booking moved by the doctor locks and unlocks accordingly',
      (tester) async {
    booking = visit(const Duration(hours: 2));
    await show(tester, () => chat(current: true));
    expect(textBox, findsNothing);
    booking = visit(const Duration(minutes: -1));
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(textBox, findsOneWidget);
  });

  testWidgets('a copy saved yesterday does not lock a chat that is open now',
      (tester) async {
    // The saved server clock stood a day before the opening.
    booking = visit(const Duration(minutes: -5));
    (booking['join'] as Map)['server_time'] = DateTime.now()
        .toUtc()
        .subtract(const Duration(days: 1))
        .toIso8601String();
    final saved = AppointmentSummaryDto.fromJson(booking);
    expect(saved.chatOpensAt(), isNotNull);
    expect(saved.chatOpensAt(saved: true), isNull);
  });

  testWidgets('no promise of a notification when the phone shows none',
      (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        BatteryOptimization.channel,
        (_) async => {'notificationsEnabled': false, 'ignoring': true});
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(BatteryOptimization.channel, null));
    booking = visit(const Duration(days: 2));
    await show(tester, () => chat(current: true));
    await tester.dragUntilVisible(find.text('Notifications are off'),
        find.byType(ListView).last, const Offset(0, -200));
    expect(find.text("We'll let you know"), findsNothing);
  });

  testWidgets('a cancelled or missed booking opens the page that says so',
      (tester) async {
    for (final b in [
      visit(const Duration(hours: 1), status: 'CANCELLED'),
      visit(const Duration(hours: -30), lapsed: true),
    ]) {
      booking = b;
      await show(tester, messagesTab);
      if (find.text('Sarah Chebet').evaluate().isEmpty) {
        await tester.tap(find.text('Past'));
        await settle(tester);
      }
      await tester.tap(find.text('Sarah Chebet'));
      await settle(tester);
      expect(find.byType(ConsultationStatusPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('without a chat the real state shows; a failure can be retried',
      (tester) async {
    server.answers['/appointments/a1/conversation'] = 404;
    await show(tester, () => chat(current: true));
    expect(find.byType(ConsultationStatusPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());

    server.answers['/appointments/a1/conversation'] = 500;
    await show(tester, () => chat(current: true));
    expect(find.byType(ConsultationStatusPage), findsNothing);
    expect(textBox, findsNothing);
    server.answers['/appointments/a1/conversation'] = {
      'id': 'c1',
      'appointment_id': 'a1',
      'expires_at': '2099-01-01T00:00:00Z'
    };
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(textBox, findsOneWidget);
  });

  testWidgets('the chat opens at once the second time, before the server',
      (tester) async {
    await show(tester, () => chat(current: true));
    await tester.pumpWidget(const SizedBox.shrink());
    server.slow();
    await show(tester, () => chat(current: true));
    expect(textBox, findsOneWidget);
    server.go();
    await settle(tester);
  });

  testWidgets('a completed chat leads to its summary', (tester) async {
    booking = visit(const Duration(hours: -1), status: 'COMPLETED');
    await show(tester, () => chat(current: true));
    expect(find.text('View Consultation Summary'), findsOneWidget);
  });

  for (final locale in ['en', 'sw']) {
    testWidgets('the note fits a small phone with large letters ($locale)',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      booking = visit(const Duration(hours: 3));
      await show(tester, () => chat(current: true),
          locale: Locale(locale), scale: 1.5);
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView).last, const Offset(0, -2000));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(
          find.byIcon(Icons.attach_file_rounded).hitTestable(), findsOneWidget);
    });
  }
}
