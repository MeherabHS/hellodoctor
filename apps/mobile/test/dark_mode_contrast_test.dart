// Bug audit Care L4 (2026-12-22): in dark mode the "read" double tick on
// the doctor's green message bubble was dark green on green (1.8:1). It must
// stand out (at least 3:1, the minimum for icons) in both themes.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/theme/care_colors.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/features/doctor/clinical_message_bubble.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  for (final (name, theme) in [
    ('light', DoctorTokens.theme()),
    ('dark', DoctorTokens.darkTheme()),
  ]) {
    testWidgets('the read tick stands out on the green bubble ($name)',
        (tester) async {
      late Color bubble;
      await tester.pumpWidget(MaterialApp(
          theme: theme,
          home: Builder(builder: (context) {
            bubble = context.care.primary;
            return const Scaffold(
                body: ReceiptTick(receipt: MessageReceipt.read));
          })));
      final tick = tester.widget<Icon>(find.byIcon(Icons.done_all_rounded));
      expect(_contrast(tick.color!, bubble), greaterThanOrEqualTo(3));
    });
  }
}
