import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/widgets/hold_to_confirm.dart';

/// Holds the "hold to confirm" button until it has filled, then lets go.
/// [open] waits for its sheet or dialog first.
Future<void> holdToConfirm(WidgetTester tester, {bool open = true}) async {
  if (open) {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
  final finger =
      await tester.startGesture(tester.getCenter(find.byType(HoldToConfirm)));
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump(HoldToConfirm.hold + const Duration(milliseconds: 100));
  await finger.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}
