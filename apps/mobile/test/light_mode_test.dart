// Weak phones (2026-12-24): no decorative motion, the same screens otherwise.
// The one live blur is the bottom bar's frost (product owner, 2026-12-26); weak
// phones do not draw it. Any failure to ask the phone keeps the full look.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/device/light_mode.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/glass.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';
import 'package:hellodoctor_mobile/core/widgets/nav_icons.dart';
import 'package:hellodoctor_mobile/core/widgets/pill_bottom_nav.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    LightMode.on = false;
    messenger.setMockMethodCallHandler(LightMode.channel, null);
  });

  for (final (answer, expected) in [(true, true), (false, false)]) {
    test('the phone reports low memory: $answer', () async {
      messenger.setMockMethodCallHandler(LightMode.channel, (call) async {
        expect(call.method, 'lowMemory');
        return answer;
      });
      await LightMode.detect();
      expect(LightMode.on, expected);
    });
  }

  test('an error or a missing answer keeps the full look', () async {
    LightMode.on = true;
    messenger.setMockMethodCallHandler(LightMode.channel,
        (_) async => throw PlatformException(code: 'UNAVAILABLE'));
    await LightMode.detect();
    expect(LightMode.on, isFalse);
    messenger.setMockMethodCallHandler(LightMode.channel, null);
    await LightMode.detect();
    expect(LightMode.on, isFalse);
  });

  Widget screen() => MaterialApp(
      theme: DoctorTokens.doctorTheme(),
      home: Scaffold(
          body: const Column(children: [
            Appear(
                index: 4, child: GlassCard(hero: true, child: Text('Hello'))),
          ]),
          bottomNavigationBar: PillBottomNav(
              items: const [
                PillNavItem(NavIcon.home, 'Home'),
                PillNavItem(NavIcon.more, 'More'),
              ],
              selected: 0,
              onSelected: (_) {},
              activeColor: Colors.green,
              activeFill: Colors.white,
              inactiveColor: Colors.grey)));

  testWidgets('a weak phone gets the same screen, still', (tester) async {
    LightMode.on = true;
    await tester.pumpWidget(screen());
    expect(find.text('Hello'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('other phones keep the entrance; only the bar has a live blur',
      (tester) async {
    await tester.pumpWidget(screen());
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(PillBottomNav),
            matching: find.byType(BackdropFilter)),
        findsOneWidget);
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
  });
}
