// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Step 1, the profile picture, left for later (product owner, 2027-01-02).
Future<void> skipPhoto(WidgetTester tester) async {
  final skip = find.text('Skip, do it later');
  // On a tiny phone the page is only built as it is scrolled.
  for (var i = 0;
      i < 8 &&
          skip.evaluate().isEmpty &&
          find
              .textContaining(RegExp('Step [23] of 3'), skipOffstage: false)
              .evaluate()
              .isEmpty;
      i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -150));
    await tester.pumpAndSettle();
  }
  if (skip.evaluate().isEmpty) return;
  await tester.ensureVisible(skip);
  await tester.pumpAndSettle();
  await tester.tap(skip);
  await tester.pumpAndSettle();
}
