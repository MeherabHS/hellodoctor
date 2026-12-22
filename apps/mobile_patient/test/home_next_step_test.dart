// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/connectivity_service.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/patient_home_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_services.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// Home's "Your next step" card (H4, approved 2026-12-22): one card at
/// most, first match wins — a consultation in its join window, a reminder
/// later today, a first booking for someone who has never booked.

class _NoopStore implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

class _Repo extends HomeRepository {
  _Repo() : super(ApiClient(dio: Dio(), tokenStore: _NoopStore()));
  List<AppointmentSummaryDto> upcoming = const [];

  /// `true`/`false`, or an exception to throw.
  Object past = false;
  int pastCalls = 0;

  @override
  Future<List<AppointmentSummaryDto>> upcomingAppointments(
          {String? profileId}) async =>
      upcoming;

  @override
  Future<List<AppointmentSummaryDto>> cachedUpcomingAppointments() async =>
      const [];

  @override
  Future<bool> hasPastAppointments({String? profileId}) async {
    pastCalls++;
    final p = past;
    if (p is Exception) throw p;
    return p as bool;
  }
}

class _Reminders implements ReminderStore {
  _Reminders(this.items);
  final List<Reminder> items;
  int loads = 0;
  @override
  Future<List<Reminder>> load(String userId) async {
    loads++;
    return items;
  }

  @override
  Future<void> save(String userId, List<Reminder> reminders) async {}
}

Reminder _reminder(String id, DateTime at,
        {ReminderRepeat repeat = ReminderRepeat.once, bool enabled = true}) =>
    Reminder(
        id: id,
        category: ReminderCategory.prep,
        title: 'Reminder $id',
        at: at,
        repeat: repeat,
        enabled: enabled);

final _now = DateTime(2026, 12, 22, 10);

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Every request is answered here; past consultations as configured.
class _HomeApi extends ApiClient {
  _HomeApi({required bool bookedBefore})
      : super(dio: _dio(bookedBefore), tokenStore: _NoopStore());
  static const _self = {
    'id': 'p1',
    'user_id': 'u1',
    'full_name': 'Amina Test',
    'date_of_birth': '2000-01-01',
    'gender': 'FEMALE',
  };
  static Dio _dio(bool bookedBefore) =>
      Dio(BaseOptions(baseUrl: 'https://example.test'))
        ..interceptors.add(InterceptorsWrapper(onRequest: (o, handler) {
          if (o.uri.path.endsWith('/photo')) {
            handler.reject(DioException(
                requestOptions: o,
                response: Response(requestOptions: o, statusCode: 404)));
            return;
          }
          final past = o.uri.queryParameters['status'] == 'past';
          final Object data = switch (o.uri.path) {
            '/patients/me' => _self,
            '/patients/me/profiles' => [_self],
            '/patients/me/appointments' => past && bookedBefore
                ? const [
                    {'id': 'old-1'}
                  ]
                : const [],
            '/notifications/unread-count' => const {'unread_count': 0},
            '/notifications' => const [],
            _ => const <String, dynamic>{},
          };
          handler.resolve(Response(
              requestOptions: o, statusCode: 200, data: {'data': data}));
        }));
}

class _NoConnection implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.none];
  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

Future<void> _pumpHome(WidgetTester tester,
    {required bool bookedBefore,
    ReminderStore? reminders,
    bool offline = false}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  final api = _HomeApi(bookedBefore: bookedBefore);
  addTearDown(api.dispose);
  final connectivity = offline ? ConnectivityService(_NoConnection()) : null;
  final home = HomeCubit(HomeRepository(api, connectivity: connectivity),
      connectivity: connectivity, reminders: reminders, now: () => _now);
  final profile = ProfileCubit(ProfileRepository(api));
  final family = FamilyProfilesCubit(FamilyProfilesRepository(api));
  final notifications = NotificationCubit(NotificationRepository(api));
  for (final c in [home, profile, family, notifications]) {
    addTearDown(c.close);
  }
  final nav = PatientShellNav(
      openServices: () {},
      openMessages: () {},
      openProfile: () {},
      select: (_) {});
  await tester.pumpWidget(MultiBlocProvider(
    providers: [
      BlocProvider.value(value: home),
      BlocProvider.value(value: profile),
      BlocProvider.value(value: family),
      BlocProvider.value(value: notifications),
    ],
    child: MaterialApp(
      theme: PatientTokens.theme(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: PatientHomePage(nav: nav)),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  group('HomeCubit: has the patient ever booked?', () {
    late _Repo repo;
    late HomeCubit cubit;
    setUp(() {
      repo = _Repo();
      cubit = HomeCubit(repo);
    });
    tearDown(() => cubit.close());

    test('nothing upcoming and nothing past: never booked', () async {
      await cubit.load();
      expect(cubit.state.everBooked, isFalse);
    });

    test('a past consultation: booked, and asked only once', () async {
      repo.past = true;
      await cubit.load();
      await cubit.load();
      expect(cubit.state.everBooked, isTrue);
      expect(repo.pastCalls, 1);
    });

    test('an upcoming consultation: booked, without asking for the past',
        () async {
      repo.upcoming = [
        AppointmentSummaryDto.fromJson(const {
          'id': 'a1',
          'appointment_number': 'HD-1',
          'doctor_id': 'd1',
          'doctor_display_name': 'Dr. Test',
          'primary_specialty': 'General',
          'modality': 'VIDEO',
          'status': 'CONFIRMED',
          'start_time': '2026-12-23T10:00:00Z',
          'end_time': '2026-12-23T10:30:00Z',
        })
      ];
      await cubit.load();
      expect(cubit.state.everBooked, isTrue);
      expect(repo.pastCalls, 0);
    });

    test('history unavailable: unknown, so no first-booking card', () async {
      repo.past = Exception('offline');
      await cubit.load();
      expect(cubit.state.everBooked, isNull);
    });

    test('switching profile asks again for that profile', () async {
      repo.past = true;
      await cubit.load();
      repo.past = false;
      cubit.setActiveProfile('dependent-1');
      await _settle();
      expect(repo.pastCalls, 2);
      expect(cubit.state.everBooked, isFalse);
    });
  });

  group('HomeCubit: the reminder due later today', () {
    test('the earliest enabled reminder still to ring today', () async {
      final store = _Reminders([
        _reminder('daily-20', DateTime(2026, 12, 1, 20),
            repeat: ReminderRepeat.daily),
        _reminder('once-15', DateTime(2026, 12, 22, 15)),
        _reminder('disabled-11', DateTime(2026, 12, 22, 11), enabled: false),
        _reminder('tomorrow-9', DateTime(2026, 12, 23, 9)),
        _reminder('gone-8', DateTime(2026, 12, 22, 8)),
      ]);
      final cubit = HomeCubit(_Repo(), reminders: store, now: () => _now);
      addTearDown(cubit.close);
      cubit.setReminderUser('u1');
      await _settle();
      expect(cubit.state.todayReminder?.id, 'once-15');
      expect(cubit.state.todayReminderAt, DateTime(2026, 12, 22, 15));
    });

    test('nothing left today: no reminder', () async {
      final store = _Reminders([
        _reminder('tomorrow-9', DateTime(2026, 12, 23, 9)),
        _reminder('gone-8', DateTime(2026, 12, 22, 8)),
      ]);
      final cubit = HomeCubit(_Repo(), reminders: store, now: () => _now);
      addTearDown(cubit.close);
      cubit.setReminderUser('u1');
      await _settle();
      expect(cubit.state.todayReminder, isNull);
    });

    test('reminders are read only once the account is known', () async {
      final store = _Reminders([]);
      final cubit = HomeCubit(_Repo(), reminders: store, now: () => _now);
      addTearDown(cubit.close);
      await cubit.load();
      expect(store.loads, 0);
      cubit.setReminderUser('u1');
      await _settle();
      expect(store.loads, 1);
    });
  });

  group('Home: the next-step card', () {
    testWidgets('never booked: the first booking is offered', (tester) async {
      await _pumpHome(tester, bookedBefore: false);
      expect(find.text('YOUR NEXT STEP'), findsOneWidget);
      expect(find.text('Book your first consultation'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Book Consultation'),
          findsOneWidget);
    });

    testWidgets('booked before and nothing due: no card', (tester) async {
      await _pumpHome(tester, bookedBefore: true);
      expect(find.text('YOUR NEXT STEP'), findsNothing);
      expect(find.text('Book your first consultation'), findsNothing);
    });

    testWidgets('a reminder later today comes before the first booking',
        (tester) async {
      await _pumpHome(tester,
          bookedBefore: false,
          reminders: _Reminders([
            _reminder('prep', DateTime(2026, 12, 22, 20),
                repeat: ReminderRepeat.daily),
          ]));
      expect(find.text('YOUR NEXT STEP'), findsOneWidget);
      expect(find.text('Reminder prep'), findsOneWidget);
      // The time's space before PM is a narrow no-break space (intl).
      expect(find.textContaining('Today at 8:00'), findsOneWidget);
      expect(find.text('Due today'), findsOneWidget);
      expect(find.text('Open Reminders'), findsOneWidget);
      expect(find.text('Book your first consultation'), findsNothing);
    });

    testWidgets('offline: the banner, with the reminder still shown',
        (tester) async {
      await _pumpHome(tester,
          bookedBefore: false,
          offline: true,
          reminders: _Reminders([
            _reminder('prep', DateTime(2026, 12, 22, 20),
                repeat: ReminderRepeat.daily),
          ]));
      expect(find.text("You're offline"), findsOneWidget);
      expect(find.text('Try Again'), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.text('Reminder prep'), findsOneWidget);
      // Booking needs a connection: never offered offline.
      expect(find.text('Book your first consultation'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
