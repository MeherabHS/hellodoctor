// Renders the Patient app pictures used on https://afyamkononi.app
// (apps/afyamkononi-website/assets/app/patient-*.png and the three-phone
// mockup). The real signed-in shell and screens are pumped with invented
// sample content answered in-process: nothing reaches a server.
//
// Does nothing in a normal test run. .github/workflows/website-screenshots.yml
// sets:
//   WEBSITE_SHOTS   output folder
//   WEBSITE_FONTS   folder holding the fallback fonts Android itself uses
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/app.dart';
import 'package:hellodoctor_mobile_patient/core/cache/patient_cache_store.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/locale_controller.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/connectivity_service.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/afya_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_models.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

final _out = Platform.environment['WEBSITE_SHOTS'];
final _fonts = Platform.environment['WEBSITE_FONTS'];

/// Android falls back to these for glyphs Plus Jakarta Sans does not have.
const _fallback = {
  'Noto Color Emoji': 'NotoColorEmoji.ttf',
  'Noto Sans Symbols': 'NotoSansSymbols-Regular.ttf',
  'Noto Sans Symbols 2': 'NotoSansSymbols2-Regular.ttf',
};

class _MemoryTokenStore implements TokenStore {
  final _values = <String, String>{};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async => _values[key] = value;
  @override
  Future<void> delete(String key) async => _values.remove(key);
  @override
  Future<void> clear() async => _values.clear();
}

class _Online implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.wifi];
  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

String _at(Duration fromNow) =>
    DateTime.now().toUtc().add(fromNow).toIso8601String();

/// Invented person. No health information is attached to the name.
const _profile = {
  'id': 'sample-profile',
  'user_id': 'sample-user',
  'full_name': 'Amina Wanjiru',
  'date_of_birth': '2002-03-14',
  'gender': 'FEMALE',
};

/// Everyday reminders that say nothing about anyone's health.
List<Reminder> _reminders() {
  DateTime at(int days, int hour, [int minute = 0]) {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day + days, hour, minute);
  }

  return [
    Reminder(
        id: 'r1',
        category: ReminderCategory.medication,
        title: 'Take my medicine',
        note: 'With a glass of water',
        at: at(-20, 20),
        repeat: ReminderRepeat.daily),
    Reminder(
        id: 'r2',
        category: ReminderCategory.appointment,
        title: 'Video call with Dr. Grace',
        at: at(1, 10, 30),
        repeat: ReminderRepeat.once),
    Reminder(
        id: 'r3',
        category: ReminderCategory.testing,
        title: 'Health check-up',
        note: 'Youth clinic, Kilimani',
        at: at(4, 9),
        repeat: ReminderRepeat.monthly),
  ];
}

/// One finished visit and nothing due, so Home shows its nine modules
/// without a "next step" card.
Map<String, Object?> _pastVisit() => {
      'id': 'past-1',
      'appointment_number': 'AFY-100',
      'doctor_id': 'doctor-1',
      'doctor_display_name': 'Grace Otieno',
      'primary_specialty': 'General Practice',
      'modality': 'CHAT',
      'status': 'COMPLETED',
      'start_time': _at(const Duration(days: -6)),
      'end_time': _at(const Duration(days: -6, minutes: 10)),
      'completed_at': _at(const Duration(days: -6, minutes: 10)),
      'chat_locked': true,
    };

/// A time in Kenya, [days] from today.
String _kenya(int days, int hour, [int minute = 0]) {
  final now = DateTime.now().toUtc().add(const Duration(hours: 3));
  return DateTime.utc(now.year, now.month, now.day + days, hour - 3, minute)
      .toIso8601String();
}

Map<String, Object?> _doctor(String id, String name, String specialty,
        int years, String hospital, String number) =>
    {
      'id': id,
      'full_name': name,
      'license_number': number,
      'license_authority': 'KMPDC',
      'license_country': 'KE',
      'primary_specialty': specialty,
      'experience_years': years,
      'current_hospital': hospital,
      'qualifications': const ['MBChB'],
      'is_on_duty': true,
    };

Map<String, Object?> _facility(
        String id, String name, String county, String place, String closes) =>
    {
      'id': id,
      'name': name,
      'description': 'Youth-friendly testing, PrEP and treatment.',
      'county': county,
      'location_text': place,
      'contact_phone': '+254700000000',
      // Only the enlarged one: the page also writes the link out.
      if (id.endsWith('1')) 'google_maps_url': 'https://maps.app.goo.gl/sample',
      'services': const [
        {'code': 'TESTING', 'name_en': 'Testing', 'icon_key': 'testing'},
        {'code': 'PREP', 'name_en': 'PrEP', 'icon_key': 'prep'},
        {'code': 'ART', 'name_en': 'ART (Treatment)', 'icon_key': 'art'},
      ],
      'youth_friendly': true,
      'opening_hours': const {},
      'status': {
        'state': 'OPEN',
        'today': 'MON',
        'next_change_at': '2099-01-01T14:00:00Z',
        'next_change_local_time': closes,
        'next_change_day_offset': 0,
        'next_change_weekday': 'MON',
      },
      'image_url': '/facilities/$id/image',
    };

Map<String, Object?> _openChat() => {
      'id': 'chat-visit',
      'appointment_number': 'AFY-104',
      'doctor_id': 'doctor-1',
      'doctor_display_name': 'Grace Otieno',
      'primary_specialty': 'General Practice',
      'modality': 'CHAT',
      'status': 'CONFIRMED',
      'start_time': _at(const Duration(minutes: -5)),
      'end_time': _at(const Duration(minutes: 5)),
      'join': {
        'eligible': false,
        'reason': 'NOT_VIDEO',
        'join_open_at': _at(const Duration(minutes: -20)),
        'join_close_at': _at(const Duration(hours: 1)),
        'server_time': _at(Duration.zero),
      },
    };

/// Further answers, for the store pictures only: the pictures of the website
/// stay as they are.
Map<String, Object> _storeAnswers() => {
      '/doctors': [
        _doctor('doctor-1', 'Grace Otieno', 'General Practice', 9,
            'Jacaranda Clinic', 'A12345'),
        _doctor('doctor-2', 'Brian Kiptoo', 'Sexual & Reproductive Health', 7,
            'Lakeview Hospital', 'A12346'),
        _doctor('doctor-3', 'Halima Yusuf', 'Internal Medicine', 12,
            'Coast Health Centre', 'A12347'),
        _doctor('doctor-4', 'Peter Mwangi', 'Family Medicine', 6,
            'Acacia Medical Centre', 'A12348'),
      ],
      '/doctors/doctor-1/slots': [
        for (final day in const [1, 2, 3, 4])
          for (final (h, m) in const [
            (9, 0),
            (9, 10),
            (9, 20),
            (10, 30),
            (10, 40),
            (11, 0),
            (14, 0),
            (14, 10),
          ])
            {
              'id': 'slot-$day-$h-$m',
              'doctor_id': 'doctor-1',
              'start_time': _kenya(day, h, m),
              'end_time': _kenya(day, h, m + 10),
            }
      ],
      '/peers': {
        'total': 6,
        'county': null,
        'peers': [
          for (final (i, (name, county, bio, hour)) in const [
            ('Wanjiku M.', 'Nairobi', 'I listen first. No judgement.', 11),
            ('Otieno K.', 'Kisumu', 'Ask me about testing and PrEP.', 14),
            ('Amani S.', 'Mombasa', 'Here for the everyday questions.', 15),
            ('Chebet R.', 'Nakuru', 'Let us talk it through together.', 16),
            ('Baraka N.', 'Kisii', 'I have time for you.', 17),
            ('Zawadi T.', 'Mombasa', 'Every question is welcome.', 18),
          ].indexed)
            {
              'id': 'peer-$i',
              'full_name': name,
              'county': county,
              'bio': bio,
              'next_available': _kenya(1, hour),
            }
        ]
      },
      '/facilities': [
        _facility('00000000-0000-4000-8000-000000000001',
            'Jacaranda Youth Clinic', 'Nairobi', 'Kilimani', '17:00'),
        _facility('00000000-0000-4000-8000-000000000002',
            'Lakeview Health Centre', 'Kisumu', 'Milimani', '18:00'),
        _facility('00000000-0000-4000-8000-000000000003',
            'Acacia Wellness Centre', 'Nakuru', 'Town centre', '17:00'),
      ],
      '/patients/me/appointments': [_openChat()],
      '/appointments/chat-visit': _openChat(),
      '/appointments/chat-visit/conversation': {
        'id': 'chat-1',
        'appointment_id': 'chat-visit',
        'is_locked': false,
        'expires_at': _at(const Duration(hours: 6)),
      },
      '/chat/chat-1/messages': [
        for (final (i, (mine, text)) in const [
          (false, 'Hello Amina, this is Dr. Grace. How can I help you today?'),
          (true, 'Hi doctor! I would like to start PrEP. How does it work?'),
          (
            false,
            'Good question. PrEP is medicine that helps protect you from HIV. '
                'You take a test first.'
          ),
          (true, 'Where can I do the test?'),
          (
            false,
            'At any clinic in the Facilities list. I will explain the next '
                'steps here.'
          ),
          (true, 'Asante sana!'),
        ].indexed)
          {
            'id': 'm$i',
            'conversation_id': 'chat-1',
            'sender_id': mine ? 'sample-user' : 'doctor-user',
            'content': text,
            'sent_at': _at(Duration(minutes: i ~/ 2 - 4)),
          }
      ],
    };

var _extra = const <String, Object>{};

class _SampleAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final path = options.uri.path.replaceFirst('/api/v1', '');
    // No profile photo: the header shows initials, never a person's picture.
    if (path.endsWith('photo')) return _json(404, const {});
    // The clinics' photos: the app's own clinic drawing.
    if (path.endsWith('/image')) {
      return ResponseBody.fromBytes(
          File('assets/tiles/facilities.webp').readAsBytesSync(), 200,
          headers: {
            Headers.contentTypeHeader: ['image/webp']
          });
    }
    final Object body = _extra[path] ??
        switch (path) {
          '/patients/me' => _profile,
          '/patients/me/profiles' => [_profile],
          '/patients/me/appointments' =>
            options.uri.queryParameters['status'] == 'upcoming'
                ? const <Object>[]
                : [_pastVisit()],
          '/notifications/unread-count' => const {'unread_count': 0},
          _ => options.method == 'GET' ? const <Object>[] : const {},
        };
    return _json(200, {'success': true, 'data': body});
  }

  ResponseBody _json(int status, Object body) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      });

  @override
  void close({bool force = false}) {}
}

/// The signed-in app as `_SignedInRoot` in lib/app.dart builds it, without
/// push registration.
Future<Widget> _app() async {
  final store = _MemoryTokenStore();
  final api = ApiClient(
      dio: Dio(BaseOptions(baseUrl: 'http://sample.invalid/api/v1'))
        ..httpClientAdapter = _SampleAdapter(),
      tokenStore: store);
  addTearDown(api.dispose);
  final connectivity = ConnectivityService(_Online());
  addTearDown(connectivity.dispose);
  final cache = PatientCacheStore(store);
  final locale = LocaleController(store);
  final theme = PatientTokens.theme();
  return ChangeNotifierProvider<LocaleController>.value(
    value: locale,
    child: MultiBlocProvider(
      providers: [
        BlocProvider(
            create: (_) => ProfileCubit(
                ProfileRepository(api,
                    cache: cache, connectivity: connectivity),
                connectivity: connectivity)
              ..load()),
        BlocProvider(
            create: (_) => HomeCubit(
                HomeRepository(api, cache: cache, connectivity: connectivity),
                connectivity: connectivity)),
        BlocProvider(
            create: (_) => FamilyProfilesCubit(
                FamilyProfilesRepository(api,
                    cache: cache, connectivity: connectivity),
                connectivity: connectivity)
              ..load()),
        BlocProvider(
            create: (_) =>
                NotificationCubit(NotificationRepository(api))..load()),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme.copyWith(
            textTheme: theme.textTheme
                .apply(fontFamilyFallback: _fallback.keys.toList())),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PatientShell(api: api),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  for (final element in find.byType(Image).evaluate().toList()) {
    final image = (element.widget as Image).image;
    await tester.runAsync(() => precacheImage(image, element));
  }
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  await _settle(tester);
  final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
  final bytes = await tester.runAsync(() async {
    final image = await layer.toImage(Offset.zero & tester.view.physicalSize);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  File('$_out/$name.png').writeAsBytesSync(bytes!);
}

/// Shows the app on a phone screen of [pixels] at [width] logical pixels.
/// [top] and [bottom] are the phone's own status-bar and gesture areas, left
/// empty here.
Future<void> _open(WidgetTester tester, Size pixels, double width,
    {required double top, required double bottom}) async {
  final dpr = pixels.width / width;
  tester.view.physicalSize = pixels;
  tester.view.devicePixelRatio = dpr;
  tester.view.padding = FakeViewPadding(top: top * dpr, bottom: bottom * dpr);
  tester.view.viewPadding =
      FakeViewPadding(top: top * dpr, bottom: bottom * dpr);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(await _app());
}

Future<void> _back(WidgetTester tester) async {
  tester.state<NavigatorState>(find.byType(Navigator).first).pop();
  await _settle(tester);
}

/// Unmounts the app and lets its pending requests and timers finish.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 2));
}

/// Tests draw flat shadows by default; the pictures need the real ones.
Future<void> _withShadows(Future<void> Function() body) async {
  debugDisableShadows = false;
  try {
    await body();
  } finally {
    debugDisableShadows = true;
  }
}

void main() {
  setUpAll(() async {
    if (_out == null) return;
    Directory(_out!).createSync(recursive: true);
    Future<void> load(String family, Future<ByteData> data) =>
        (FontLoader(family)..addFont(data)).load();
    await load('Plus Jakarta Sans',
        rootBundle.load('assets/fonts/PlusJakartaSans.ttf'));
    await load(
        'MaterialIcons', rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    for (final MapEntry(key: family, value: file) in _fallback.entries) {
      await load(
          family,
          File('$_fonts/$file')
              .readAsBytes()
              .then((b) => ByteData.sublistView(b)));
    }
  });

  testWidgets('Patient app website screens', (tester) async {
    await _withShadows(() async {
      await _open(tester, const Size(1080, 2400), 411, top: 28, bottom: 16);
      await _shot(tester, 'patient-01-home');
      // The order of the tiles on Home.
      for (final (index, name) in const [
        (0, 'patient-02-education'),
        (1, 'patient-03-support-chat'),
        (2, 'patient-04-peer-navigator'),
        (3, 'patient-05-video-consultation'),
      ]) {
        await tester.tap(find.byType(AfyaServiceTile).at(index));
        await _shot(tester, name);
        await _back(tester);
      }
      // For the store pictures only (docs/play-store). Added after Home, which
      // would show the next one.
      FlutterSecureStorage.setMockInitialValues(
          {'reminders_sample-user': Reminder.encodeList(_reminders())});
      await tester.tap(find.byType(AfyaServiceTile).at(4));
      await _shot(tester, 'patient-06-reminders');
      await _back(tester);
      await _finish(tester);
    });
  }, skip: _out == null);

  testWidgets('Patient app store screens', (tester) async {
    // Without the open chat: Home would show it above the tiles.
    _extra = _storeAnswers()..remove('/patients/me/appointments');
    addTearDown(() => _extra = const {});
    await _withShadows(() async {
      await _open(tester, const Size(1080, 2400), 411, top: 28, bottom: 16);
      await _settle(tester);
      await tester.tap(find.byType(AfyaServiceTile).at(6));
      await _settle(tester);
      // The clinics' photos come through the phone's storage.
      await tester.runAsync(() => Future.delayed(const Duration(seconds: 1)));
      await _shot(tester, 'patient-07-facilities');
      await _back(tester);
      await tester.tap(find.byType(AfyaServiceTile).at(2));
      await _settle(tester);
      await tester.tap(find.text('Start Chat'));
      await _shot(tester, 'patient-11-peers');
      await _back(tester);
      await _back(tester);
      await tester.tap(find.byType(AfyaServiceTile).at(3));
      await _settle(tester);
      await tester.tap(find.text('Book a Video Consultation'));
      await _shot(tester, 'patient-08-doctors');
      await tester.tap(find.text('Consult').first);
      await _settle(tester);
      await tester.tap(find.text('Book video'));
      await _settle(tester);
      await tester.tap(find.text('10:30 AM'));
      await _shot(tester, 'patient-09-booking');
      await _finish(tester);
    });
  }, skip: _out == null);

  testWidgets('Patient chat for the store', (tester) async {
    _extra = _storeAnswers();
    addTearDown(() => _extra = const {});
    await _withShadows(() async {
      await _open(tester, const Size(1080, 2400), 411, top: 28, bottom: 16);
      await _settle(tester);
      await tester.tap(find.text('Open Consultation'));
      await _shot(tester, 'patient-10-chat');
      await _finish(tester);
    });
  }, skip: _out == null);

  testWidgets('Patient Home for the three-phone mockup', (tester) async {
    await _withShadows(() async {
      await _open(tester, const Size(1032, 2214), 393, top: 56, bottom: 16);
      await _shot(tester, 'mockup-patient');
      await _finish(tester);
    });
  }, skip: _out == null);
}
