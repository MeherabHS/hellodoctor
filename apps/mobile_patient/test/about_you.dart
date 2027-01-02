// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Sign-up step 2 sets neither beforehand (product owner, 2027-01-02).
Future<void> chooseGenderAndCounty(WidgetTester tester,
    {String gender = 'FEMALE', String county = 'Nairobi'}) async {
  for (final key in ['gender-$gender', 'county-$county']) {
    final option = find.byKey(ValueKey(key));
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pump();
  }
}
