import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/care_splash.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/home/home_pages.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile/features/onboarding/account_onboarding_gate.dart';
import 'package:hellodoctor_mobile/features/onboarding/doctor_onboarding_page.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';
import 'package:hellodoctor_mobile/core/l10n/doctor_locale.dart';

import 'fake_server.dart';

class _Store implements TokenStore {
  final values = <String, String>{};
  bool failReads = false;
  @override
  Future<String?> read(String key) async {
    if (failReads) throw StateError('storage unavailable');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

Widget _app(Widget home, {Locale? locale}) => MaterialApp(
    theme: DoctorTokens.theme(),
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home);

const _shell = Text('dashboard', key: ValueKey('dashboard'));

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(1080, 2340);
    view.devicePixelRatio = 3;
  });
  tearDown(() {
    final view =
        TestWidgetsFlutterBinding.instance.platformDispatcher.views.first;
    view.resetPhysicalSize();
    view.resetDevicePixelRatio();
  });

  // The gate gives the picture 0.3 s to be ready with the words.
  Future<void> decided(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  testWidgets('gate: once per doctor account, then remembered', (tester) async {
    final store = _Store();
    Widget gate(String? account) => _app(
        DoctorOnboardingGate(store: store, account: account, child: _shell));

    // Profile not loaded yet: the dashboard shows, no onboarding.
    await tester.pumpWidget(gate(null));
    await decided(tester);
    expect(_key('dashboard'), findsOneWidget);

    await tester.pumpWidget(gate('doctor-a'));
    await decided(tester);
    expect(find.byType(DoctorOnboardingPage), findsOneWidget);
    await tester.tap(_key('doctor-onboarding-finish'));
    await decided(tester);
    expect(_key('dashboard'), findsOneWidget);
    expect(store.values[doctorOnboardingSeenKey('doctor-a')], '1');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(gate('doctor-a'));
    await decided(tester);
    expect(find.byType(DoctorOnboardingPage), findsNothing);

    // Another doctor on the same phone still gets it.
    await tester.pumpWidget(gate('doctor-b'));
    await decided(tester);
    expect(find.byType(DoctorOnboardingPage), findsOneWidget);
  });

  // Home used to flash up before the onboarding covered it (2026-12-26).
  group('before it is known whether the onboarding is due', () {
    const token = 'x.eyJ1c2VyX2lkIjoiZG9jdG9yLWEifQ.x'; // user_id: doctor-a
    late _Store store;
    setUp(() => store = _Store()..values['access_token'] = token);

    Widget app(FakeServer server) => MultiBlocProvider(
            providers: [
              BlocProvider(create: (_) => AuthCubit(server.api)),
              BlocProvider(
                  create: (_) => DoctorCubit(DoctorRepository(server.api))),
              BlocProvider(
                  create: (_) =>
                      NotificationCubit(NotificationRepository(server.api))),
            ],
            child: _app(DoctorLocaleScope(
                controller: DoctorLocaleController(_Store()),
                child: DoctorShell(onboardingStore: store))));

    final home = find.byType(HomePage);
    final splash = find.byType(CareSplash);
    final onboarding = find.byType(DoctorOnboardingPage);

    Future<FakeServer> open(WidgetTester tester) async {
      final server = FakeServer()
        ..answers.addAll({
          '/doctor/profile': const {
            'user_id': 'doctor-a',
            'full_name': 'Dr. Grace Otieno',
            'license_number': 'A12345',
            'primary_specialty': 'General Practice',
            'professional_verification_status': 'VERIFIED',
            'qualifications': ['MBChB'],
          },
          '/doctor/duty': const {'is_on_duty': true},
          for (final list in [
            '/doctor/appointments',
            '/doctor/slots',
            '/doctor/qna/questions',
            '/doctor/chats',
            '/notifications'
          ])
            list: const <Object>[],
          '/chat/unread': const {'conversations': <Object>[]},
          '/notifications/unread-count': const {'unread_count': 0},
        })
        ..slow();
      await tester.pumpWidget(app(server));
      return server;
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    }

    testWidgets('the first time: the opening screen stays, never Home',
        (tester) async {
      final server = await open(tester);
      for (var i = 0; i < 20; i++) {
        expect(home, findsNothing, reason: 'frame $i');
        expect(splash, findsOneWidget, reason: 'frame $i');
        await tester.pump(const Duration(milliseconds: 100));
      }
      server.go();
      for (var i = 0; i < 20; i++) {
        expect(home, findsNothing, reason: 'after the answer, frame $i');
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(onboarding, findsOneWidget);
      await tester.tap(_key('doctor-onboarding-finish'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(home, findsOneWidget);
      // What the onboarding names is there under the same name.
      for (final name in ['My Appointments', 'Open questions']) {
        expect(find.descendant(of: home, matching: find.text(name)),
            findsOneWidget);
      }
      await close(tester);
    });

    testWidgets('a returning doctor is not held up by the server',
        (tester) async {
      store.values[doctorOnboardingSeenKey('doctor-a')] = '1';
      final server = await open(tester);
      await tester.pump();
      await tester.pump();
      expect(home, findsOneWidget);
      server.go();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(home, findsOneWidget, reason: 'frame $i');
      }
      await close(tester);
    });

    testWidgets('no profile to be had: Home, which says so', (tester) async {
      final server = await open(tester);
      await tester.pump(const Duration(milliseconds: 100));
      expect(home, findsNothing);
      server.lost = true;
      server.go();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(home, findsOneWidget);
      expect(find.text('Retry'), findsWidgets);
      await close(tester);
    });
  });

  testWidgets('prompts wait until the first-login onboarding is done',
      (tester) async {
    final store = _Store();
    var released = false;
    await tester.pumpWidget(_app(DoctorOnboardingGate(
        store: store, account: 'doctor-a', child: _shell)));
    unawaited(AccountOnboardingGate.whenHidden().then((_) => released = true));
    await tester.pumpAndSettle();
    expect(find.byType(DoctorOnboardingPage), findsOneWidget);
    expect(released, isFalse);
    await tester.tap(_key('doctor-onboarding-finish'));
    await tester.pumpAndSettle();
    expect(released, isTrue);

    // A returning doctor: released as soon as the flag is read.
    await tester.pumpWidget(const SizedBox());
    var again = false;
    await tester.pumpWidget(_app(DoctorOnboardingGate(
        store: store, account: 'doctor-a', child: _shell)));
    unawaited(AccountOnboardingGate.whenHidden().then((_) => again = true));
    await tester.pumpAndSettle();
    expect(again, isTrue);
    expect(_key('dashboard'), findsOneWidget);
  });

  testWidgets('a storage error never blocks the dashboard', (tester) async {
    final store = _Store()..failReads = true;
    await tester.pumpWidget(_app(DoctorOnboardingGate(
        store: store, account: 'doctor-a', child: _shell)));
    await tester.pumpAndSettle();
    expect(_key('dashboard'), findsOneWidget);
  });

  test('signing out clears the session but keeps onboarding flags', () async {
    FlutterSecureStorage.setMockInitialValues({
      doctorOnboardingSeenKey('doctor-a'): '1',
      doctorOnboardingSeenKey('doctor-b'): '1',
      'access_token': 'a',
      'refresh_token': 'r',
    });
    final store = SecureTokenStore(const FlutterSecureStorage());
    await store.clear();
    expect(await store.read('access_token'), isNull);
    expect(await store.read('refresh_token'), isNull);
    expect(await store.read(doctorOnboardingSeenKey('doctor-a')), '1');
    expect(await store.read(doctorOnboardingSeenKey('doctor-b')), '1');
  });

  testWidgets('EN | SW switches onboarding and saves the choice',
      (tester) async {
    final store = _Store();
    final locale = DoctorLocaleController(store);
    final saved = <String>[];
    locale.bindServerSync((code) async => saved.add(code));
    await tester.pumpWidget(DoctorLocaleScope(
      controller: locale,
      child: ListenableBuilder(
        listenable: locale,
        builder: (_, __) =>
            _app(DoctorOnboardingPage(onDone: () {}), locale: locale.locale),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Get Started'), findsOneWidget);
    expect(find.text('SW'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('onboarding-language-sw')));
    await tester.pumpAndSettle();
    expect(find.text('Anza'), findsOneWidget);
    expect(find.textContaining('Karibu, Daktari!'), findsOneWidget);
    expect(store.values['doctor_locale_v1'], 'sw');
    await locale.serverSync;
    expect(saved, ['sw']);

    // Tapping the language already shown changes nothing.
    await tester.tap(find.byKey(const ValueKey('onboarding-language-sw')));
    await tester.pumpAndSettle();
    expect(saved, ['sw']);
  });
}
