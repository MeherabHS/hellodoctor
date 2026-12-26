// Accessibility is Android's own (product owner, 2026-12-24): TalkBack and
// Select to Speak read the app, Android corrects colours and removes
// animations. The app's part is checked here with Flutter's own guidelines:
// every button has a spoken name and is large enough to press, and the page
// in Profile opens Android's settings.
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/patient_profile_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/services/patient_services_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/patient_home_page.dart';
import 'package:hellodoctor_mobile_patient/app.dart';
import 'package:hellodoctor_mobile_patient/core/device/device_settings.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/locale_controller.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/connectivity_service.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/afya_widgets.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/appear.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/afya_module_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/accessibility_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/video/agora_call_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

import 'core/video/call_controller_test.dart' show FakeAgoraEngine;
import 'hold.dart';

class _Store implements TokenStore {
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

const _me = {
  'id': 'p1',
  'user_id': 'u1',
  'full_name': 'Amina Wanjiru',
  'date_of_birth': '2002-03-14',
  'gender': 'FEMALE',
};

class _Server implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final path = options.uri.path;
    if (path.endsWith('photo')) return ResponseBody.fromString('{}', 404);
    final Object body = path.endsWith('/patients/me')
        ? _me
        : path.endsWith('/profiles')
            ? const [_me]
            : path.endsWith('/unread-count')
                ? const {'unread_count': 2}
                : const <Object>[];
    return ResponseBody.fromString(
        jsonEncode({'success': true, 'data': body}), 200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
  }

  @override
  void close({bool force = false}) {}
}

Widget _host(Widget home, {Locale? locale, double text = 1}) => MaterialApp(
    theme: PatientTokens.theme(),
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)),
        child: child!),
    home: home);

/// The signed-in app, as lib/app.dart builds it.
Widget _app() {
  final store = _Store();
  final api = ApiClient(
      dio: Dio(BaseOptions(baseUrl: 'http://sample.invalid/api/v1'))
        ..httpClientAdapter = _Server(),
      tokenStore: store);
  addTearDown(api.dispose);
  final online = ConnectivityService(_Online());
  addTearDown(online.dispose);
  return ChangeNotifierProvider(
      create: (_) => LocaleController(store),
      child: MultiBlocProvider(providers: [
        BlocProvider<AuthCubit>(create: (_) => AuthCubit(api)),
        BlocProvider(
            create: (_) => ProfileCubit(ProfileRepository(api))..load()),
        BlocProvider(
            create: (_) =>
                HomeCubit(HomeRepository(api, connectivity: online))),
        BlocProvider(
            create: (_) =>
                FamilyProfilesCubit(FamilyProfilesRepository(api))..load()),
        BlocProvider(
            create: (_) =>
                NotificationCubit(NotificationRepository(api))..load()),
      ], child: _host(PatientShell(api: api))));
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _phone(WidgetTester tester, [Size size = const Size(411, 915)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _check(WidgetTester tester, String screen) async {
  final spoken = await labeledTapTargetGuideline.evaluate(tester);
  expect(spoken.passed, isTrue, reason: '$screen: ${spoken.reason}');
  final size = await androidTapTargetGuideline.evaluate(tester);
  expect(size.passed, isTrue, reason: '$screen: ${size.reason}');
}

void main() {
  testWidgets('every button on the main screens is named and large enough',
      (tester) async {
    final handle = tester.ensureSemantics();
    // Tall: the test font is wider than the app's, so Home runs longer.
    _phone(tester, const Size(411, 1500));
    await tester.pumpWidget(_app());
    await _settle(tester);
    await _check(tester, 'Home');
    for (var i = 0; i < 9; i++) {
      final tile = find.byType(AfyaServiceTile).at(i);
      final name = tester.widget<AfyaServiceTile>(tile).label;
      await tester.tap(tile);
      await _settle(tester);
      final navigator =
          tester.state<NavigatorState>(find.byType(Navigator).first);
      expect(navigator.canPop(), isTrue, reason: '$name opens a page');
      await _check(tester, name.replaceAll('\n', ' '));
      navigator.pop();
      await _settle(tester);
    }
    for (final tab in ['Services', 'Messages', 'Profile']) {
      await tester.tap(find.byTooltip(tab).last);
      await _settle(tester);
      await _check(tester, tab);
    }
    await tester.ensureVisible(find.text('Accessibility'));
    await tester.tap(find.text('Accessibility'));
    await _settle(tester);
    expect(find.byType(AccessibilityPage), findsOneWidget);
    await _check(tester, 'Accessibility');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
    handle.dispose();
  });

  testWidgets('the video call says what each round button does',
      (tester) async {
    final handle = tester.ensureSemantics();
    _phone(tester);
    final engine = FakeAgoraEngine();
    await tester.pumpWidget(_host(AgoraCallPage(
        appointmentId: 'a1',
        repo: BookingRepository(ApiClient(dio: Dio(), tokenStore: _Store())),
        engine: engine,
        requestPermissions: () async => true,
        loadChat: () async => const Text('chat'),
        loadToken: () async => const RtcSessionDto(
            channelName: 'c',
            appId: 'a',
            token: 't',
            uid: 1,
            expiresInSeconds: 3600))));
    await tester.pump();
    await tester.pump();
    engine.simulateJoinSuccess();
    await tester.pump();
    await _check(tester, 'Video call');
    for (final name in [
      'Turn off microphone',
      'Turn off camera',
      'Switch camera',
      'Chat'
    ]) {
      expect(find.byTooltip(name), findsOneWidget);
    }
    await tester.tap(find.byTooltip('Turn off microphone'));
    await tester.pump();
    expect(find.byTooltip('Turn on microphone'), findsOneWidget);
    handle.dispose();
  });

  group('the Accessibility page', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final asked = <Object?>[];
    void phoneAnswers(bool opens) {
      asked.clear();
      messenger.setMockMethodCallHandler(DeviceSettings.channel, (call) async {
        asked.add((call.method, (call.arguments as Map)['colours']));
        return opens;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(DeviceSettings.channel, null));
    }

    testWidgets("opens Android's own settings", (tester) async {
      _phone(tester);
      phoneAnswers(true);
      await tester.pumpWidget(_host(const AccessibilityPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('a11y-read-aloud')));
      await tester.tap(find.byKey(const ValueKey('a11y-colours')));
      await tester.tap(find.byKey(const ValueKey('a11y-movement')));
      await tester.pumpAndSettle();
      expect(asked, const [
        ('openAccessibility', false),
        ('openAccessibility', true),
        ('openAccessibility', false),
      ]);
      expect(find.byType(SnackBar), findsNothing);
      expect(
          find.text('Use earphones if other people are near.'), findsOneWidget);
    });

    testWidgets('says where to go when the phone will not open them',
        (tester) async {
      _phone(tester);
      phoneAnswers(false);
      await tester.pumpWidget(_host(const AccessibilityPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('a11y-colours')));
      await tester.pumpAndSettle();
      expect(find.textContaining('then Accessibility.'), findsOneWidget);
    });

    for (final locale in const [Locale('en'), Locale('sw')]) {
      testWidgets('fits a small phone with large text in $locale',
          (tester) async {
        _phone(tester, const Size(320, 568));
        await tester.pumpWidget(
            _host(const AccessibilityPage(), locale: locale, text: 2));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.drag(find.byType(ListView), const Offset(0, -900));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('animations', () {
    // How far below its place the entrance still holds an item.
    double below(WidgetTester tester, String text) => tester
        .widget<Transform>(find
            .descendant(
                of: find
                    .ancestor(
                        of: find.text(text), matching: find.byType(Appear))
                    .first,
                matching: find.byType(Transform))
            .first)
        .transform
        .getTranslation()
        .y;
    Widget list(List<Widget> items) =>
        _host(Scaffold(body: ListView(children: appearAll(items))));

    testWidgets('items are there at once and settle one after another',
        (tester) async {
      await tester.pumpWidget(list(const [
        Text('first'),
        SizedBox(height: 10),
        Text('second'),
      ]));
      // Never see-through: a fade showed an empty page first.
      expect(
          find.descendant(
              of: find.byType(Appear),
              matching: find.byWidgetPredicate((w) =>
                  w is FadeTransition || w is Opacity || w is AnimatedOpacity)),
          findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      expect(below(tester, 'first'), greaterThan(0));
      expect(below(tester, 'first'), lessThan(below(tester, 'second')));
      expect(below(tester, 'second'), lessThan(16));
      await tester.pumpAndSettle();
      expect(below(tester, 'second'), 0);
    });

    testWidgets("Android's remove animations shows them at once",
        (tester) async {
      removeAnimations(tester);
      await tester.pumpWidget(list(const [Text('first'), Text('second')]));
      expect(below(tester, 'second'), 0);
    });

    testWidgets('new data in the same place does not play again',
        (tester) async {
      await tester.pumpWidget(list(const [Text('one')]));
      await tester.pumpAndSettle();
      await tester.pumpWidget(list(const [Text('two')]));
      expect(below(tester, 'two'), 0);
      await tester.pumpWidget(list(const [Center(child: Text('three'))]));
      await tester.pump(const Duration(milliseconds: 60));
      expect(below(tester, 'three'), greaterThan(0));
      await tester.pumpAndSettle();
    });

    testWidgets('a tab is built when first opened, kept, and rests when hidden',
        (tester) async {
      _phone(tester);
      await tester.pumpWidget(_app());
      await _settle(tester);
      Finder page(Type type) => find.byType(type, skipOffstage: false);
      expect(page(PatientHomePage), findsOneWidget);
      expect(page(PatientServicesPage), findsNothing);
      expect(page(PatientProfilePage), findsNothing);

      await tester.tap(find.byTooltip('Services').last);
      await tester.pump();
      expect(find.byType(PatientServicesPage), findsOneWidget);
      expect(page(PatientHomePage), findsOneWidget,
          reason: 'it keeps its place');
      expect(TickerMode.valuesOf(tester.element(page(PatientHomePage))).enabled,
          isFalse);
      expect(
          TickerMode.valuesOf(tester.element(page(PatientServicesPage)))
              .enabled,
          isTrue);

      await tester.tap(find.byTooltip('Home').last);
      await tester.pump();
      expect(TickerMode.valuesOf(tester.element(page(PatientHomePage))).enabled,
          isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 2));
    });

    testWidgets('the tab pill slides to the chosen side', (tester) async {
      var chosen = 0;
      await tester.pumpWidget(_host(Scaffold(
          body: StatefulBuilder(
              builder: (_, set) => AfyaSegmentedTabs(
                  expand: true,
                  labels: const ['Active', 'Past'],
                  selected: chosen,
                  onSelected: (i) => set(() => chosen = i))))));
      final pill = find.byType(FractionallySizedBox);
      final box =
          find.descendant(of: pill, matching: find.byType(DecoratedBox));
      final start = tester.getCenter(box).dx;
      await tester.tap(find.text('Past'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final middle = tester.getCenter(box).dx;
      await tester.pumpAndSettle();
      final end = tester.getCenter(box).dx;
      expect(middle, inExclusiveRange(start, end));
      expect(end, closeTo(tester.getCenter(find.text('Past')).dx, 6));
    });
  });

  group('a weak phone', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() {
      DeviceSettings.weakPhone.value = false;
      messenger.setMockMethodCallHandler(DeviceSettings.channel, null);
    });

    test('is what Android says it is; no answer keeps the full look', () async {
      for (final answer in [true, false]) {
        messenger.setMockMethodCallHandler(DeviceSettings.channel,
            (call) async => call.method == 'lowMemory' ? answer : null);
        await DeviceSettings.detect();
        expect(DeviceSettings.weakPhone.value, answer);
      }
      messenger.setMockMethodCallHandler(DeviceSettings.channel,
          (_) async => throw PlatformException(code: 'UNAVAILABLE'));
      await DeviceSettings.detect();
      expect(DeviceSettings.weakPhone.value, isFalse);
    });

    testWidgets('has no live blur; others have one, the frost of the bar',
        (tester) async {
      _phone(tester);
      for (final weak in [false, true]) {
        DeviceSettings.weakPhone.value = weak;
        await tester.pumpWidget(_host(Scaffold(
            key: UniqueKey(),
            bottomNavigationBar:
                PatientBottomNav(selected: 0, onSelected: (_) {}))));
        expect(find.byType(PatientBottomNav), findsOneWidget);
        expect(
            find.byType(BackdropFilter), weak ? findsNothing : findsOneWidget);
      }
    });
  });

  // Colour is never the only signal: a pressed card also moves, and the
  // chosen tab is also announced.
  testWidgets('the chosen tab is announced, not only coloured', (tester) async {
    final handle = tester.ensureSemantics();
    for (final expand in [true, false]) {
      await tester.pumpWidget(_host(Scaffold(
          body: AfyaSegmentedTabs(
              expand: expand,
              labels: const ['Learn', 'Videos'],
              selected: 1,
              onSelected: (_) {}))));
      await tester.pumpAndSettle();
      expect(tester.getSemantics(find.text('Videos')),
          isSemantics(isButton: true, isSelected: true));
      expect(tester.getSemantics(find.text('Learn')),
          isSemantics(isButton: true, isSelected: false));
    }
    handle.dispose();
  });
}
