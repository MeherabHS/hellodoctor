// Care steps shared by the on-device journeys.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/features/onboarding/account_onboarding_gate.dart';

import 'e2e.dart';

/// The seeded doctor on the throwaway server (services/backend/src/seed.rs).
const seededDoctorEmail = 'sabrina.akter@hellodoctor.health';
const seededDoctorPassword = 'Password123!';

/// Starts the app (the widget itself, not main(): main() installs the
/// production crash net, which would hide failures from the test framework),
/// signs the seeded doctor in, and passes the first-run tour if it shows.
/// [onTour] runs while the tour is on screen (for a screenshot).
Future<void> signInDoctor(WidgetTester tester,
    {Future<void> Function()? onSignIn,
    Future<void> Function()? onTour}) async {
  await tester.pumpWidget(const HelloDoctorApp());
  await tapText(tester, 'Sign In');
  await onSignIn?.call();
  await enterField(tester, 'Email address', seededDoctorEmail);
  await enterField(tester, 'Password', seededDoctorPassword);
  await tapText(tester, 'Sign In');

  // The tour opens over Home once the profile has loaded; the gate reports
  // when it has decided.
  await pumpUntil(tester, find.byTooltip('Home'),
      timeout: const Duration(seconds: 60));
  final end = DateTime.now().add(const Duration(seconds: 60));
  while (AccountOnboardingGate.showing.value == null) {
    if (DateTime.now().isAfter(end)) {
      throw TestFailure('The onboarding gate never decided');
    }
    await tester.pump(const Duration(milliseconds: 200));
  }
  if (AccountOnboardingGate.showing.value == true) {
    await pumpUntil(
        tester, find.byKey(const ValueKey('doctor-onboarding-finish')));
    await onTour?.call();
    await tapKey(tester, 'doctor-onboarding-finish');
  }
  await pumpUntil(tester, find.byTooltip('Home'),
      timeout: const Duration(seconds: 45));
}
