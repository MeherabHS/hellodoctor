// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Bug audit Care H4: a Peer Navigator signed in on a phone gets new
// notifications as phone notifications. This side signs the throwaway peer
// in (E2E_PEER_EMAIL / E2E_PEER_PASSWORD) and stays on Home; the host script
// adds notifications on the throwaway server and reads the phone's
// notification shade, with the app in front and then in the background.
// See integration_test/README.md for how to run it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';

const _email = String.fromEnvironment('E2E_PEER_EMAIL');
const _password = String.fromEnvironment('E2E_PEER_PASSWORD');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('peer: signed in and waiting for notifications', (tester) async {
    if (_email.isEmpty || _password.isEmpty) {
      throw TestFailure('Set E2E_PEER_EMAIL and E2E_PEER_PASSWORD.');
    }
    await tester.pumpWidget(const HelloDoctorApp());
    // Signed in from an earlier run: the session is reused, so the server's
    // sign-in limit is not spent on every run.
    await pumpUntilAny(tester, [find.text('Sign In'), find.byTooltip('Home')],
        timeout: const Duration(seconds: 60));
    if (find.byTooltip('Home').evaluate().isEmpty) {
      await tapText(tester, 'Sign In');
      await enterField(tester, 'Email address', _email);
      await enterField(tester, 'Password', _password);
      await tapText(tester, 'Sign In');
    }
    // The first-run tour may show; its Skip can be under the closing
    // keyboard for a moment, so keep trying until Home shows.
    final homeBy = DateTime.now().add(const Duration(seconds: 120));
    final skip = find.byKey(const ValueKey('peer-onboarding-skip'));
    while (find.byTooltip('Home').evaluate().isEmpty) {
      if (DateTime.now().isAfter(homeBy)) {
        dumpScreen();
        throw TestFailure('The peer Home never showed');
      }
      if (skip.evaluate().isNotEmpty) {
        await tester.tap(skip.first, warnIfMissed: false);
      }
      await tester.pump(const Duration(milliseconds: 800));
    }
    // ignore: avoid_print
    print('E2E_PEER_READY');
    // Stay signed in while the host adds notifications and reads the shade.
    final end = DateTime.now().add(const Duration(minutes: 5));
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(seconds: 1));
    }
  });
}
