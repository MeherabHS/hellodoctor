// End-to-end, on the emulator, against the throwaway server (deploy/e2e):
// a new patient signs up and every tab and Services module opens and comes
// back. Saves a screenshot of each screen when run with `flutter drive`
// (test_driver/integration_test.dart), for design review.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';
import 'support/patient_flows.dart';

/// Services modules, as the Services list names them.
const _modules = [
  ('Book Consultation', '20_book_consultation'),
  ('HIV Prevention & Sexual Health Education', '21_hiv_prevention'),
  ('Videos & Quizzes', '22_videos_quizzes'),
  ('Health Records', '23_health_records'),
  ('Reminders', '24_reminders'),
  ('Facilities & Services', '25_facilities'),
  ('Peer Navigator Support', '26_peer_navigator'),
  ('HIV Support Chat', '27_support_chat'),
];

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  var surfaceReady = false;

  Future<void> shot(WidgetTester tester, String name) async {
    // Let the screen load and settle first (real network).
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    if (!surfaceReady) {
      await binding.convertFlutterSurfaceToImage();
      surfaceReady = true;
    }
    await tester.pump();
    await binding.takeScreenshot(name);
  }

  /// A screenshot right now, for a moment that does not wait (an
  /// animation in progress).
  Future<void> quickShot(WidgetTester tester, String name) async {
    await tester.pump();
    await binding.takeScreenshot(name);
  }

  Future<void> journey(WidgetTester tester) async {
    final run = e2eRunId();
    await startSignedOut(tester);
    await shot(tester, '01_log_in');
    final input = find.byKey(const ValueKey('otp-input'));
    await registerPatient(tester, run,
        onForm: () => shot(tester, '02_sign_up'),
        onAccount: () => shot(tester, '02b_sign_up_account'),
        onCode: (code) async {
          await shot(tester, '04_code');
          // A wrong code first: caught while red, then cleared.
          await tester.enterText(input, code == '000000' ? '111111' : '000000');
          await pumpUntil(
              tester, find.text("That code didn't match. Try again."),
              timeout: const Duration(seconds: 20));
          await tester.pump(const Duration(milliseconds: 150));
          await quickShot(tester, '05_code_wrong');
          final end = DateTime.now().add(const Duration(seconds: 10));
          while (tester.widget<TextField>(input).controller!.text.isNotEmpty &&
              DateTime.now().isBefore(end)) {
            await tester.pump(const Duration(milliseconds: 200));
          }
          // Two digits in: the water rising.
          await tester.enterText(input, code.substring(0, 2));
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 120));
          }
          await quickShot(tester, '06_code_typing');
        },
        // The green moment lasts about a second before Home opens.
        onVerified: () async {
          await pumpUntil(
              tester, find.text('Email verified. Welcome to AfyaMkononi!'),
              timeout: const Duration(seconds: 20));
          await tester.pump(const Duration(milliseconds: 250));
          await quickShot(tester, '07_code_right');
        },
        onTour: () => shot(tester, '03_tour'));
    await shot(tester, '10_home');
    await tapTooltip(tester, 'Services');
    await shot(tester, '11_services');
    await tapTooltip(tester, 'Messages');
    await shot(tester, '12_messages');
    await tapTooltip(tester, 'Profile');
    await shot(tester, '13_profile');

    // Every Services module opens, and the phone's back returns. The
    // Services list is the only screen with this line under its title.
    final servicesList = find.text('All AfyaMkononi services in one place');
    await tapTooltip(tester, 'Services');
    for (final (title, name) in _modules) {
      await pumpUntil(tester, servicesList);
      await tapText(tester, title);
      await pumpUntilGone(tester, servicesList,
          timeout: const Duration(seconds: 20));
      await shot(tester, name);
      await tester.binding.handlePopRoute();
    }
    await pumpUntil(tester, servicesList);
  }

  testWidgets('patient: sign up, every tab and Services module',
      (tester) async {
    try {
      await journey(tester);
    } catch (_) {
      dumpScreen();
      await shot(tester, 'zz_failure');
      rethrow;
    }
  });
}
