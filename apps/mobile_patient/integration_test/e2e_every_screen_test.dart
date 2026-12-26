// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// A screenshot of every Patient screen against the throwaway test server:
// signed out (log in, forgot password, sign-up, code, tour), then every tab,
// every Services module and the screens inside them, and every Profile
// sheet. Each area is separate: a failure is recorded (zz_ shot plus the
// words on screen) and the run carries on from the bottom bar.
// See integration_test/README.md for how to run it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';
import 'support/patient_flows.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  var surfaceReady = false;
  final failures = <String>[];

  Future<void> settle(WidgetTester tester, [int steps = 14]) async {
    for (var i = 0; i < steps; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  Future<void> shot(WidgetTester tester, String name) async {
    await settle(tester);
    if (!surfaceReady) {
      await binding.convertFlutterSurfaceToImage();
      surfaceReady = true;
    }
    await tester.pump();
    await binding.takeScreenshot(name);
  }

  Future<void> back(WidgetTester tester) async {
    await hideKeyboard(tester);
    await tester.binding.handlePopRoute();
    await settle(tester, 6);
  }

  bool atShell() =>
      find.byTooltip('Home').evaluate().isNotEmpty &&
      find.byType(BottomSheet).evaluate().isEmpty &&
      find.byType(Dialog).evaluate().isEmpty;

  Future<void> toShell(WidgetTester tester) async {
    for (var i = 0; i < 8 && !atShell(); i++) {
      await back(tester);
    }
  }

  /// One area of the app; a failure is recorded and the run goes on.
  Future<void> area(
      WidgetTester tester, String name, Future<void> Function() body) async {
    try {
      await body();
    } catch (e) {
      failures.add('$name: $e');
      dumpScreen();
      await shot(tester, 'zz_$name');
    }
    await toShell(tester);
  }

  /// Taps [text] if it shows up; false (and nothing tapped) otherwise.
  Future<bool> maybeTap(WidgetTester tester, Finder finder) async {
    try {
      await findOrScroll(tester, finder);
    } on TestFailure {
      return false;
    } on StateError {
      return false;
    }
    await tester.ensureVisible(finder.first);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(finder.first, warnIfMissed: false);
    await settle(tester, 4);
    return true;
  }

  final servicesList = find.text('All AfyaMkononi services in one place');

  Future<void> openModule(WidgetTester tester, String title) async {
    await tapTooltip(tester, 'Services');
    await pumpUntil(tester, servicesList);
    await tapText(tester, title);
    await pumpUntilGone(tester, servicesList,
        timeout: const Duration(seconds: 20));
  }

  Future<void> journey(WidgetTester tester) async {
    final run = e2eRunId();
    await startSignedOut(tester);
    await shot(tester, '001_log_in');

    // Signed out: forgot password, and the log-in card in Swahili.
    await area(tester, 'signed_out', () async {
      await tapText(tester, 'Forgot password?');
      await pumpUntil(tester, find.text('Forgot your password?'));
      await shot(tester, '002_forgot_password');
      await back(tester);
      await pumpUntil(tester, find.text('Welcome back'));
      await tapKey(tester, 'onboarding-language-sw');
      await settle(tester);
      await shot(tester, '003_log_in_swahili');
      await tapKey(tester, 'onboarding-language-en');
      await pumpUntil(tester, find.text('Welcome back'));
    });

    final input = find.byKey(const ValueKey('otp-input'));
    await registerPatient(tester, run,
        onForm: () => shot(tester, '004_sign_up_about_you'),
        onAccount: () => shot(tester, '005_sign_up_account'),
        onCode: (code) async {
          await shot(tester, '006_code');
          await tester.enterText(input, code == '000000' ? '111111' : '000000');
          await pumpUntil(
              tester, find.text("That code didn't match. Try again."),
              timeout: const Duration(seconds: 20));
          await tester.pump(const Duration(milliseconds: 150));
          await binding.takeScreenshot('007_code_wrong');
          final end = DateTime.now().add(const Duration(seconds: 10));
          while (tester.widget<TextField>(input).controller!.text.isNotEmpty &&
              DateTime.now().isBefore(end)) {
            await tester.pump(const Duration(milliseconds: 200));
          }
        },
        onVerified: () async {
          await pumpUntil(
              tester, find.text('Email verified. Welcome to AfyaMkononi!'),
              timeout: const Duration(seconds: 20));
          await tester.pump(const Duration(milliseconds: 250));
          await binding.takeScreenshot('008_code_right');
        },
        onTour: () => shot(tester, '009_tour'));

    await shot(tester, '010_home');

    await area(tester, 'notifications', () async {
      await tapTooltip(tester, 'Notifications');
      await pumpUntil(tester, find.text('Notifications'));
      await shot(tester, '011_notifications');
    });

    await area(tester, 'tabs', () async {
      await tapTooltip(tester, 'Services');
      await pumpUntil(tester, servicesList);
      await shot(tester, '020_services');
      await findOrScroll(tester, find.text('More'));
      await shot(tester, '021_services_end');
      await tapTooltip(tester, 'Messages');
      await shot(tester, '030_messages_active');
      await maybeTap(tester, find.text('Past'));
      await shot(tester, '031_messages_past');
    });

    // Care
    await area(tester, 'book', () async {
      await openModule(tester, 'Book Consultation');
      await shot(tester, '100_book_consultation');
      await tapText(tester, 'Book a Video Consultation');
      await shot(tester, '101_find_doctor_video');
      if (await maybeTap(tester, find.textContaining('Sabrina'))) {
        await shot(tester, '102_doctor_profile');
        if (await maybeTap(tester, find.text('Book video'))) {
          await shot(tester, '103_book_video_slots');
          await back(tester);
        }
        await back(tester);
      }
      await back(tester);
      await tapText(tester, 'Book a Chat Consultation');
      await shot(tester, '104_find_doctor_chat');
      await back(tester);
      await tapText(tester, 'My consultations');
      await shot(tester, '105_my_consultations');
    });

    await area(tester, 'reminders', () async {
      await openModule(tester, 'Reminders');
      await shot(tester, '110_reminders_empty');
      await tapText(tester, 'Add reminder');
      await shot(tester, '111_create_reminder');
      await enterField(tester, 'Reminder title', 'Take PrEP');
      await tapText(tester, 'Save Reminder');
      await pumpUntil(tester, find.text('Reminder saved'),
          timeout: const Duration(seconds: 15));
      await tester.pump(const Duration(milliseconds: 500));
      await binding.takeScreenshot('112_reminder_saved');
    });

    await area(tester, 'records', () async {
      await openModule(tester, 'Health Records');
      await shot(tester, '120_health_records');
      for (final (label, name) in const [
        ('All Records', '121_all_records'),
        ('Prescriptions', '122_prescriptions'),
        ('Documents', '123_documents'),
      ]) {
        await tapText(tester, label);
        await shot(tester, name);
        await back(tester);
      }
    });

    await area(tester, 'facilities', () async {
      await openModule(tester, 'Facilities & Services');
      await shot(tester, '130_facilities');
    });

    // Learn
    await area(tester, 'education', () async {
      await openModule(tester, 'HIV Prevention & Sexual Health Education');
      await shot(tester, '200_hiv_prevention');
      await tapText(tester, 'HIV Basics');
      await shot(tester, '201_topic_articles');
      await back(tester);
      for (final (tab, name) in const [
        ('Videos', '202_videos'),
        ('Quizzes', '203_quizzes'),
        ('Audio', '204_audio'),
      ]) {
        if (await maybeTap(tester, find.text(tab))) await shot(tester, name);
      }
    });

    await area(tester, 'videos', () async {
      await openModule(tester, 'Videos & Quizzes');
      await shot(tester, '210_videos_quizzes');
    });

    // Support
    await area(tester, 'support_chat', () async {
      await openModule(tester, 'HIV Support Chat');
      await shot(tester, '300_support_chat');
      if (await maybeTap(tester, find.text('Ask a Question'))) {
        await shot(tester, '301_ask_question');
      }
    });

    await area(tester, 'peer', () async {
      await openModule(tester, 'Peer Navigator Support');
      await shot(tester, '310_peer_navigator');
      if (await maybeTap(tester, find.text('Start Chat'))) {
        await shot(tester, '311_choose_peer');
      }
    });

    await area(tester, 'more', () async {
      await openModule(tester, 'More');
      await shot(tester, '320_more');
      if (await maybeTap(tester, find.text('Help & Support'))) {
        await shot(tester, '321_help_support');
      }
    });

    await area(tester, 'profile', () async {
      await tapTooltip(tester, 'Profile');
      await shot(tester, '400_profile');
      await tapTooltip(tester, 'Edit Profile');
      await shot(tester, '401_edit_profile');
      await back(tester);
      await tapText(tester, 'Language');
      await shot(tester, '402_language');
      await back(tester);
      await tapText(tester, 'Notification settings');
      await shot(tester, '403_notification_settings');
      await back(tester);
      await tapText(tester, 'Privacy & Security');
      await shot(tester, '404_privacy_security');
      await findOrScroll(tester, find.text('Delete my account'));
      await shot(tester, '405_privacy_security_end');
      await tapText(tester, 'Delete my account');
      await shot(tester, '406_delete_account_request');
      await back(tester);
      await tapTooltip(tester, 'Profile');
      await tapText(tester, 'Add Dependent');
      await shot(tester, '407_add_dependent');
    });

    // Home again: the reminder made above is today's next step when it
    // rings later today.
    await area(tester, 'home_again', () async {
      await tapTooltip(tester, 'Home');
      await shot(tester, '500_home_after_reminder');
    });
  }

  testWidgets('patient: every screen', (tester) async {
    try {
      await journey(tester);
    } catch (_) {
      dumpScreen();
      await shot(tester, 'zz_failure');
      rethrow;
    }
    if (failures.isNotEmpty) {
      fail('Areas that did not finish:\n${failures.join('\n')}');
    }
  });
}
