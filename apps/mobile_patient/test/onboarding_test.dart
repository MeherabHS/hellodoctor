import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/features/onboarding/onboarding_guide.dart';
import 'package:hellodoctor_mobile_patient/features/onboarding/onboarding_page.dart';
import 'package:hellodoctor_mobile_patient/features/onboarding/onboarding_parts.dart';
import 'package:hellodoctor_mobile_patient/features/onboarding/onboarding_scene.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/locale_controller.dart';

class _Store implements TokenStore {
  _Store([Map<String, String>? values]) : values = values ?? {};
  final Map<String, String> values;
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

/// No picture can be read from this one.
class _NoPictures extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => throw FlutterError('no $key');
}

final _button = find.byKey(const ValueKey('onboarding-next'));
final _skip = find.byKey(const ValueKey('onboarding-skip'));
Finder _card(String id) => find.byKey(ValueKey('onboarding-card-$id'));
final _cards = [for (final row in homeTileRows) ...row];

/// What she says about each card.
Map<String, String> _says(AppLocalizations l) => {
      'prevention': l.onboardingCardPrevention,
      'support_chat': l.onboardingCardSupportChat,
      'peer': l.onboardingCardPeer,
      'book': l.onboardingCardBook,
      'reminders': l.onboardingCardReminders,
      'records': l.onboardingCardRecords,
      'facilities': l.onboardingCardFacilities,
      'videos': l.onboardingCardVideos,
      'more': l.onboardingCardMore,
    };
final _en = lookupAppLocalizations(const Locale('en'));
final _sw = lookupAppLocalizations(const Locale('sw'));

Widget _app(Widget home, {Locale? locale}) => MaterialApp(
    theme: PatientTokens.theme(),
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home);

void main() {
  // The real letters: the sizes below depend on them.
  setUpAll(() => (FontLoader('Plus Jakarta Sans')
        ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
      .load());
  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.physicalSize =
        const Size(1080, 2340);
    binding.platformDispatcher.views.first.devicePixelRatio = 3;
  });
  tearDown(() {
    final view =
        TestWidgetsFlutterBinding.instance.platformDispatcher.views.first;
    view.resetPhysicalSize();
    view.resetDevicePixelRatio();
  });

  // The green below the hill is the page's own colour, so anything painted
  // there shows: the rising sun did (2026-12-26).
  testWidgets('the rising sun does not shine through the hill', (tester) async {
    const size = Size(400, 800), sun = Offset(200, 460);
    final recorder = ui.PictureRecorder();
    SavannaPainter(() => const SceneLook(
        hill: 400,
        land: 300,
        sun: sun,
        sunSize: 90,
        trees: [Acacia(Offset(330, 330), 1)],
        birds: Offset(-200, 0))).paint(Canvas(recorder), size);
    final pixels = await tester.runAsync(() async {
      final image = await recorder.endRecording().toImage(400, 800);
      return image.toByteData();
    });
    int alpha(double x, double y) =>
        pixels!.getUint8((y.toInt() * 400 + x.toInt()) * 4 + 3);
    expect(alpha(sun.dx, 400), 255);
    for (var y = 400 + belowHill; y < 800; y += 4) {
      expect(alpha(sun.dx, y), 0, reason: 'painted at $y');
    }
  });

  /// Until she is there; she comes without her pictures here, as loading
  /// them takes real time.
  Future<void> arrive(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  testWidgets('she explains every card in the order of Home, then lets go',
      (tester) async {
    var done = 0;
    await tester.pumpWidget(_app(OnboardingPage(onDone: () => done++)));
    await arrive(tester);
    expect(find.text('Karibu!'), findsOneWidget);
    expect(find.text('Your health is\nin your hands.'), findsOneWidget);

    await tap(tester, _button);
    expect(find.text('Karibu!'), findsNothing);
    final says = _says(_en);
    expect(says.keys.toSet(), _cards.toSet());
    for (final (i, id) in _cards.indexed) {
      expect(find.text(says[id]!), findsOneWidget, reason: id);
      expect(find.textContaining(i < 8 ? 'Next: ' : 'Finish'), findsOneWidget);
      await tap(tester, _button);
    }
    expect(find.text('You’re ready.\nTwende!'), findsOneWidget);
    expect(find.text('Get Started'), findsOneWidget);
    expect(_card('book'), findsNothing);
    expect(done, 0);
    await tester.tap(_button);
    expect(done, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tapped card is explained, and the button goes on from there',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_app(OnboardingPage(onDone: () {})));
    await arrive(tester);
    await tap(tester, _button);
    await tap(tester, _card('videos'));
    expect(find.text(_en.onboardingCardVideos), findsOneWidget);
    expect(find.text('Next: More'), findsOneWidget);
    // TalkBack reads her words by themselves, and which cards are done.
    expect(
        tester.getSemantics(find
            .bySemanticsLabel('Videos & Quizzes. ${_en.onboardingCardVideos}')),
        isSemantics(isLiveRegion: true));
    expect(tester.getSemantics(_card('prevention')),
        isSemantics(value: 'Explained', isButton: true, hasTapAction: true));
    expect(tester.getSemantics(_card('videos')), isSemantics(isSelected: true));
    expect(tester.getSemantics(_card('book')),
        isSemantics(value: '', isSelected: false));

    // After the last card come the ones not explained yet.
    await tap(tester, _button);
    expect(find.text('Next: HIV Support Chat'), findsOneWidget);
    // The card she has explains itself again and counts once.
    await tap(tester, _card('more'));
    expect(find.text('Next: HIV Support Chat'), findsOneWidget);
    semantics.dispose();
  });

  for (final size in const [Size(360, 780), Size(360, 800), Size(411, 891)]) {
    testWidgets(
        'all nine cards are in view on a ${size.width} x '
        '${size.height} phone', (tester) async {
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      // With Android's three buttons, the tallest bottom bar.
      tester.view.padding = const FakeViewPadding(top: 28 * 3, bottom: 48 * 3);
      addTearDown(tester.view.resetPadding);
      for (final locale in const [Locale('en'), Locale('sw')]) {
        await tester.pumpWidget(_app(
            OnboardingPage(key: UniqueKey(), onDone: () {}),
            locale: locale));
        await arrive(tester);
        await tap(tester, _button);
        for (final id in _cards) {
          expect(tester.getRect(_card(id)).bottom,
              lessThanOrEqualTo(tester.getRect(_button).top - 9),
              reason: '$locale $id');
        }
      }
    });
  }

  testWidgets('Skip leaves from every screen', (tester) async {
    var done = 0;
    await tester.pumpWidget(_app(OnboardingPage(onDone: () => done++)));
    await arrive(tester);
    await tester.tap(_skip);
    await tap(tester, _button);
    await tester.tap(_skip);
    for (var i = 0; i < 9; i++) {
      await tap(tester, _button);
    }
    expect(find.text('Get Started'), findsOneWidget);
    await tester.tap(_skip);
    expect(done, 3);
  });

  testWidgets('Android Back goes one screen back, and out from the first',
      (tester) async {
    final left = <String>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      left.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(_app(OnboardingPage(onDone: () {})));
    await arrive(tester);
    for (var i = 0; i < 10; i++) {
      await tap(tester, _button);
    }
    expect(find.text('Get Started'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_card('book'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Karibu!'), findsOneWidget);
    expect(left, isNot(contains('SystemNavigator.pop')));
    await tester.binding.handlePopRoute();
    expect(left, contains('SystemNavigator.pop'));
  });

  testWidgets('tapping about while everything moves does no harm',
      (tester) async {
    var done = 0;
    await tester.pumpWidget(_app(OnboardingPage(onDone: () => done++)));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.tap(_button);
    await tester.pump(const Duration(milliseconds: 500));
    for (final id in ['book', 'prevention', 'book', 'support_chat']) {
      await tester.tap(_card(id), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 90));
    }
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(_button);
    await tester.pump(const Duration(milliseconds: 200));
    await arrive(tester);
    expect(find.text(_en.onboardingCardPrevention), findsOneWidget);
    // Leaving in the middle of a flight leaves nothing running.
    await tester.tap(_card('book'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
    expect(done, 0);
  });

  testWidgets('her words come one after another, and are read out whole',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_app(OnboardingPage(onDone: () {})));
    await arrive(tester);
    await tap(tester, _button);
    await tester.tap(_card('book'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    final spoken = tester.widget<Text>(find.descendant(
        of: find.byType(SpokenText), matching: find.byType(Text)));
    final (shown, hidden) = switch (spoken.textSpan! as TextSpan) {
      TextSpan(children: [final TextSpan a, final TextSpan b]) => (a, b),
      _ => throw StateError('she has finished already'),
    };
    expect(shown.text, startsWith('Choose a'));
    expect(hidden.text, startsWith(' '), reason: 'whole words only');
    expect(hidden.style!.color, Colors.transparent);
    expect(
        find.bySemanticsLabel('Book Consultation. ${_en.onboardingCardBook}'),
        findsOneWidget);
    await tester.pumpAndSettle();
    semantics.dispose();
  });

  testWidgets('nothing moves between two blinks', (tester) async {
    await tester.pumpWidget(_app(OnboardingPage(onDone: () {})));
    await arrive(tester);
    var moving = 0;
    for (var i = 0; i < 300; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (tester.binding.hasScheduledFrame) moving++;
    }
    // Half a minute: a handful of blinks of a fifth of a second.
    expect(moving, inInclusiveRange(4, 45));
  });

  testWidgets('with "remove animations" everything is there at once',
      (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(_app(OnboardingPage(onDone: () {})));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Karibu!'), findsOneWidget);
    await tester.tap(_button);
    // The press itself takes a moment; her words do not.
    await tester.pump();
    expect(find.text(_en.onboardingCardPrevention), findsOneWidget);
    await tester.tap(_card('book'));
    await tester.pump();
    final spoken = tester.widget<Text>(find.descendant(
        of: find.byType(SpokenText), matching: find.byType(Text)));
    expect((spoken.textSpan! as TextSpan).children, hasLength(1));
    await arrive(tester);
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.hasScheduledFrame, isFalse);
    }
  });

  testWidgets('works without her pictures', (tester) async {
    var done = 0;
    await tester.pumpWidget(DefaultAssetBundle(
        bundle: _NoPictures(),
        child: _app(OnboardingPage(onDone: () => done++))));
    await arrive(tester);
    await tap(tester, _button);
    expect(find.text(_en.onboardingCardPrevention), findsOneWidget);
    await tester.tap(_skip);
    expect(done, 1);
    // The missing pictures themselves are reported, nothing else.
    tester.takeException();
  });

  testWidgets('her pictures have the shape the app counts on', (tester) async {
    await tester.runAsync(() async {
      Future<ui.Image> open(String name) async {
        final data = await rootBundle.load('assets/onboarding/$name.webp');
        final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
        return (await codec.getNextFrame()).image;
      }

      for (final pose in GuidePose.values) {
        final body = await open('guide_${pose.name}');
        expect(Size(body.width / 2, body.height / 2), pose.size);
        final face = await open('guide_${pose.name}_face');
        expect(face.height / 2, 2 * pose.eyes.height + pose.mouth.height);
        expect(face.width / 2, 3 * pose.mouth.width);
      }
    });
  });

  test('her face moves in one piece, and only her head and hand move', () {
    for (final pose in GuidePose.values) {
      for (final part in [pose.eyes, pose.mouth]) {
        // A turn is a straight-line change, so the middle moves as the mean
        // of the corners when all of it turns alike.
        final corners = [
          part.topLeft,
          part.topRight,
          part.bottomLeft,
          part.bottomRight
        ].map((p) => pose.moved(p, .03, 0)).reduce((a, b) => a + b);
        final middle = pose.moved(part.center, .03, 0);
        expect((corners / 4 - middle).distance, lessThan(.05));
      }
      // Her shirt at the hill stays where it is.
      expect(pose.moved(Offset(250, pose.size.height), .03, .1), Offset.zero);
    }
    final palm = GuidePose.palm.moved(GuidePose.inHand, 0, .1);
    expect(palm.dy, greaterThan(15), reason: 'her hand gives under a card');
  });

  test('all her words can be read', () {
    double contrast(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      return (x > y ? x + .05 : y + .05) / (x > y ? y + .05 : x + .05);
    }

    for (final (text, on) in [
      (TourColors.ink, TourColors.gold),
      (TourColors.red, TourColors.cream),
      (TourColors.speech, TourColors.cream),
      (TourColors.onHill, TourColors.hill),
      (Colors.white, TourColors.red),
      // Skip, where the sky behind it is brightest: on the sun.
      (
        Colors.white,
        Color.alphaBlend(TourColors.pill, const Color(0xFFE8481F))
      ),
    ]) {
      expect(contrast(text, on), greaterThan(4.5), reason: '$text on $on');
    }
  });

  testWidgets('the gate shows onboarding once, then remembers it',
      (tester) async {
    final store = _Store();
    await tester.pumpWidget(_app(OnboardingGate(
        store: store, child: const Text('home', key: ValueKey('home')))));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home')), findsOneWidget);
    expect(store.values[onboardingSeenKey], '1');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(OnboardingGate(
        store: store, child: const Text('home', key: ValueKey('home')))));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingPage), findsNothing);
    expect(find.byKey(const ValueKey('home')), findsOneWidget);
  });

  for (final (size, ratio) in const [
    (Size(720, 1280), 2.5),
    (Size(720, 1280), 2.0),
    (Size(1080, 2400), 2.5),
    (Size(1440, 3200), 3.5),
    (Size(1600, 2560), 3.5),
    (Size(1600, 2560), 2.0),
    // Lying on its side.
    (Size(2340, 1080), 2.625),
  ]) {
    testWidgets('fits ${size.width}x${size.height} at $ratio', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = ratio;
      final screen = size / ratio;
      for (final (l, scale) in [(_en, 1.0), (_sw, 1.0), (_sw, 2.0)]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final reason = '$screen ${l.localeName} text x$scale';
        await tester.pumpWidget(_app(
            OnboardingPage(key: UniqueKey(), onDone: () {}),
            locale: Locale(l.localeName)));
        await arrive(tester);
        void onScreen() {
          expect(tester.takeException(), isNull, reason: reason);
          final button = tester.getRect(_button), skip = tester.getRect(_skip);
          expect(button.bottom <= screen.height && button.left >= 0, isTrue,
              reason: reason);
          expect(skip.top >= 0 && skip.right <= screen.width, isTrue,
              reason: reason);
          expect(skip.height, greaterThanOrEqualTo(40));
        }

        onScreen();
        await tap(tester, _button);
        onScreen();
        // Every card can be brought into view and tapped, and then the page
        // is back at the top, where she is.
        for (final id in _cards) {
          await tester.ensureVisible(_card(id));
          await tester.pumpAndSettle();
          final card = tester.getRect(_card(id));
          expect(card.left >= 0 && card.right <= screen.width, isTrue,
              reason: '$reason $id');
          for (final name in tester.renderObjectList<RenderParagraph>(find
              .descendant(of: _card(id), matching: find.byType(RichText)))) {
            expect(name.didExceedMaxLines, isFalse, reason: '$reason $id');
          }
          await tester.tapAt(card.topCenter + const Offset(0, 8));
          await tester.pumpAndSettle();
          expect(find.text(_says(l)[id]!), findsOneWidget,
              reason: '$reason $id');
        }
        onScreen();
        await tap(tester, _button);
        expect(find.text(l.onboardingReadyTitle), findsOneWidget,
            reason: reason);
        onScreen();
      }
    });
  }

  String jwt(String sub) => 'h.${base64Url.encode(utf8.encode(jsonEncode({
            'sub': sub
          }))).replaceAll('=', '')}.s';

  testWidgets('onboarding shows once per signed-in account on this phone',
      (tester) async {
    final store = _Store({'access_token': jwt('patient-a')});
    Widget gate() => _app(OnboardingGate(
        key: UniqueKey(),
        store: store,
        child: const Text('home', key: ValueKey('home'))));
    await tester.pumpWidget(gate());
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    await tester.pumpAndSettle();
    expect(store.values['$onboardingSeenKey:patient-a'], '1');

    await tester.pumpWidget(gate());
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingPage), findsNothing);

    // A new account (e.g. just registered) on the same phone sees it.
    store.values['access_token'] = jwt('patient-b');
    await tester.pumpWidget(gate());
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingPage), findsOneWidget);
  });

  test('signing out keeps the onboarding flag of every account', () async {
    FlutterSecureStorage.setMockInitialValues({
      '$onboardingSeenKey:patient-a': '1',
      'access_token': 'a',
    });
    final store = SecureTokenStore(const FlutterSecureStorage());
    await store.clear();
    expect(await store.read('access_token'), isNull);
    expect(await store.read('$onboardingSeenKey:patient-a'), '1');
  });

  test('signing out clears the session but not the onboarding flag', () async {
    FlutterSecureStorage.setMockInitialValues({
      onboardingSeenKey: '1',
      'access_token': 'a',
      'refresh_token': 'r',
    });
    final store = SecureTokenStore(const FlutterSecureStorage());
    await store.clear();
    expect(await store.read('access_token'), isNull);
    expect(await store.read('refresh_token'), isNull);
    expect(await store.read(onboardingSeenKey), '1');

    FlutterSecureStorage.setMockInitialValues({'access_token': 'a'});
    await store.clear();
    expect(await store.read(onboardingSeenKey), isNull);
  });

  testWidgets('a storage error never blocks the app', (tester) async {
    final store = _Store()..failReads = true;
    await tester.pumpWidget(_app(OnboardingGate(
        store: store, child: const Text('home', key: ValueKey('home')))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home')), findsOneWidget);
  });

  testWidgets('Swahili copy is used when the app is in Swahili',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        locale: const Locale('sw'),
        theme: PatientTokens.theme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OnboardingPage(onDone: () {})));
    await arrive(tester);
    expect(find.text('Ruka'), findsOneWidget);
    expect(find.text('Nionyeshe'), findsOneWidget);
    await tap(tester, _button);
    for (final id in _cards) {
      expect(find.text(_says(_sw)[id]!), findsOneWidget);
      await tap(tester, _button);
    }
    expect(find.text('Uko tayari.\nTwende!'), findsOneWidget);
    expect(find.text('Anza'), findsOneWidget);
  });

  testWidgets('EN | SW beside Skip switches onboarding and keeps the choice',
      (tester) async {
    final store = _Store();
    final locale = LocaleController(store);
    await tester.pumpWidget(ListenableBuilder(
      listenable: locale,
      builder: (_, __) => ChangeNotifierProvider<LocaleController>.value(
        value: locale,
        child: MaterialApp(
            theme: PatientTokens.theme(),
            locale: locale.locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: OnboardingPage(onDone: () {})),
      ),
    ));
    await arrive(tester);
    expect(find.text('Skip'), findsOneWidget);
    expect(find.text('EN'), findsOneWidget);
    expect(find.text('SW'), findsOneWidget);

    // In the middle of the tour, which goes on in the other language.
    await tap(tester, _button);
    await tap(tester, _card('book'));
    await tester.tap(find.byKey(const ValueKey('onboarding-language-sw')));
    await tester.pumpAndSettle();
    expect(find.text('Ruka'), findsOneWidget);
    expect(find.text(_sw.onboardingCardBook), findsOneWidget);
    expect(find.text('Inayofuata: Vikumbusho'), findsOneWidget);
    expect(store.values['patient_locale_v1'], 'sw');

    await tester.tap(find.byKey(const ValueKey('onboarding-language-en')));
    await tester.pumpAndSettle();
    expect(find.text('Skip'), findsOneWidget);
    expect(store.values['patient_locale_v1'], 'en');
  });

  test('a language chosen while signed out is saved after sign-in', () async {
    final locale = LocaleController(_Store());
    var signedIn = false;
    final synced = <String>[];
    locale.bindBackendSync((code) async {
      if (!signedIn) throw StateError('signed out');
      synced.add(code);
    });
    await locale.setLocale('sw');
    await Future<void>.delayed(Duration.zero);
    expect(synced, isEmpty);
    signedIn = true;
    locale.flushPendingSync();
    await Future<void>.delayed(Duration.zero);
    expect(synced, ['sw']);
    locale.flushPendingSync();
    await Future<void>.delayed(Duration.zero);
    expect(synced, ['sw'], reason: 'nothing pending once saved');
  });
}
