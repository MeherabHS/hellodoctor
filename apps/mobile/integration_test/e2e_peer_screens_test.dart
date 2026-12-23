// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// The Peer Navigator screens of the Care app, captured on the design
// preview's invented sample content (no server, no sign-in). Run with
// --dart-define=PREVIEW_ROLE=PEER (and PREVIEW_THEME=dark for dark). Each
// screen is separate: a failure is recorded and the run carries on.
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/dev/design_preview_main.dart' as preview;
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';

const _theme = String.fromEnvironment('PREVIEW_THEME', defaultValue: 'light');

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
    await binding.takeScreenshot('${name}_$_theme');
  }

  Future<void> tab(WidgetTester tester, String label) async {
    await pumpUntil(tester, find.byTooltip(label));
    await tester.tap(find.byTooltip(label).first, warnIfMissed: false);
    await settle(tester, 6);
  }

  Future<bool> maybeTap(WidgetTester tester, Finder finder) async {
    try {
      await pumpUntil(tester, finder, timeout: const Duration(seconds: 6));
    } on TestFailure {
      return false;
    }
    await tester.ensureVisible(finder.first);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(finder.first, warnIfMissed: false);
    await settle(tester, 6);
    return true;
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester, 6);
  }

  Future<void> area(
      WidgetTester tester, String name, Future<void> Function() body) async {
    try {
      await body();
    } catch (e) {
      failures.add('$name: $e');
      dumpScreen();
      await shot(tester, 'zz_$name');
    }
    for (var i = 0; i < 6 && find.byTooltip('Home').evaluate().isEmpty; i++) {
      await back(tester);
    }
  }

  testWidgets('peer navigator: every screen', (tester) async {
    await preview.main();
    await pumpUntil(tester, find.byTooltip('Home'),
        timeout: const Duration(seconds: 40));
    await shot(tester, 'peer_01_home');

    await area(tester, 'requests', () async {
      await tab(tester, 'Requests');
      await shot(tester, 'peer_02_requests');
      if (await maybeTap(tester, find.text('Amina M.'))) {
        await shot(tester, 'peer_03_request_detail');
      }
    });

    await area(tester, 'schedule', () async {
      await tab(tester, 'Schedule');
      await shot(tester, 'peer_04_schedule');
    });

    await area(tester, 'chats', () async {
      await tab(tester, 'Chats');
      await shot(tester, 'peer_05_chats');
      for (final name in ['Peter K.', 'Amina M.', 'Neema K.', 'Daniel O.']) {
        if (await maybeTap(tester, find.text(name))) {
          await shot(tester, 'peer_06_chat');
          break;
        }
      }
    });

    await area(tester, 'profile', () async {
      await tab(tester, 'Profile');
      await shot(tester, 'peer_07_profile');
    });

    await area(tester, 'notifications', () async {
      await tab(tester, 'Home');
      if (await maybeTap(tester, find.byTooltip('Notifications'))) {
        await shot(tester, 'peer_08_notifications');
      }
    });

    if (failures.isNotEmpty) {
      fail('Areas that did not finish:\n${failures.join('\n')}');
    }
  });
}
