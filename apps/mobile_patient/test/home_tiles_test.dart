// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/education_library.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_library.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/module_screens.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/connectivity_service.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/afya_widgets.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/glass.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/patient_home_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/services/patient_services_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// Pictures of the screens go here when set.
final _out = Platform.environment['SNAPSHOT_DIR'];

class _NoConnection implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.none];
  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

/// Every request is answered here, never on a network.
ApiClient _api() => ApiClient(
    dio: Dio(BaseOptions(baseUrl: 'https://example.test'))
      ..interceptors.add(InterceptorsWrapper(onRequest: (o, handler) {
        if (o.uri.path.endsWith('/photo')) {
          return handler.reject(DioException(
              requestOptions: o,
              response: Response(requestOptions: o, statusCode: 404)));
        }
        final Object data = switch (o.uri.path) {
          '/patients/me' => const {'id': 'p1', 'full_name': 'Amina W'},
          '/patients/me/profiles' => const [
              {'id': 'p1', 'full_name': 'Amina W'}
            ],
          '/patients/me/appointments' =>
            o.uri.queryParameters['status'] == 'past'
                ? const [
                    {'id': 'old-1'}
                  ]
                : const [],
          '/notifications/unread-count' => const {'unread_count': 0},
          '/notifications' => const [],
          _ => const <String, dynamic>{},
        };
        handler.resolve(
            Response(requestOptions: o, statusCode: 200, data: {'data': data}));
      })));

/// The tiles of the patient's Home (Design 2, product owner, 2026-12-26).
void main() {
  setUpAll(() async {
    await (FontLoader('Plus Jakarta Sans')
          ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  Future<void> open(WidgetTester tester,
      {bool offline = false, bool services = false}) async {
    tester.view.physicalSize = const Size(822, 2080);
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 56, bottom: 48);
    addTearDown(tester.view.reset);
    final api = _api();
    addTearDown(api.dispose);
    final connectivity = offline ? ConnectivityService(_NoConnection()) : null;
    final home = HomeCubit(HomeRepository(api, connectivity: connectivity),
        connectivity: connectivity);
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
            debugShowCheckedModeBanner: false,
            theme: PatientTokens.theme(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
                body: services
                    ? PatientServicesPage(nav: nav)
                    : PatientHomePage(nav: nav)))));
    await tester.pumpAndSettle();
    for (final element in find.byType(Image).evaluate().toList()) {
      final image = (element.widget as Image).image;
      await tester.runAsync(() => precacheImage(image, element));
    }
    await tester.pumpAndSettle();
  }

  Future<void> picture(WidgetTester tester, String name) async {
    if (_out == null) return;
    final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
    final bytes = await tester.runAsync(() async {
      final image = await layer.toImage(Offset.zero & tester.view.physicalSize);
      return (await image.toByteData(format: ui.ImageByteFormat.png))!;
    });
    File('$_out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    await tester.pumpAndSettle();
  }

  Finder tile(String art) =>
      find.byWidgetPredicate((w) => w is AfyaServiceTile && w.art == art);

  double contrast(Color a, Color b) {
    final x = a.computeLuminance(), y = b.computeLuminance();
    return ((x > y ? x : y) + .05) / ((x > y ? y : x) + .05);
  }

  testWidgets('HIV prevention comes first, large and in full colour',
      (tester) async {
    await open(tester);
    await picture(tester, 'home-tiles');
    final first = tester.getRect(tile('prevention'));
    for (final other
        in tester.widgetList<AfyaServiceTile>(find.byType(AfyaServiceTile))) {
      final rect = tester.getRect(tile(other.art));
      expect(rect.top, greaterThanOrEqualTo(first.top), reason: other.art);
      expect(rect.width, lessThanOrEqualTo(first.width + .01),
          reason: other.art);
    }
    expect(
        find.text('HIV Prevention & Sexual Health Education'), findsOneWidget);

    // Every gap between the tiles is the same.
    double x(String a, String b) =>
        tester.getRect(tile(b)).left - tester.getRect(tile(a)).right;
    double y(String a, String b) =>
        tester.getRect(tile(b)).top - tester.getRect(tile(a)).bottom;
    for (final gap in [
      x('prevention', 'support_chat'),
      x('peer', 'book'),
      x('reminders', 'records'),
      x('records', 'facilities'),
      x('videos', 'more'),
      y('prevention', 'peer'),
      y('peer', 'reminders'),
      y('reminders', 'videos'),
    ]) {
      expect(gap, closeTo(PatientTokens.cardGap, .01));
    }
  });

  Set<String> usable(WidgetTester tester) => {
        for (final t
            in tester.widgetList<AfyaServiceTile>(find.byType(AfyaServiceTile)))
          if (t.enabled) t.art
      };

  testWidgets('the words read on every tile', (tester) async {
    await open(tester);
    for (final element in find.byType(AfyaServiceTile).evaluate()) {
      final widget = element.widget as AfyaServiceTile;
      final inside = tile(widget.art);
      final glass = tester.widget<GlassCard>(
          find.descendant(of: inside, matching: find.byType(GlassCard)));
      final faces = glass.fill is LinearGradient
          ? (glass.fill! as LinearGradient).colors
          : [Color.alphaBlend(glass.tint!, PatientTokens.bg)];
      for (final text in tester.widgetList<Text>(
          find.descendant(of: inside, matching: find.byType(Text)))) {
        for (final face in faces) {
          expect(contrast(text.style!.color!, face), greaterThanOrEqualTo(6),
              reason: '"${text.data}" on ${widget.art}');
        }
      }
    }
  });

  testWidgets(
      'offline: what works keeps its colour, the rest is grey and says why',
      (tester) async {
    await open(tester, offline: true);
    expect(tester.takeException(), isNull);
    await picture(tester, 'home-offline');
    expect(usable(tester), {'reminders', 'records'});
    // The card above says it; a mark on every tile is not needed (product
    // owner, 2027-01-02).
    expect(find.text('Available offline'), findsNothing);
    // No full colour on a tile that cannot be used now.
    expect(
        tester
            .widget<GlassCard>(find.descendant(
                of: tile('prevention'), matching: find.byType(GlassCard)))
            .fill,
        isNull);
    await tester.tap(tile('prevention'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 1));
  });

  testWidgets(
      'offline: education and facilities open once they are on the phone',
      (tester) async {
    await open(tester, offline: true);
    final ready = [
      EducationLibrary.library.ready,
      FacilityLibrary.library.ready
    ];
    for (final r in ready) {
      r.value = true;
      addTearDown(() => r.value = false);
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await picture(tester, 'home-offline-articles');
    expect(
        usable(tester), {'reminders', 'records', 'prevention', 'facilities'});
    expect(find.textContaining('find Facilities and read the HIV Prevention'),
        findsOneWidget);
    await tester.tap(tile('prevention'));
    await tester.pumpAndSettle();
    expect(find.byType(EducationHubPage), findsOneWidget);
  });

  testWidgets('Services shows the same pictures, all of one size',
      (tester) async {
    await open(tester, services: true);
    await picture(tester, 'services');
    final pictures = find.byType(AfyaTileArt);
    expect(pictures.evaluate().length, greaterThanOrEqualTo(8));
    expect(pictures.evaluate().map((e) => e.size).toSet(), hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
