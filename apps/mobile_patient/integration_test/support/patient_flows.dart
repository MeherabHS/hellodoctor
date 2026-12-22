// Patient steps shared by the on-device journeys.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/app.dart';

import 'e2e.dart';

const e2ePassword = 'E2e!Passw0rd';

String e2eEmail(String run) => 'e2e.patient.$run@example.test';
String e2eName(String run) => 'E2E Patient $run';

Finder get _legalBoxes => find.byWidgetPredicate((w) =>
    w is Checkbox &&
    '${(w.key as ValueKey?)?.value}'.startsWith('patient-legal-'));

/// Starts the app (the widget itself, not main(): main() installs the
/// production crash net, which would hide failures from the test framework)
/// and waits for sign-in.
Future<void> startSignedOut(WidgetTester tester) async {
  await tester.pumpWidget(const HelloDoctorPatientApp());
  await pumpUntil(tester, find.text('Welcome back'),
      timeout: const Duration(seconds: 60));
}

/// Registers a new patient, verifies the email code, skips the first-run
/// tour and waits for Home. Returns when the code was sent (the server sends
/// one code per email per minute).
///
/// The hooks run at each screen (for screenshots): [onCode] gets the code
/// before it is typed, [onVerified] runs right after it is.
Future<DateTime> registerPatient(WidgetTester tester, String run,
    {Future<void> Function()? onForm,
    Future<void> Function()? onAccount,
    Future<void> Function(String code)? onCode,
    Future<void> Function()? onVerified,
    Future<void> Function()? onTour}) async {
  await tapText(tester, 'Create an account');
  // Step 1: about you.
  await pumpUntil(tester, find.text('Tell us about you'));
  await onForm?.call();
  await enterField(tester, 'Full name', e2eName(run));
  await tapText(tester, 'YYYY-MM-DD');
  await tapText(tester, 'OK');
  await tapKey(tester, 'gender-FEMALE');
  await enterField(tester, 'Address', 'Kenyatta Avenue, Nairobi');
  await tapKey(tester, 'register-continue');
  // Step 2: the account.
  await pumpUntil(tester, find.text('Almost there!'));
  await enterField(tester, 'Phone number', '0712$run');
  await enterField(tester, 'Email address', e2eEmail(run));
  await enterField(tester, 'Create password', e2ePassword);
  await enterField(tester, 'Confirm password', e2ePassword);
  await pumpUntil(tester, _legalBoxes);
  for (final box in _legalBoxes.evaluate().toList()) {
    await tapKey(tester, (box.widget.key as ValueKey).value as String);
  }
  await onAccount?.call();
  await tapText(tester, 'Create account');

  final code = await developmentCode(tester);
  final sentAt = DateTime.now();
  await onCode?.call(code);
  await enterCode(tester, code);
  await onVerified?.call();

  await pumpUntil(tester, find.byKey(const ValueKey('onboarding-skip')),
      timeout: const Duration(seconds: 45));
  await onTour?.call();
  await tapKey(tester, 'onboarding-skip');
  await pumpUntil(tester, find.byTooltip('Home'),
      timeout: const Duration(seconds: 45));
  return sentAt;
}

/// Types the code into the six boxes; the sixth digit sends it by itself.
Future<void> enterCode(WidgetTester tester, String code) async {
  final input = find.byKey(const ValueKey('otp-input'));
  await pumpUntil(tester, input);
  await tester.enterText(input, code);
  await tester.pump(const Duration(milliseconds: 300));
}
