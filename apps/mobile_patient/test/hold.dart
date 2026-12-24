import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/hold_to_confirm.dart';

/// Holds the only hold button on screen for exactly its own time, then lets
/// go.
Future<void> holdToConfirm(WidgetTester tester) async {
  final area = find.byType(HoldArea);
  await holdFor(tester, tester.widget<HoldArea>(area).time.duration);
  await tester.pumpAndSettle();
}

Future<void> holdFor(WidgetTester tester, Duration time) async {
  final finger =
      await tester.startGesture(tester.getCenter(find.byType(HoldArea)));
  await tester.pump(); // the first frame starts the clock
  await tester.pump(time);
  // The clock ends on the frame after its full time.
  await tester.pump(const Duration(milliseconds: 16));
  await finger.up();
  await tester.pump();
}

/// The phone's own "remove animations" setting, as Flutter reads it.
void removeAnimations(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}
