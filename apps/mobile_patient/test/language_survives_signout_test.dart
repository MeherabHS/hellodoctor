import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/locale_controller.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';

// B3 (bug audit 2026-12-22): signing out or an expired session deleted the
// chosen language, so the app came back in English after a restart.
void main() {
  test('sign-out clears the session but keeps the chosen language', () async {
    FlutterSecureStorage.setMockInitialValues({
      'access_token': 'a',
      'refresh_token': 'r',
      onboardingSeenKey: '1',
      '$homeTipTurnKey:u1': '3',
    });
    final store = SecureTokenStore(const FlutterSecureStorage());
    final language = LocaleController(store);
    await language.setLocale('sw');

    await store.clear();

    expect(await store.read('access_token'), isNull);
    expect(await store.read('refresh_token'), isNull);
    expect(await store.read(onboardingSeenKey), '1');
    // Or every sign-in would start with the same Home card.
    expect(await store.read('$homeTipTurnKey:u1'), '3');
    final afterRestart = LocaleController(store);
    await afterRestart.load();
    expect(afterRestart.locale.languageCode, 'sw');
  });
}
