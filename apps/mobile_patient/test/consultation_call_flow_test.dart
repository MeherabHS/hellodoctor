// The product owner's demo consultations (2026-12-28): the waiting room says
// when the doctor is in the call, the doctor's messages stay in Messages, and
// the call's buttons keep clear of the phone's own bars. The pages and the
// repositories are the real ones.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/unread_chats.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/video/call_in_progress.dart';
import 'package:hellodoctor_mobile_patient/core/video/call_service.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/unread_badge.dart';
import 'package:hellodoctor_mobile_patient/dev/preview_agora_engine.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/waiting_room_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/patient_chat_list_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/consultation/call_again.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/video/agora_call_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'fake_server.dart';

class _Kept implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

/// The sign-in is renewed the first [times] the call is asked for.
class _Renewed extends BookingRepository {
  _Renewed(super.api, this.times);
  int times, asked = 0;
  @override
  Future<RtcSessionDto> mintRtcToken(String appointmentId) {
    asked++;
    if (times-- > 0) {
      throw const ApiException(409, 'Retry', code: 'SESSION_RENEWED');
    }
    return super.mintRtcToken(appointmentId);
  }
}

void main() {
  late FakeServer server;

  Map<String, dynamic> visit(
      {String status = 'CONFIRMED',
      bool? doctorIn,
      bool open = true,
      bool? messages,
      Duration chatEnds = const Duration(minutes: 40)}) {
    final now = DateTime.now().toUtc();
    final start = now.add(Duration(minutes: open ? 8 : 30));
    return {
      'id': 'a1',
      'appointment_number': 'HD1',
      'doctor_id': 'd1',
      'doctor_display_name': 'Sarah Chebet',
      'primary_specialty': 'General Practice',
      'modality': 'VIDEO',
      'status': status,
      'start_time': start.toIso8601String(),
      'end_time': start.add(const Duration(minutes: 10)).toIso8601String(),
      'chat_expires_at': now.add(chatEnds).toIso8601String(),
      'chat_locked': false,
      if (messages != null) 'chat_has_messages': messages,
      if (doctorIn != null) 'doctor_in_call': doctorIn,
      'join': {
        'eligible': open,
        'reason': open ? 'OK' : 'NOT_YET_OPEN',
        'join_open_at':
            start.subtract(const Duration(minutes: 15)).toIso8601String(),
        'join_close_at': start.add(const Duration(hours: 1)).toIso8601String(),
        'server_time': now.toIso8601String(),
      },
    };
  }

  setUp(() => server = FakeServer(tokens: {'access_token': 't'}));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> show(WidgetTester tester, Widget page,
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
        home: page));
    await settle(tester);
  }

  FamilyProfilesCubit family() {
    final cubit = FamilyProfilesCubit(FamilyProfilesRepository(server.api));
    addTearDown(cubit.close);
    return cubit;
  }

  group('the waiting room', () {
    Widget room(Map<String, dynamic> booking) => WaitingRoomPage(
        appointment: AppointmentSummaryDto.fromJson(booking),
        repo: BookingRepository(server.api),
        familyProfilesCubit: family());
    final joined = find.byKey(const Key('doctor-is-waiting'));

    testWidgets('says that the doctor joined, and stops when the doctor leaves',
        (tester) async {
      var now = visit();
      server.answers['/appointments/a1'] = (_) => now;
      await show(tester, room(now));
      expect(find.text('Waiting for doctor to join'), findsOneWidget);
      expect(joined, findsNothing);

      now = visit(doctorIn: true);
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      expect(joined, findsOneWidget);
      expect(find.text('Your doctor has joined'), findsOneWidget);
      expect(find.text('Sarah Chebet is in the call. You can join now.'),
          findsOneWidget);
      expect(find.text('Waiting for doctor to join'), findsNothing);
      expect(find.text('Join Video Call'), findsOneWidget,
          reason: 'one button for one thing');
      expect(find.text('Join Video Call').hitTestable(), findsOneWidget);

      now = visit(doctorIn: false);
      await tester.pump(const Duration(seconds: 16));
      await settle(tester);
      expect(joined, findsNothing);
      expect(find.text('Waiting for doctor to join'), findsOneWidget);
    });

    testWidgets('never offers a room that is not open, or that is over',
        (tester) async {
      server.answers['/appointments/a1'] =
          (_) => visit(doctorIn: true, open: false);
      await show(tester, room(visit(open: false)));
      await tester.pump(const Duration(seconds: 16));
      await settle(tester);
      expect(joined, findsNothing);

      server.answers['/appointments/a1'] =
          (_) => visit(doctorIn: true, status: 'COMPLETED');
      await tester.pump(const Duration(seconds: 16));
      await settle(tester);
      expect(joined, findsNothing);
    });

    testWidgets('an older server that does not say leaves it as it was',
        (tester) async {
      server.answers['/appointments/a1'] = (_) => visit();
      await show(tester, room(visit()));
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      expect(joined, findsNothing);
      expect(find.text('Waiting for doctor to join'), findsOneWidget);
    });

    for (final locale in ['en', 'sw']) {
      testWidgets('fits a small phone with large letters ($locale)',
          (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        server.answers['/appointments/a1'] = (_) => visit(doctorIn: true);
        await show(tester, room(visit()), locale: Locale(locale), scale: 1.5);
        await tester.pump(const Duration(seconds: 6));
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(joined, findsOneWidget);
      });
    }
  });

  group('Messages', () {
    Widget tab() => PatientChatListPage(
        repo: ChatRepository(server.api),
        familyProfilesCubit: family(),
        myUserId: 'me',
        onBook: (_) {});
    final card = find.text('Sarah Chebet');
    Future<(bool, bool)> places(
        WidgetTester tester, Map<String, dynamic> booking) async {
      server.answers['/patients/me/appointments'] = (_) => [booking];
      await show(tester, tab());
      final active = card.evaluate().isNotEmpty;
      await tester.tap(find.text('Past'));
      await settle(tester);
      return (active, card.evaluate().isNotEmpty);
    }

    testWidgets('a finished video consultation stays while its chat is open',
        (tester) async {
      expect(await places(tester, visit(status: 'COMPLETED', messages: true)),
          (true, false));
    });

    testWidgets('once its chat has closed, what was written is under Past',
        (tester) async {
      expect(
          await places(
              tester,
              visit(
                  status: 'COMPLETED',
                  messages: true,
                  chatEnds: const Duration(minutes: -1))),
          (false, true));
    });

    testWidgets('a closed one that nobody wrote in is not listed',
        (tester) async {
      expect(
          await places(
              tester,
              visit(
                  status: 'COMPLETED',
                  messages: false,
                  chatEnds: const Duration(minutes: -1))),
          (false, false));
    });

    testWidgets('one still to come is listed once somebody wrote',
        (tester) async {
      expect(await places(tester, visit(messages: false)), (false, false));
    });

    testWidgets('and then under Active', (tester) async {
      expect(await places(tester, visit(messages: true)), (true, false));
    });
  });

  group('the call', () {
    Widget call() => AgoraCallPage(
        appointmentId: 'a1',
        repo: BookingRepository(server.api),
        engine: PreviewAgoraEngine(),
        requestPermissions: () async => true,
        loadChat: () async => const Text('chat'));

    setUp(() {
      server.answers['/consultations/a1/rtc-token'] = {
        'channel_name': 'c',
        'app_id': 'a',
        'token': 't',
        'uid': 1,
        'expires_in': 3600,
      };
      server.answers['/consultations/a1/telemetry/events'] =
          <String, dynamic>{};
    });

    // Edge cases 2027-01-01, EC-16: this said "already live in another
    // consultation", without Retry.
    testWidgets('opens although the sign-in is renewed just then',
        (tester) async {
      Widget page(BookingRepository repo) => AgoraCallPage(
          key: ValueKey(repo),
          appointmentId: 'a1',
          repo: repo,
          engine: PreviewAgoraEngine(),
          requestPermissions: () async => true);
      final once = _Renewed(server.api, 1);
      await show(tester, page(once));
      expect(once.asked, 2);
      expect(find.byIcon(Icons.mic), findsOneWidget);

      final twice = _Renewed(server.api, 2);
      await show(tester, page(twice));
      expect(twice.asked, 2, reason: 'asked again once, not for ever');
      expect(find.textContaining('Your session was renewed'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(twice.asked, 3);
      expect(find.byIcon(Icons.mic), findsOneWidget);
    });

    testWidgets('its buttons and picture keep clear of the phone\'s own bars',
        (tester) async {
      tester.view.physicalSize = const Size(384, 832);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 48);
      tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 48);
      addTearDown(tester.view.reset);
      await show(tester, call());
      for (final button in [
        find.byIcon(Icons.mic),
        find.byIcon(Icons.cameraswitch_outlined),
        find.byKey(const ValueKey('call-open-chat')),
        find.byKey(const ValueKey('call-leave')),
      ]) {
        expect(tester.getRect(button).bottom, lessThanOrEqualTo(832 - 48));
      }
      expect(tester.getRect(find.byType(ClipRRect).first).top,
          greaterThanOrEqualTo(32));
    });

    testWidgets('its buttons fit the narrowest phone', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await show(tester, call());
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.byIcon(Icons.mic)).left, greaterThan(0));
      expect(tester.getRect(find.byKey(const ValueKey('call-leave'))).right,
          lessThan(320));
    });

    testWidgets('unread messages are counted on the chat button',
        (tester) async {
      var waiting = 0;
      final unread = UnreadChats([
        () async => waiting == 0
            ? const {}
            : {'c1': (count: waiting, appointment: 'a1')}
      ])
        ..start();
      addTearDown(unread.dispose);
      await show(tester, call());
      int number() => tester
          .widget<UnreadBadge>(find.descendant(
              of: find.byKey(const ValueKey('call-open-chat')),
              matching: find.byType(UnreadBadge)))
          .count;
      expect(number(), 0);
      waiting = 2;
      await tester.pump(const Duration(seconds: 15));
      await settle(tester);
      expect(number(), 2);
      unread.read('c1');
      await settle(tester);
      expect(number(), 0);
    });
  });

  group('Android closed the app during the call', () {
    late _Kept kept;
    setUp(() {
      CallInProgress.store = kept = _Kept();
      server.answers.addAll({
        '/consultations/a1/join-eligibility': (_) => visit()['join'],
        '/consultations/a1/rtc-token': {
          'channel_name': 'c',
          'app_id': 'a',
          'token': 't',
          'uid': 1,
          'expires_in': 3600,
        },
        '/consultations/a1/telemetry/events': <String, dynamic>{},
      });
    });

    Future<void> reopen(WidgetTester tester,
        {Locale locale = const Locale('en')}) async {
      final profiles = family();
      await show(
          tester,
          Builder(
              builder: (c) => TextButton(
                  onPressed: () => offerCallAgain(c,
                      repo: BookingRepository(server.api),
                      familyProfilesCubit: profiles),
                  child: const Text('opened'))),
          locale: locale);
      await tester.tap(find.text('opened'));
      await settle(tester);
    }

    testWidgets('a call is remembered and announced until the patient leaves',
        (tester) async {
      final asked = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(CallService.channel,
          (c) async => asked.add((c.arguments as Map?)?['title'] ?? c.method));
      addTearDown(
          () => messenger.setMockMethodCallHandler(CallService.channel, null));
      await show(
          tester,
          AgoraCallPage(
              appointmentId: 'a1',
              repo: BookingRepository(server.api),
              engine: PreviewAgoraEngine(),
              requestPermissions: () async => true),
          locale: const Locale('sw'));
      expect(kept.values.values.single, endsWith(' a1'));
      expect(asked, ['Simu inaendelea'], reason: 'names nobody');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
      expect(kept.values, isEmpty);
      expect(asked, ['Simu inaendelea', 'stop']);
    });

    testWidgets('the next opening leads back to the call', (tester) async {
      server.answers['/appointments/a1'] =
          (_) => visit(status: 'IN_CONSULTATION', doctorIn: true);
      await CallInProgress.began('a1');
      await reopen(tester);
      expect(find.text('Your call is still open'), findsOneWidget);
      await tester.tap(find.text('Return to call'));
      await settle(tester);
      expect(
          tester
              .widget<AgoraCallPage>(find.byType(AgoraCallPage))
              .appointmentId,
          'a1');
    });

    testWidgets('in Swahili, and "not now" is asked once', (tester) async {
      server.answers['/appointments/a1'] = (_) => visit();
      await CallInProgress.began('a1');
      await reopen(tester, locale: const Locale('sw'));
      expect(find.text('Simu yako bado iko wazi'), findsOneWidget);
      await tester.tap(find.text('Si sasa'));
      await settle(tester);
      expect(find.byType(AgoraCallPage), findsNothing);
      expect(kept.values, isEmpty);
    });

    testWidgets('a finished consultation is never offered', (tester) async {
      server.answers['/appointments/a1'] = (_) => visit(status: 'COMPLETED');
      await CallInProgress.began('a1');
      await reopen(tester);
      expect(find.text('Your call is still open'), findsNothing);
      expect(kept.values, isEmpty);
    });

    testWidgets('without a connection it is offered at the next opening',
        (tester) async {
      server.answers.remove('/appointments/a1');
      await CallInProgress.began('a1');
      await reopen(tester);
      expect(find.text('Your call is still open'), findsNothing);
      expect(kept.values, isNotEmpty);
    });
  });
}
