import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/afya_module_widgets.dart';

// F1 (bug audit 2026-12-22): module lists scroll under the glass bottom bar,
// and their fixed bottom padding left the last controls hidden under it.
void main() {
  Future<Rect> lastItemAt(WidgetTester tester, {required bool clear}) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            extendBody: true,
            body: Builder(
                builder: (context) => ListView(
                        padding: clear
                            ? clearBottomBar(context,
                                const EdgeInsets.fromLTRB(20, 6, 20, 24))
                            : const EdgeInsets.fromLTRB(20, 6, 20, 24),
                        children: [
                          for (var i = 0; i < 30; i++)
                            SizedBox(height: 60, child: Text('row $i')),
                          const SizedBox(
                              height: 48, child: Text('Request support')),
                        ])),
            bottomNavigationBar: const SizedBox(height: 90))));
    await tester.drag(find.byType(ListView), const Offset(0, -5000));
    await tester.pumpAndSettle();
    return tester.getRect(find.text('Request support'));
  }

  testWidgets('the last control ends above the bar', (tester) async {
    final rect = await lastItemAt(tester, clear: true);
    expect(rect.bottom, lessThanOrEqualTo(700 - 90));
  });

  testWidgets('without the clearance it sits under the bar (the old bug)',
      (tester) async {
    final rect = await lastItemAt(tester, clear: false);
    expect(rect.bottom, greaterThan(700 - 90));
  });
}
