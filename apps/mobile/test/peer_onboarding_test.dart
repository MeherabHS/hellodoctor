import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/features/onboarding/account_onboarding_gate.dart';
import 'package:hellodoctor_mobile/features/onboarding/peer_onboarding_page.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';
import 'package:hellodoctor_mobile/core/l10n/doctor_locale.dart';

class _Store implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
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

  testWidgets('gate: once per peer account', (tester) async {
    final store = _Store();
    Widget gate(String? account) => _app(PeerOnboardingGate(
        store: store,
        account: account,
        child: const Text('peer home', key: ValueKey('peer-home'))));
    await tester.pumpWidget(gate('peer-1'));
    await decided(tester);
    expect(find.byType(PeerOnboardingPage), findsOneWidget);
    await tester.tap(_key('peer-onboarding-finish'));
    await decided(tester);
    expect(_key('peer-home'), findsOneWidget);
    expect(store.values[onboardingSeenKey('peer', 'peer-1')], '1');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(gate('peer-1'));
    await decided(tester);
    expect(find.byType(PeerOnboardingPage), findsNothing);
  });

  test('signing out keeps doctor and peer onboarding flags', () async {
    FlutterSecureStorage.setMockInitialValues({
      onboardingSeenKey('peer', 'peer-1'): '1',
      onboardingSeenKey('doctor', 'doc-1'): '1',
      'access_token': 'a',
    });
    final store = SecureTokenStore(const FlutterSecureStorage());
    await store.clear();
    expect(await store.read('access_token'), isNull);
    expect(await store.read(onboardingSeenKey('peer', 'peer-1')), '1');
    expect(await store.read(onboardingSeenKey('doctor', 'doc-1')), '1');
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
            _app(PeerOnboardingPage(onDone: () {}), locale: locale.locale),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Get Started'), findsOneWidget);
    expect(find.text('SW'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('onboarding-language-sw')));
    await tester.pumpAndSettle();
    expect(find.text('Anza'), findsOneWidget);
    expect(find.textContaining('Karibu, Mwelekezi Rika'), findsOneWidget);
    expect(store.values['doctor_locale_v1'], 'sw');
    await locale.serverSync;
    expect(saved, ['sw']);

    // Tapping the language already shown changes nothing.
    await tester.tap(find.byKey(const ValueKey('onboarding-language-sw')));
    await tester.pumpAndSettle();
    expect(saved, ['sw']);
  });
}
