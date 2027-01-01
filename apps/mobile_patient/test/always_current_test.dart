import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/cache/saved_content.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/locale_controller.dart';
import 'package:hellodoctor_mobile_patient/core/network/connectivity_service.dart';
import 'package:hellodoctor_mobile_patient/core/network/keep_fresh.dart';
import 'package:hellodoctor_mobile_patient/core/network/screen_refresh.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_settings_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/blogs/blog_detail_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/blogs/blogs_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/patient_booking_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/directory_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/doctor_profile_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_directory_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';

import 'package:provider/provider.dart';

import 'fake_server.dart';
import 'patient_discovery_qna_correction_test.dart'
    show MemoryTokens, doctorJson, host;

/// Pages open with what the phone kept, and never stay out of date: a changed
/// slot, article, facility or chat shows by itself, without a loading sign
/// (product owner, 2026-12-24).
Map<String, dynamic> _facility(String id, String name) => {
      'id': id,
      'name': name,
      'description': 'Youth-friendly HIV testing.',
      'county': 'Siaya',
      'location_text': 'Siaya town',
      'contact_phone': '+254712345678',
      'google_maps_url': 'https://www.google.com/maps/place/Siaya',
      'services': const [],
      'youth_friendly': true,
      'opening_hours': const {},
      'status': const {'state': 'OPEN', 'today': 'MON'},
      'image_url': null,
    };

Map<String, dynamic> _slot(String id, DateTime start) => {
      'id': id,
      'doctor_id': 'doctor-test',
      'start_time': start.toIso8601String(),
      'end_time': start.add(const Duration(minutes: 10)).toIso8601String(),
    };

void _view(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 1700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

FamilyProfilesCubit _family(FakeServer server) {
  final family = FamilyProfilesCubit(FamilyProfilesRepository(server.api));
  addTearDown(family.close);
  return family;
}

/// 10:00 AM in Nairobi, [days] from now.
DateTime _ten(int days) {
  final d = DateTime.now().toUtc().add(Duration(days: days));
  return DateTime.utc(d.year, d.month, d.day, 7);
}

const _leave = SizedBox.shrink();

void main() {
  group('Facilities', () {
    Widget page(FakeServer server) => host(FacilityDirectoryPage(
        repo: FacilityRepository(server.api),
        nav: PatientShellNav(
            openServices: () {},
            openMessages: () {},
            openProfile: () {},
            select: (_) {})));

    testWidgets('open with the saved list, then show what changed',
        (tester) async {
      _view(tester);
      final server = FakeServer()
        ..answers['/facilities'] = [_facility('f1', 'Siaya Hospital')];
      await tester.pumpWidget(page(server));
      await tester.pumpAndSettle();
      expect(find.text('Siaya Hospital'), findsOneWidget);
      await tester.pumpWidget(_leave);

      server
        ..answers['/facilities'] = [_facility('f1', 'Siaya County Hospital')]
        ..slow();
      await tester.pumpWidget(page(server));
      // The very first frame.
      expect(find.text('Siaya Hospital'), findsOneWidget);
      expect(loadingSigns, findsNothing);
      server.go();
      await tester.pumpAndSettle();
      expect(find.text('Siaya County Hospital'), findsOneWidget);
      expect(find.text('Siaya Hospital'), findsNothing);
      await tester.pumpWidget(_leave);
    });

    testWidgets('a new one appears on the open page by itself', (tester) async {
      _view(tester);
      final server = FakeServer()
        ..answers['/facilities'] = [_facility('f1', 'Siaya Hospital')];
      await tester.pumpWidget(page(server));
      await tester.pumpAndSettle();
      server.answers['/facilities'] = [
        _facility('f1', 'Siaya Hospital'),
        _facility('f2', 'Kisumu Clinic')
      ];
      await passes(tester, const Duration(seconds: 62),
          shown: () => find.text('Siaya Hospital').evaluate().isNotEmpty);
      expect(find.text('Kisumu Clinic'), findsOneWidget);
      // No connection: the page stays as it is.
      server.answers['/facilities'] = 503;
      await passes(tester, const Duration(seconds: 62),
          shown: () => find.text('Kisumu Clinic').evaluate().isNotEmpty);
      await tester.pumpWidget(_leave);
    });
  });

  testWidgets('an open article shows its new text by itself', (tester) async {
    _view(tester);
    final article = {
      'id': 'a1',
      'title': 'PrEP guide',
      'summary': 'Summary',
      'body': 'Old advice',
      'author_name': 'Dr. Test',
      'specialty': 'General practice',
      'references_list': const <String>[],
      'status': 'PUBLISHED'
    };
    final server = FakeServer()..answers['/articles/a1'] = article;
    final page = host(
        BlogDetailPage(articleId: 'a1', repo: BlogsRepository(server.api)));
    await tester.pumpWidget(page);
    await tester.pumpAndSettle();
    expect(find.text('Old advice'), findsOneWidget);
    server.answers['/articles/a1'] = {...article, 'body': 'New advice'};
    await passes(tester, const Duration(seconds: 62),
        shown: () =>
            find.text('Old advice').evaluate().isNotEmpty ||
            find.text('New advice').evaluate().isNotEmpty);
    expect(find.text('New advice'), findsOneWidget);
    await tester.pumpWidget(_leave);

    server.slow();
    await tester.pumpWidget(page);
    expect(find.text('New advice'), findsOneWidget);
    expect(loadingSigns, findsNothing);
    server.go();
    await tester.pumpAndSettle();
    await tester.pumpWidget(_leave);
  });

  group('A doctor\'s times', () {
    testWidgets('booking: the page and the chosen day stay, a taken time goes',
        (tester) async {
      _view(tester);
      final first = _ten(1), second = _ten(2);
      final server = FakeServer()
        ..answers['/doctors/doctor-test/slots'] = [
          _slot('s1', first),
          _slot('s2', second),
          _slot('s3', second.add(const Duration(minutes: 30))),
        ];
      final connectivity = ConnectivityService();
      addTearDown(connectivity.dispose);
      await tester.pumpWidget(host(PatientBookingPage(
          doctor: PublicDoctorDto.fromJson(doctorJson),
          modality: 'VIDEO',
          repo: BookingRepository(server.api, connectivity: connectivity),
          familyProfilesCubit: _family(server))));
      await tester.pumpAndSettle();
      expect(find.text('10:30 AM'), findsNothing); // the first day shows
      // The last one: on the first of a month, step 3 above is also a "3".
      await tester.tap(find.text('${second.day}').last);
      await tester.pumpAndSettle();
      expect(find.text('10:30 AM'), findsOneWidget);

      final before = server.asked.length;
      await passes(tester, const Duration(seconds: 35),
          shown: () => find.text('10:30 AM').evaluate().isNotEmpty);
      expect(server.asked.length, greaterThan(before));
      // Someone else books 10:00 on the chosen day.
      server.answers['/doctors/doctor-test/slots'] = [
        _slot('s1', first),
        _slot('s3', second.add(const Duration(minutes: 30))),
      ];
      await passes(tester, const Duration(seconds: 35),
          shown: () => find.text('10:30 AM').evaluate().isNotEmpty);
      expect(find.text('10:00 AM'), findsNothing);
      await tester.pumpWidget(_leave);
    });

    testWidgets('profile: they change in place', (tester) async {
      _view(tester);
      final start = _ten(1);
      final server = FakeServer()
        ..answers['/doctors/doctor-test'] = doctorJson
        ..answers['/doctors/doctor-test/slots'] = [
          _slot('s1', start),
          _slot('s2', start.add(const Duration(minutes: 30))),
        ];
      final connectivity = ConnectivityService();
      addTearDown(connectivity.dispose);
      await tester.pumpWidget(host(DoctorProfilePage(
          doctorId: 'doctor-test',
          api: server.api,
          cache: null,
          connectivity: connectivity,
          familyProfilesCubit: _family(server))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Availability'));
      await tester.pumpAndSettle();
      final early = find.textContaining('10:00 AM');
      final late = find.textContaining('10:30 AM');
      expect(early, findsOneWidget);
      server.answers['/doctors/doctor-test/slots'] = [
        _slot('s2', start.add(const Duration(minutes: 30))),
      ];
      await passes(tester, const Duration(seconds: 35),
          shown: () => late.evaluate().isNotEmpty);
      expect(early, findsNothing);
      // The connection drops: the times stay.
      server.answers['/doctors/doctor-test/slots'] = 503;
      await passes(tester, const Duration(seconds: 35),
          shown: () => late.evaluate().isNotEmpty);
      await tester.pumpWidget(_leave);
    });
  });

  test('saved consultations of one family member never show for another',
      () async {
    final server = FakeServer();
    server.answers['/patients/me/appointments'] = (Map<String, dynamic> q) => [
          {
            'id': 'for-${q['profile_id'] ?? 'me'}',
            'appointment_number': 'A1',
            'doctor_id': 'd',
            'doctor_display_name': 'Dr. Test',
            'modality': 'CHAT',
            'status': 'COMPLETED',
            'start_time': '2026-12-01T07:00:00Z',
            'end_time': '2026-12-01T07:10:00Z',
          }
        ];
    final booking = BookingRepository(server.api);
    final chats = ChatRepository(server.api);
    await booking.myAppointments('past');
    expect(booking.savedAppointments('past')!.single.id, 'for-me');
    expect(booking.savedAppointments('past', profileId: 'kid'), isNull);
    await booking.myAppointments('past', profileId: 'kid');
    expect(booking.savedAppointments('past', profileId: 'kid')!.single.id,
        'for-kid');
    await chats.consultations(profileId: 'kid');
    expect(chats.savedConsultations(), isNull);
    expect(chats.savedConsultations(profileId: 'kid')!.map((a) => a.id).toSet(),
        {'for-kid'});
  });

  testWidgets('a setting changed on another phone is not put back',
      (tester) async {
    _view(tester);
    Map<String, dynamic> settings({bool routine = true, bool news = true}) => {
          'operational_enabled': routine,
          'engagement_enabled': news,
          'quiet_hours_enabled': false,
          'quiet_hours_start_local': '22:00',
          'quiet_hours_end_local': '07:00',
          'greeting_notifications_enabled': true,
          'religious_greetings_enabled': true,
          'preferred_language': 'en',
        };
    SavedContent.write('/notifications/preferences', settings());
    final server = FakeServer()
      // Meanwhile news was switched off on another phone.
      ..answers['GET /notifications/preferences'] = settings(news: false)
      ..answers['PUT /notifications/preferences'] =
          settings(news: false, routine: false)
      ..slow();
    await tester.pumpWidget(ChangeNotifierProvider(
        create: (_) => LocaleController(MemoryTokens()),
        child: host(NotificationSettingsPage(
            repo: NotificationRepository(server.api)))));
    final switches = find.byType(Switch);
    expect(switches, findsWidgets); // the saved settings, at once
    expect(loadingSigns, findsNothing);
    // A switch is flipped before the present settings are here.
    await tester.tap(switches.first);
    await tester.pump();
    server.go();
    await tester.pumpAndSettle();
    final sent = server
        .bodies[server.asked.indexOf('PUT /notifications/preferences')] as Map;
    expect(sent['engagement_enabled'], isFalse,
        reason: 'The other phone\'s change must stay.');
    await tester.pumpWidget(_leave);
  });

  group('An open page asks again', () {
    Widget app(Future<void> Function() refresh,
            {bool front = true}) =>
        MaterialApp(
            navigatorObservers: [screenRouteObserver],
            home: TickerMode(
                enabled: front,
                child: KeepFresh(refresh: refresh, child: const Text('page'))));

    testWidgets('while it shows, not while its tab is hidden', (tester) async {
      var asked = 0;
      Future<void> refresh() async => asked++;
      await tester.pumpWidget(app(refresh));
      await tester.pump(const Duration(seconds: 61));
      expect(asked, 1);
      await tester.pumpWidget(app(refresh, front: false));
      await tester.pump(const Duration(minutes: 10));
      expect(asked, 1);
      // Back in front: at once, not a minute later.
      await tester.pumpWidget(app(refresh));
      await tester.pump();
      expect(asked, 2);
      await tester.pumpWidget(_leave);
    });

    testWidgets('when the user comes back to it, or to the app',
        (tester) async {
      var asked = 0;
      await tester.pumpWidget(app(() async => asked++));
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push(MaterialPageRoute<void>(builder: (_) => const Text('on')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 5));
      expect(asked, 0);
      navigator.pop();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      expect(asked, 1);

      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 5));
      expect(asked, 1);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 3));
      expect(asked, 2);
      await tester.pumpWidget(_leave);
    });

    testWidgets('less often while the server is failing', (tester) async {
      var asked = 0;
      await tester.pumpWidget(app(() async {
        asked++;
        throw Exception('down');
      }));
      await tester.pump(const Duration(seconds: 61));
      expect(asked, 1);
      await tester.pump(const Duration(seconds: 61));
      expect(asked, 1);
      await tester.pump(const Duration(seconds: 90));
      expect(asked, 2);
      expect(find.text('page'), findsOneWidget);
      await tester.pumpWidget(_leave);
    });
  });
}
