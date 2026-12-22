// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// The log-in card in English and in Kiswahili, switched with the EN | SW
// pill in its top corner (premium option L1). Signed out only: no account
// is created and nothing is sent to the server.
// See integration_test/README.md for how to run it.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';
import 'support/patient_flows.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> shot(WidgetTester tester, String name) async {
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    await binding.takeScreenshot(name);
  }

  testWidgets('log-in card: EN | SW pill switches the card', (tester) async {
    await startSignedOut(tester);
    await binding.convertFlutterSurfaceToImage();
    await shot(tester, 'l1_log_in_english');
    await tapKey(tester, 'onboarding-language-sw');
    await pumpUntil(tester, find.text('Karibu tena'),
        timeout: const Duration(seconds: 10));
    await shot(tester, 'l1_log_in_swahili');
    await tapKey(tester, 'onboarding-language-en');
    await pumpUntil(tester, find.text('Welcome back'));
  });
}
