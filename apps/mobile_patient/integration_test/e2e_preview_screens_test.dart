// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Screens a brand-new test patient cannot reach, captured on the design
// preview's invented sample data (no server, no sign-in): a consultation in
// progress and its chat, past consultations, notifications with items and
// consultation history. Screenshots for review.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/dev/design_preview_main.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e.dart';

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

  Future<void> toShell(WidgetTester tester) async {
    for (var i = 0;
        i < 8 &&
            (find.byTooltip('Home').evaluate().isEmpty ||
                find.byType(BottomSheet).evaluate().isNotEmpty);
        i++) {
      await back(tester);
    }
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
    await toShell(tester);
  }

  testWidgets('patient: screens with sample data', (tester) async {
    await tester.pumpWidget(await designPreviewApp());
    await pumpUntil(tester, find.byTooltip('Home'));
    await shot(tester, '600_preview_home_consultation');

    await area(tester, 'in_progress', () async {
      await tapText(tester, 'Open Consultation');
      await shot(tester, '601_consultation_in_progress');
    });

    await area(tester, 'chat', () async {
      await tapTooltip(tester, 'Messages');
      await shot(tester, '610_messages_with_chat');
      await tapText(tester, 'Faith Achieng');
      await shot(tester, '611_chat_conversation');
    });

    await area(tester, 'past', () async {
      await tapTooltip(tester, 'Messages');
      await tapText(tester, 'Past');
      await shot(tester, '612_messages_past');
      await tapText(tester, 'Peter Kamau');
      await shot(tester, '613_past_consultation');
    });

    await area(tester, 'notifications', () async {
      // The bell is on Home only.
      await tapTooltip(tester, 'Home');
      await tapTooltip(tester, 'Notifications');
      await pumpUntil(tester, find.text('Notifications'));
      await shot(tester, '620_notifications_with_items');
    });

    await area(tester, 'history', () async {
      await tapTooltip(tester, 'Services');
      await tapText(tester, 'Book Consultation');
      await shot(tester, '630_book_with_upcoming');
      await tapText(tester, 'My consultations');
      await shot(tester, '631_consultation_history');
    });

    if (failures.isNotEmpty) {
      fail('Areas that did not finish:\n${failures.join('\n')}');
    }
  });
}
