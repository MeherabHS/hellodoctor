import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/afya_bottom_nav.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/afya_widgets.dart';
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
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// Home without a search field (removed 2026-11-17). The nine modules stand on
/// four rows since Design 2 (product owner, 2026-12-26, told that it scrolls a
/// little more than the three rows before): they fit on a tall phone, and the
/// others scroll with the pictures at their own size. Set SNAPSHOT_DIR to save renders.
/// Every request, whatever the method, is answered here, never on a network.
class _HomeApi extends ApiClient {
  _HomeApi() : super(dio: _offlineDio());
  static const _self = {
    'id': 'p1',
    'user_id': 'u1',
    'full_name': 'mdnd',
    'date_of_birth': '1996-01-01',
    'gender': 'MALE',
  };
  static Dio _offlineDio() => Dio(BaseOptions(baseUrl: 'https://example.test'))
    ..interceptors.add(InterceptorsWrapper(onRequest: (o, handler) {
      final path = o.uri.path;
      if (path.endsWith('/photo')) {
        // No profile photo: the avatar shows initials.
        handler.reject(DioException(
            requestOptions: o,
            response: Response(requestOptions: o, statusCode: 404)));
        return;
      }
      final Object data = switch (path) {
        '/patients/me' => _self,
        '/patients/me/profiles' => [_self],
        // Booked before, nothing due: Home without a "next step" card,
        // the layout this test measures (home_next_step_test covers the
        // card).
        '/patients/me/appointments' => o.uri.queryParameters['status'] == 'past'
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
    }));
}

class _Phone {
  const _Phone(this.name, this.size, this.textScale, this.top, this.bottom,
      {this.locale = const Locale('en'), required this.fits});
  final String name;
  final Size size;
  final double textScale, top, bottom;
  final Locale locale;
  final bool fits;
}

void main() {
  setUpAll(() async {
    await (FontLoader('Plus Jakarta Sans')
          ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  const phones = [
    // The product owner's phone, measured from their 2026-11-17 screenshot:
    // 1080 x 2352 px at 2.625x (411 x 896 dp), three-button navigation. The
    // old Home cut off its third row of modules.
    _Phone('owner-phone-en', Size(411, 896), 1.0, 28, 48, fits: false),
    _Phone('owner-phone-sw', Size(411, 896), 1.0, 28, 48,
        locale: Locale('sw'), fits: false),
    _Phone('owner-phone-text-1.1', Size(411, 896), 1.1, 28, 48, fits: false),
    _Phone('pixel-7', Size(412, 915), 1.0, 28, 24, fits: false),
    _Phone('tall-phone', Size(412, 1000), 1.0, 28, 24, fits: true),
    _Phone('huge-text-sw', Size(360, 800), 2.0, 28, 48,
        locale: Locale('sw'), fits: false),
    // Too short for legible cards (small phone, or large system text):
    // Home scrolls instead of shrinking or clipping anything.
    _Phone('small-phone-large-text', Size(360, 784), 1.15, 26, 48, fits: false),
    _Phone('small-phone', Size(360, 640), 1.0, 24, 48, fits: false),
  ];

  for (final phone in phones) {
    testWidgets('Home on ${phone.name}', (tester) async {
      const dpr = 3.0;
      tester.view.physicalSize = phone.size * dpr;
      tester.view.devicePixelRatio = dpr;
      tester.view.padding =
          FakeViewPadding(top: phone.top * dpr, bottom: phone.bottom * dpr);
      tester.platformDispatcher.textScaleFactorTestValue = phone.textScale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final api = _HomeApi();
      addTearDown(api.dispose);
      final home = HomeCubit(HomeRepository(api));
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

      await tester.pumpWidget(RepaintBoundary(
        key: const ValueKey('shot'),
        child: MultiBlocProvider(
          providers: [
            BlocProvider.value(value: home),
            BlocProvider.value(value: profile),
            BlocProvider.value(value: family),
            BlocProvider.value(value: notifications),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: PatientTokens.theme(),
            locale: phone.locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              backgroundColor: PatientTokens.bg,
              // As the real shell: Home slides behind the bar.
              extendBody: true,
              body: PatientHomePage(nav: nav),
              bottomNavigationBar: SafeArea(
                  top: false,
                  child: PatientBottomNav(selected: 0, onSelected: (_) {})),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final ctx = tester.element(find.byType(PatientHomePage));
      await tester.runAsync(() async {
        for (final asset in const [
          'assets/illustrations/home_hero_girl.webp',
          'assets/brand/afya_logo.webp',
          'assets/tiles/prevention.webp',
          'assets/tiles/support_chat.webp',
          'assets/tiles/peer.webp',
          'assets/tiles/book.webp',
          'assets/tiles/reminders.webp',
          'assets/tiles/records.webp',
          'assets/tiles/facilities.webp',
          'assets/tiles/videos.webp',
          'assets/tiles/more.webp',
        ]) {
          await precacheImage(AssetImage(asset), ctx);
        }
      });
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('Search'), findsNothing);
      expect(find.textContaining('Tafuta'), findsNothing);
      final tiles = find.byType(AfyaServiceTile);
      if (tiles.evaluate().isEmpty) {
        // Below the fold with very large text.
        final page = tester
            .state<ScrollableState>(find.descendant(
                of: find.byType(PatientHomePage),
                matching: find.byType(Scrollable)))
            .position;
        page.jumpTo(page.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      expect(tiles, findsNWidgets(9));
      for (final p
          in tester.renderObjectList<RenderParagraph>(find.byType(RichText))) {
        expect(p.didExceedMaxLines, isFalse,
            reason: 'cut off: "${p.text.toPlainText()}"');
      }

      final scroll = tester.state<ScrollableState>(find.descendant(
          of: find.byType(PatientHomePage), matching: find.byType(Scrollable)));
      final navTop = tester.getTopLeft(find.byType(PatientBottomNav)).dy;
      if (phone.fits) {
        expect(scroll.position.maxScrollExtent, 0,
            reason: 'everything fits without scrolling');
        for (final e in tiles.evaluate()) {
          expect(tester.getRect(find.byWidget(e.widget)).bottom,
              lessThanOrEqualTo(navTop),
              reason: 'every module is fully above the navigation bar');
        }
      } else {
        expect(scroll.position.maxScrollExtent, greaterThan(0),
            reason: 'a too-small screen scrolls instead of shrinking cards');
        // The banner's woman stands on its bottom edge and does not slide
        // up while Home scrolls (product owner, 2026-12-24).
        const art = AssetImage('assets/illustrations/home_hero_girl.webp');
        final woman = find.image(art);
        scroll.position.jumpTo(0);
        await tester.pump();
        final line = find.text(AppLocalizations.of(ctx).homeHeroLine3);
        double gap() =>
            tester.getRect(woman).bottom - tester.getRect(line).bottom;
        final before = gap();
        scroll.position
            .jumpTo(scroll.position.maxScrollExtent.clamp(0.0, 100.0));
        await tester.pump();
        expect(gap(), closeTo(before, .01));
        scroll.position.jumpTo(0);
        await tester.pump();
      }

      final dir = Platform.environment['SNAPSHOT_DIR'];
      if (dir != null) {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const ValueKey('shot')));
        final bytes = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          return (await image.toByteData(format: ui.ImageByteFormat.png))!;
        });
        File('$dir/home-${phone.name}.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
      }
    });
  }

  // The checks above see only the greeting of the hour they run in.
  for (final (locale, scale, hour) in [
    for (final locale in ['en', 'sw'])
      for (final scale in [1.0, 2.0])
        for (final hour in [6, 13, 19]) (locale, scale, hour)
  ]) {
    testWidgets('the greeting is whole: $locale, $hour h, text $scale',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(MaterialApp(
          theme: PatientTokens.theme(),
          locale: Locale(locale),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
              body: SingleChildScrollView(
                  child: GreetingCard(
                      name: 'Christopher Mwangi',
                      // Kenya is three hours ahead of UTC.
                      now: DateTime.utc(2026, 12, 27, hour - 3))))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Christopher'), findsOneWidget);
      for (final p
          in tester.renderObjectList<RenderParagraph>(find.byType(RichText))) {
        expect(p.didExceedMaxLines, isFalse,
            reason: 'cut off: "${p.text.toPlainText()}"');
      }
    });
  }
}
