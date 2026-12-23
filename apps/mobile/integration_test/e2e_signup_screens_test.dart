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
    await pumpUntil(tester, find.text('Register as Doctor'),
        timeout: const Duration(seconds: 60));

    await tapText(tester, 'Register as Doctor');
    await pumpUntil(tester, find.text('Step 1 of 2'));
    await enterField(tester, 'Full Name', 'Dr Jane Doe');
    await enterField(tester, 'Email Address', 'jane.doe@example.test');
    await enterField(tester, 'Phone Number', '0712345678');
    await enterField(tester, 'Password', 'Abcdefg1!');
    await enterField(tester, 'Confirm Password', 'Abcdefg1!');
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

    await pumpUntil(tester, find.text('Register as Peer Navigator'));
    await tapText(tester, 'Register as Peer Navigator');
    await pumpUntil(tester, find.text('Step 1 of 2'));
    await _shot(tester, 'peer_step1');
    await enterField(tester, 'Full name', 'Neema Kamau');
    await enterField(tester, 'Email address', 'neema@example.test');
    await enterField(tester, 'Phone number', '0712345679');
    await enterField(tester, 'Password', 'Abcdefg1!');
    await enterField(tester, 'Confirm password', 'Abcdefg1!');
    await tapText(tester, 'Continue');
    await pumpUntil(tester, find.text('Step 2 of 2'));
    await _settle(tester, const Duration(seconds: 4));
    await _shot(tester, 'peer_step2_top');
    await _scrollDown(tester);
    await _shot(tester, 'peer_step2_bottom');
  });
}
