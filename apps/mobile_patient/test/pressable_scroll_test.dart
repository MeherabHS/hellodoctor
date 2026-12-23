// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/glass.dart';

void main() {
  // Cards used to stay pressed in for a whole scroll (2026-12-24).
  testWidgets('a card springs back once the finger scrolls', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ListView(
          children: const [
            Pressable(
              child: ColoredBox(
                color: Colors.white,
                child: SizedBox(height: 100),
              ),
            ),
            SizedBox(height: 2000),
          ],
        ),
      ),
    );
    final card = find.byType(AnimatedScale);
    double scale() => tester.widget<AnimatedScale>(card).scale;

    final finger = await tester.startGesture(tester.getCenter(card));
    await tester.pump();
    expect(scale(), .97);
    await finger.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(scale(), 1);
    await finger.up();
    await tester.pumpAndSettle();
  });
}
