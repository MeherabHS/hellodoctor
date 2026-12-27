// The two-screen Doctor and Peer Navigator sign-up (product owner,
// 2026-12-23) on a real phone, for a visual check: the host captures the
// screen at each "SHOT <name>" line. No account is created.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';

Future<void> _shot(WidgetTester tester, String name) async {
  await hideKeyboard(tester);
  await tester.pump(const Duration(milliseconds: 800));
  // ignore: avoid_print
  print('SHOT $name');
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

/// [enterField], tried again when the keyboard rebuilt the field under it.
Future<void> _enter(WidgetTester tester, String label, String value) async {
  for (var attempt = 1;; attempt++) {
    try {
      await hideKeyboard(tester);
      await enterField(tester, label, value);
      return;
    } on StateError {
      if (attempt == 3) rethrow;
      await tester.pump(const Duration(milliseconds: 500));
    }
  }
}

/// Chooses the 15th of this month, 2001, from the calendar.
Future<void> _chooseBirthDate(WidgetTester tester) async {
  await tapIcon(tester, Icons.calendar_today_outlined);
  await pumpUntil(tester, find.byType(YearPicker));
  final years = find.descendant(
      of: find.byType(YearPicker), matching: find.byType(Scrollable));
  await tester.scrollUntilVisible(find.text('2001'), -120, scrollable: years);
  await tapText(tester, '2001');
  await pumpUntil(tester, find.text('15'));
  await tapText(tester, '15');
  await tapText(tester, 'OK');
  await pumpUntil(tester, find.textContaining(' 2001'));
}

Future<void> _scrollDown(WidgetTester tester) async {
  await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
  await tester.pump(const Duration(milliseconds: 800));
}

Future<void> _settle(WidgetTester tester, Duration duration) async {
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('two-screen sign-up', (tester) async {
    await tester.pumpWidget(const HelloDoctorApp());
    await pumpUntil(tester, find.byKey(const ValueKey('join-doctor')),
        timeout: const Duration(seconds: 60));

    await tapKey(tester, 'join-doctor');
    await pumpUntil(tester, find.text('Step 1 of 2'));
    await _enter(tester, 'Full Name', 'Dr Jane Doe');
    await _enter(tester, 'Email Address', 'jane.doe@example.test');
    await _enter(tester, 'Phone Number', '0712345678');
    await _chooseBirthDate(tester);
    await _enter(tester, 'Password', 'Abcdefg1!');
    await _enter(tester, 'Confirm Password', 'Abcdefg1!');
    await _shot(tester, 'doctor_step1');
    await tapText(tester, 'Continue');
    await pumpUntil(tester, find.text('Step 2 of 2'));
    await _settle(tester, const Duration(seconds: 4));
    await _shot(tester, 'doctor_step2_top');
    await _scrollDown(tester);
    await _shot(tester, 'doctor_step2_bottom');
    // The header (with Back) scrolls with the form.
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 2400));
    await tester.pump(const Duration(milliseconds: 800));
    await tapTooltip(tester, 'Back');
    await pumpUntil(tester, find.text('Step 1 of 2'));
    await _shot(tester, 'doctor_back_on_step1');
    await tapTooltip(tester, 'Back');

    await pumpUntil(tester, find.byKey(const ValueKey('join-peer')));
    await tapKey(tester, 'join-peer');
    await pumpUntil(tester, find.text('Step 1 of 2'));
    await _shot(tester, 'peer_step1');
    await _enter(tester, 'Full name', 'Neema Kamau');
    await _enter(tester, 'Email address', 'neema@example.test');
    await _enter(tester, 'Phone number', '0712345679');
    await _chooseBirthDate(tester);
    await _enter(tester, 'Password', 'Abcdefg1!');
    await _enter(tester, 'Confirm password', 'Abcdefg1!');
    await tapText(tester, 'Continue');
    await pumpUntil(tester, find.text('Step 2 of 2'));
    await _settle(tester, const Duration(seconds: 4));
    await _shot(tester, 'peer_step2_top');
    await _scrollDown(tester);
    await _shot(tester, 'peer_step2_bottom');
  });
}
