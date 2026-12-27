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

class _SampleAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final path = options.uri.path.replaceFirst('/api/v1', '');
    // No profile photo: the header shows initials, never a person's picture.
    if (path.endsWith('photo')) return _json(404, const {});
    final Object body = switch (path) {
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

  testWidgets('Patient Home for the three-phone mockup', (tester) async {
    await _withShadows(() async {
      await _open(tester, const Size(1032, 2214), 393, top: 56, bottom: 16);
      await _shot(tester, 'mockup-patient');
      await _finish(tester);
    });
  }, skip: _out == null);
}
