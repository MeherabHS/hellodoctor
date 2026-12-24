import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/theme/calm_scroll.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';

/// The stretch at the end of a list redrew the whole page through a special
/// effect and froze the first frame (measured 2026-12-24).
void main() {
  test('the app uses it', () {
    expect(File('lib/app.dart').readAsStringSync(),
        contains('scrollBehavior: const CalmScrollBehavior()'));
  });

  testWidgets(
      'a list stops at its end without the stretch; pull to refresh '
      'still works', (tester) async {
    var refreshed = 0;
    await tester.pumpWidget(MaterialApp(
        theme: PatientTokens.theme(),
        scrollBehavior: const CalmScrollBehavior(),
        home: Scaffold(
            body: RefreshIndicator(
                onRefresh: () async => refreshed++,
                child: ListView(children: [
                  for (var i = 0; i < 30; i++)
                    SizedBox(height: 60, child: Text('Row $i'))
                ])))));
    expect(find.byType(StretchingOverscrollIndicator), findsNothing);
    expect(find.byType(GlowingOverscrollIndicator), findsNothing);

    await tester.fling(find.byType(ListView), const Offset(0, 400), 1500);
    await tester.pumpAndSettle();
    expect(refreshed, 1);

    await tester.fling(find.byType(ListView), const Offset(0, -4000), 6000);
    await tester.pumpAndSettle();
    expect(find.text('Row 29').hitTestable(), findsOneWidget);
  });
}
