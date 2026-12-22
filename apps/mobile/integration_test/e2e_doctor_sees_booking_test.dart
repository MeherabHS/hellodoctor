// End-to-end, on the emulator, against the throwaway server (deploy/e2e):
// after the Patient booking journey, the doctor finds that patient's booking
// under Appointments. Run with the same --dart-define=E2E_RUN=<id>.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/care_flows.dart';
import 'support/e2e.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('doctor: the new booking is in Appointments', (tester) async {
    const run = String.fromEnvironment('E2E_RUN');
    expect(run, isNotEmpty, reason: 'Pass --dart-define=E2E_RUN=<id>');
    final patient = find.textContaining('E2E Patient $run');
    try {
      await signInDoctor(tester);
      await tapTooltip(tester, 'Appointments');
      await pumpUntilAny(tester, [find.textContaining('Today ('), patient]);
      if (patient.evaluate().isEmpty) {
        await tapText(tester, 'Upcoming');
      }
      await pumpUntil(tester, patient, timeout: const Duration(seconds: 45));
      dumpScreen();
    } catch (_) {
      dumpScreen();
      rethrow;
    }
  });
}
