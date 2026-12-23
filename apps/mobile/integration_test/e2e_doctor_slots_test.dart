// End-to-end, on the emulator, against the throwaway server (deploy/e2e):
// the seeded doctor opens six 10-minute video slots from Availability &
// Schedule. The Patient booking journey books one of them.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/care_flows.dart';
import 'support/e2e.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('doctor: create six 10-minute slots', (tester) async {
    try {
      await signInDoctor(tester);
      await tapTooltip(tester, 'More');
      await tapText(tester, 'Availability & Schedule');
      await tapText(tester, 'Create 10-Min Slots');
      // The time picker starts an hour from now; accept it.
      await tapText(tester, 'OK');
      await pumpUntil(tester, find.text('Created 6 ten-minute slots.'),
          timeout: const Duration(seconds: 45));
    } catch (_) {
      dumpScreen();
      rethrow;
    }
  });
}
