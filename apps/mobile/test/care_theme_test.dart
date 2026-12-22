import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/care_colors.dart';
import 'package:hellodoctor_mobile/core/theme/care_theme.dart';
import 'package:hellodoctor_mobile/core/theme/peer_tokens.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/appearance_switch.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

class _Store implements TokenStore {
  final values = <String, String>{};
  Completer<void>? readGate;
  bool failWrites = false;
  @override
  Future<String?> read(String key) async {
    await readGate?.future;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('storage unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

double _luminance(Color c) {
  double channel(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
}

double _contrast(Color a, Color b) {
  final x = _luminance(a), y = _luminance(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

Widget _app(CareThemeController controller, Widget home) => CareThemeScope(
    controller: controller,
    child: ListenableBuilder(
        listenable: controller,
        builder: (_, __) => MaterialApp(
            theme: DoctorTokens.theme(),
            darkTheme: DoctorTokens.darkTheme(),
            themeMode: controller.mode,
            home: home)));

void main() {
  group('CareThemeController', () {
    test('follows the phone until a choice is stored', () async {
      final controller = CareThemeController(_Store());
      await controller.load();
      expect(controller.choice, CareThemeChoice.auto);
      expect(controller.mode, ThemeMode.system);
    });

    test('restores a stored choice and ignores unknown values', () async {
      final store = _Store()..values[CareThemeController.storageKey] = 'dark';
      final controller = CareThemeController(store);
      await controller.load();
      expect(controller.mode, ThemeMode.dark);

      store.values[CareThemeController.storageKey] = 'sepia';
      final other = CareThemeController(store);
      await other.load();
      expect(other.choice, CareThemeChoice.auto);
    });

    test('a choice is applied at once and stored on the phone', () async {
      final store = _Store();
      final controller = CareThemeController(store);
      var notified = 0;
      controller.addListener(() => notified++);
      await controller.choose(CareThemeChoice.light);
      expect(controller.mode, ThemeMode.light);
      expect(store.values[CareThemeController.storageKey], 'light');
      expect(notified, 1);
      await controller.choose(CareThemeChoice.light);
      expect(notified, 1, reason: 'the same choice is not re-applied');
    });

    test('a choice made while loading wins over the stored one', () async {
      final store = _Store()
        ..values[CareThemeController.storageKey] = 'dark'
        ..readGate = Completer<void>();
      final controller = CareThemeController(store);
      final loading = controller.load();
      await controller.choose(CareThemeChoice.light);
      store.readGate!.complete();
      await loading;
      expect(controller.choice, CareThemeChoice.light);
    });

    test('a storage failure keeps the choice for this session', () async {
      final store = _Store()..failWrites = true;
      final controller = CareThemeController(store);
      await controller.choose(CareThemeChoice.dark);
      expect(controller.mode, ThemeMode.dark);
    });
  });

  test('signing out keeps the Appearance choice and clears the session',
      () async {
    expect(keptOnSignOutKeys, contains(CareThemeController.storageKey));
    FlutterSecureStorage.setMockInitialValues({
      CareThemeController.storageKey: 'dark',
      'access_token': 'a',
      'refresh_token': 'r',
      'doctor_locale_v1': 'sw',
    });
    final store = SecureTokenStore(const FlutterSecureStorage());
    await store.clear();
    expect(await store.read(CareThemeController.storageKey), 'dark');
    expect(await store.read('access_token'), isNull);
    expect(await store.read('refresh_token'), isNull);
    expect(await store.read('doctor_locale_v1'), isNull);
  });

  group('palette', () {
    test('light values are the existing tokens, unchanged', () {
      const c = CareColors.light;
      expect(c.navy, DoctorTokens.navy);
      expect(c.screen, DoctorTokens.screen);
      expect(c.primary, DoctorTokens.primary);
      expect(c.primaryInk, DoctorTokens.primary);
      expect(c.peerGreen, PeerTokens.green);
      expect(c.mint, PeerTokens.mint);
      expect(c.pick(const Color(0xFFE9F7EE), CareDark.highlight),
          const Color(0xFFE9F7EE));
      expect(DoctorTokens.theme().extension<CareColors>(), CareColors.light);
      expect(DoctorTokens.darkTheme().extension<CareColors>(), CareColors.dark);
    });

    test('every dark text pair meets WCAG AA', () {
      final pairs = <String, (Color, Color)>{
        'text on surface': (CareDark.text, CareDark.surface),
        'text on raised': (CareDark.text, CareDark.raised),
        'body on surface': (CareDark.body, CareDark.surface),
        'secondary on surface': (CareDark.secondary, CareDark.surface),
        'secondary on subtle': (CareDark.secondary, CareDark.subtle),
        'hint on surface': (CareDark.hint, CareDark.surface),
        'primary text on surface': (CareDark.primaryText, CareDark.surface),
        'primary text on highlight': (CareDark.primaryText, CareDark.highlight),
        'white on primary': (Colors.white, CareDark.primary),
        'on highlight': (CareDark.onHighlight, CareDark.highlight),
        'warning on surface': (CareDark.warning, CareDark.surface),
        'on warning': (CareDark.onWarning, CareDark.warningContainer),
        'info on surface': (CareDark.info, CareDark.surface),
        'on info': (CareDark.onInfo, CareDark.infoContainer),
        'danger on surface': (CareDark.danger, CareDark.surface),
        'on danger': (CareDark.onDanger, CareDark.dangerContainer),
        'purple on surface': (CareDark.purple, CareDark.surface),
        'on purple': (CareDark.onPurple, CareDark.purpleContainer),
        'on peach': (CareDark.onPeach, CareDark.peachContainer),
        'on available': (CareDark.onAvailable, CareDark.available),
        'on booked': (CareDark.onInfo, CareDark.booked),
        'wordmark on page': (CareDark.wordmark, CareDark.bg),
      };
      for (final entry in pairs.entries) {
        expect(_contrast(entry.value.$1, entry.value.$2),
            greaterThanOrEqualTo(4.5),
            reason: entry.key);
      }
      // Button fills stay visible against the page and cards (3:1).
      expect(_contrast(CareDark.primary, CareDark.bg), greaterThanOrEqualTo(3));
    });
  });

  testWidgets('switching theme keeps the open screen and its route',
      (tester) async {
    final controller = CareThemeController(_Store());
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(_app(
        controller,
        Navigator(
            key: navigator,
            onGenerateRoute: (_) =>
                MaterialPageRoute(builder: (_) => const Text('home')))));
    navigator.currentState!.push(MaterialPageRoute(
        builder: (context) =>
            Text('consultation', style: TextStyle(color: context.care.navy))));
    await tester.pumpAndSettle();

    await controller.choose(CareThemeChoice.dark);
    await tester.pumpAndSettle();
    final text = tester.widget<Text>(find.text('consultation'));
    expect(text.style!.color, CareDark.text);
    expect(navigator.currentState!.canPop(), isTrue);

    await controller.choose(CareThemeChoice.light);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text('consultation')).style!.color,
        DoctorTokens.navy);
  });

  testWidgets('sign-in and onboarding areas stay light in dark mode',
      (tester) async {
    final controller = CareThemeController(_Store());
    await controller.choose(CareThemeChoice.dark);
    late CareColors outside, inside;
    await tester.pumpWidget(_app(controller, Builder(builder: (context) {
      outside = context.care;
      return CareLightOnly(child: Builder(builder: (context) {
        inside = context.care;
        return const SizedBox();
      }));
    })));
    await tester.pumpAndSettle();
    expect(outside.isDark, isTrue);
    expect(inside.isDark, isFalse);
  });

  testWidgets('the Appearance switch sets Auto, Light and Dark',
      (tester) async {
    expect(careDarkModeEnabled, isTrue);
    final store = _Store();
    final controller = CareThemeController(store);
    await tester.pumpWidget(CareThemeScope(
        controller: controller,
        child: ListenableBuilder(
            listenable: controller,
            builder: (_, __) => MaterialApp(
                theme: DoctorTokens.theme(),
                darkTheme: DoctorTokens.darkTheme(),
                themeMode: controller.mode,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                    body: Center(
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                  Builder(builder: (c) => Text(appearanceSummary(c))),
                  const AppearanceSwitch(),
                ])))))));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Follow phone setting'), findsOneWidget);
    expect(find.text('Auto follows your phone'), findsOneWidget);
    expect(find.bySemanticsLabel('Light'), findsOneWidget);
    expect(find.bySemanticsLabel('Dark'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('appearance-dark')));
    await tester.pumpAndSettle();
    expect(controller.mode, ThemeMode.dark);
    expect(store.values[CareThemeController.storageKey], 'dark');
    final context = tester.element(find.byType(AppearanceSwitch));
    expect(Theme.of(context).brightness, Brightness.dark);
    expect(context.care.isDark, isTrue);
    expect(find.text('Always dark'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('appearance-light')));
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(find.byType(AppearanceSwitch))).brightness,
        Brightness.light);
    expect(find.text('Always light'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('appearance-auto')));
    await tester.pumpAndSettle();
    expect(controller.mode, ThemeMode.system);
    expect(find.text('Auto follows your phone'), findsOneWidget);
    expect(store.values[CareThemeController.storageKey], 'auto');
  });
}
