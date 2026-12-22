// End-to-end, on the emulator, against the throwaway server (deploy/e2e):
// a new patient registers, verifies the email code, reaches Home, signs out,
// is refused with a wrong password, and signs back in.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';
import 'support/patient_flows.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('account: register, verify, sign out, wrong password, sign in',
      (tester) async {
    try {
      await _journey(tester);
    } catch (_) {
      dumpScreen();
      rethrow;
    }
  });
}

Future<void> _journey(WidgetTester tester) async {
  final run = e2eRunId();
  final email = e2eEmail(run);

  await startSignedOut(tester);
  await registerPatient(tester, run);

  // Sign out.
  await tapTooltip(tester, 'Profile');
  await tapIcon(tester, Icons.logout_rounded);
  await pumpUntil(tester, find.text('Welcome back'));

  // A wrong password is refused and keeps the patient signed out.
  await enterField(tester, 'Email address', email);
  await enterField(tester, 'Password', 'Wrong!Passw0rd');
  await tapText(tester, 'Log in');
  await pumpUntil(
      tester,
      find.textContaining(
          RegExp(r'incorrect|invalid|wrong', caseSensitive: false)));
  expect(find.textContaining('Development code:'), findsNothing);

  // The server sends one code per email per minute. Signing straight back
  // in (within the minute of the sign-up code) is refused: the app says why,
  // counts the wait down with Log in off, and keeps the patient on sign-in.
  await enterField(tester, 'Password', e2ePassword);
  await tapText(tester, 'Log in');
  final refused = find.textContaining('A code was sent less than a minute ago');
  await pumpUntilAny(
      tester, [refused, find.textContaining('Development code:')]);
  if (refused.evaluate().isNotEmpty) {
    expect(find.textContaining('Development code:'), findsNothing);
    // When the wait is over, Log in works again.
    await pumpUntil(tester, find.text('You can try again now.'),
        timeout: const Duration(seconds: 75));
    await tapText(tester, 'Log in');
  }

  // Signed back in, with no onboarding the second time.
  final again = await developmentCode(tester);
  await enterCode(tester, again);
  await pumpUntil(tester, find.byTooltip('Home'),
      timeout: const Duration(seconds: 45));
  expect(find.byKey(const ValueKey('onboarding-skip')), findsNothing);
}
