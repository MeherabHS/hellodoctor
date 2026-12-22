// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Home's "Your next step" card in each of its cases, and the offline banner,
// on the design preview's invented sample data (no server, no sign-in).
// Screenshots for review; the behaviour itself is covered by widget tests.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/dev/design_preview_main.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  var surfaceReady = false;

  Future<void> show(WidgetTester tester, PreviewHome home,
      {String language = 'en'}) async {
    await tester.pumpWidget(KeyedSubtree(
        key: ValueKey('$home-$language'),
        child: await designPreviewApp(home: home, language: language)));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    if (!surfaceReady) {
      await binding.convertFlutterSurfaceToImage();
      surfaceReady = true;
    }
    await tester.pump();
    final suffix = language == 'en' ? '' : '_$language';
    await binding.takeScreenshot('home_${home.name}$suffix');
  }

  testWidgets('Home: next-step card cases and offline', (tester) async {
    for (final home in PreviewHome.values) {
      await show(tester, home);
    }
    await show(tester, PreviewHome.reminder, language: 'sw');
    await show(tester, PreviewHome.firstVisit, language: 'sw');
    await show(tester, PreviewHome.offline, language: 'sw');
  });
}
