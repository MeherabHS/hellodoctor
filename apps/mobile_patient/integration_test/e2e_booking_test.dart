// End-to-end, on the emulator, against the throwaway server (deploy/e2e):
// a new patient books a video consultation in one of the seeded doctor's
// open slots (run e2e_doctor_slots_test in Care first) and sees its status.
// Run with --dart-define=E2E_RUN=<id> so the Care side can find the booking.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';
import 'support/patient_flows.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('booking: a new patient books a video slot', (tester) async {
    try {
      await _journey(tester);
    } catch (_) {
      dumpScreen();
      rethrow;
    }
  });
}

/// The open-time tiles on the booking page.
Finder get _slotTiles => find.descendant(
    of: find.byWidgetPredicate((w) => w.runtimeType.toString() == '_SlotGrid'),
    matching: find.byType(InkWell));

Future<void> _journey(WidgetTester tester) async {
  final run = e2eRunId();
  await startSignedOut(tester);
  await registerPatient(tester, run);

  // Services → Book Consultation → video → the directory.
  await tapTooltip(tester, 'Services');
  await tapText(tester, 'Book Consultation');
  await tapText(tester, 'Book a Video Consultation');
  await pumpUntil(tester, find.textContaining('Synthetic'),
      timeout: const Duration(seconds: 45));

  // The doctor's card: "Consult" asks video or chat; "Book video" books.
  await pumpUntilAny(tester, [find.text('Consult'), find.text('Book video')]);
  if (find.text('Consult').evaluate().isNotEmpty) {
    await tapText(tester, 'Consult');
  }
  await tapText(tester, 'Book video');

  // Pick the first open slot and confirm.
  await pumpUntil(tester, find.text('Available Slots'),
      timeout: const Duration(seconds: 45));
  await pumpUntil(tester, _slotTiles, timeout: const Duration(seconds: 45));
  await tester.tap(_slotTiles.first);
  await tester.pump(const Duration(milliseconds: 400));
  await tapText(tester, 'Confirm Booking →');

  // The status page for the new appointment, with the doctor named.
  await pumpUntilGone(tester, find.text('Confirm Booking →'),
      timeout: const Duration(seconds: 45));
  await pumpUntil(tester, find.textContaining('Synthetic'));
  final skipIntake =
      find.text('First consultation? Continue without existing reports');
  if (skipIntake.evaluate().isNotEmpty) {
    await tapText(
        tester, 'First consultation? Continue without existing reports');
  }
  dumpScreen();
}
