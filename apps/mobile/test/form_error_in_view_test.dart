// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// A refused sign-up seemed to do nothing when the button stood at the edge of
// the screen: its message came up below it (2027-01-02).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/theme/care_colors.dart';
import 'package:hellodoctor_mobile/core/widgets/afya_auth_widgets.dart';

const _message = 'Use letters for the name, without numbers or signs.';

/// A form whose button starts [above] points from the top.
class _Form extends StatefulWidget {
  const _Form(this.above);
  final double above;
  @override
  State<_Form> createState() => _FormState();
}

class _FormState extends State<_Form> {
  bool _refused = false;
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
          child: Column(children: [
        SizedBox(height: widget.above),
        if (_refused) const AfyaFormError(_message),
        AfyaPrimaryButton(
            label: 'Continue',
            busy: false,
            onPressed: () => setState(() => _refused = true)),
        const SizedBox(height: 300),
      ]));
}

void main() {
  Future<double> refuse(WidgetTester tester, double above) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(extensions: const [CareColors.light]),
        home: Scaffold(body: _Form(above))));
    await tester.tap(find.byType(AfyaPrimaryButton));
    await tester.pump();
    await tester.pump();
    return tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
  }

  // The screen is 600 points tall.
  testWidgets('at the edge the page shows the message and the button',
      (tester) async {
    expect(await refuse(tester, 545), greaterThan(0));
    expect(tester.getBottomLeft(find.text(_message)).dy, lessThan(600));
    expect(tester.getBottomLeft(find.byType(AfyaPrimaryButton)).dy,
        lessThanOrEqualTo(600));
  });

  testWidgets('with room for both the page stays where it is', (tester) async {
    expect(await refuse(tester, 200), 0);
  });
}
