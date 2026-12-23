// End-to-end, on the emulator, against the throwaway server (deploy/e2e):
// the seeded doctor signs in, every tab loads real data, and the Appearance
// switch turns the signed-in app dark and back. Saves a screenshot of each
// screen when run with `flutter drive` (test_driver/integration_test.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/care_flows.dart';
import 'support/e2e.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  var surfaceReady = false;

  Future<void> shot(WidgetTester tester, String name) async {
    // Let the screen finish loading and animating first.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    if (!surfaceReady) {
      await binding.convertFlutterSurfaceToImage();
      surfaceReady = true;
    }
    await tester.pump();
    await binding.takeScreenshot(name);
  }

  Future<void> openTab(WidgetTester tester, String tab, String name) async {
    await tapTooltip(tester, tab);
    await shot(tester, name);
  }

  Future<void> journey(WidgetTester tester) async {
    await signInDoctor(tester,
        onSignIn: () => shot(tester, '01_sign_in'),
        onTour: () => shot(tester, '02_onboarding'));
    await shot(tester, '03_home_light');
    await openTab(tester, 'Appointments', '04_appointments_light');
    await openTab(tester, 'History', '05_history_light');
    await openTab(tester, 'More', '06_more_light');

    // Dark, chosen in the app.
    await tapKey(tester, 'appearance-dark');
    await shot(tester, '07_more_dark');
    await openTab(tester, 'Home', '08_home_dark');
    await openTab(tester, 'Appointments', '09_appointments_dark');
    await openTab(tester, 'History', '10_history_dark');

    // Back to following the phone; the choice survives the switch.
    await tapTooltip(tester, 'More');
    await tapKey(tester, 'appearance-auto');
    await shot(tester, '11_more_auto');
    expect(find.byTooltip('More'), findsWidgets);
  }

  testWidgets('doctor: sign in, every tab, dark mode on and back',
      (tester) async {
    try {
      await journey(tester);
    } catch (_) {
      // Leave evidence of where it stopped.
      dumpScreen();
      await shot(tester, 'zz_failure');
      rethrow;
    }
  });
}
