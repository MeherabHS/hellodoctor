// Decisions that cannot be taken back are held, not tapped (product owner,
// 2026-12-24): the button fills and acts only when full.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/theme/care_colors.dart';
import 'package:hellodoctor_mobile/core/theme/care_glass.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/hold_to_confirm.dart';

import 'hold.dart';

Future<List<String>> _button(WidgetTester tester, {bool still = false}) async {
  if (still) {
    // The phone's own setting: it also shortens Flutter's animation clocks.
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  final done = <String>[];
  await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
          data: MediaQueryData(disableAnimations: still),
          child: Scaffold(
              body: Center(
                  child: HoldToConfirm(
                      label: 'Hold to send',
                      onConfirmed: () => done.add('sent')))))));
  return done;
}

void main() {
  for (final still in [false, true]) {
    testWidgets('acts once, only when held to the end (animations off: $still)',
        (tester) async {
      final done = await _button(tester, still: still);
      await tester.tap(find.byType(HoldToConfirm));
      await tester.pumpAndSettle();
      expect(done, isEmpty);
      expect(find.text('Keep holding until it fills'), findsNWidgets(2));

      final finger = await tester
          .startGesture(tester.getCenter(find.byType(HoldToConfirm)));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 900));
      expect(done, isEmpty, reason: 'not full yet');
      await finger.up();
      await tester.pumpAndSettle();
      expect(done, isEmpty);

      await holdToConfirm(tester);
      expect(done, ['sent']);
      await tester.pumpAndSettle();
      expect(done, ['sent']);
    });
  }

  testWidgets('sliding off the button lets go', (tester) async {
    final done = await _button(tester);
    final finger =
        await tester.startGesture(tester.getCenter(find.byType(HoldToConfirm)));
    await tester.pump(const Duration(milliseconds: 300));
    await finger.moveBy(const Offset(0, 200));
    await tester.pump(const Duration(seconds: 2));
    expect(done, isEmpty);
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a screen reader user can act with a double tap', (tester) async {
    final handle = tester.ensureSemantics();
    final done = await _button(tester);
    tester.semantics.tap(find.semantics.byLabel('Hold to send'));
    await tester.pumpAndSettle();
    expect(done, ['sent']);
    handle.dispose();
  });

  testWidgets('the question: held is yes; cancel, outside and back are no',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final answers = <bool>[];
    await tester.pumpWidget(MaterialApp(
        theme: DoctorTokens.doctorTheme(),
        builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!),
        home: Builder(
            builder: (c) => TextButton(
                onPressed: () async => answers.add(await confirmByHold(c,
                    title: 'End this call?',
                    message: 'The call ends for you.',
                    holdLabel: 'Hold to end call',
                    icon: Icons.call_end,
                    danger: true)),
                child: const Text('ask')))));
    Future<void> ask() async {
      await tester.tap(find.text('ask'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    await ask();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await ask();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await ask();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(answers, [false, false, false]);
    await ask();
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(answers.last, isTrue);
  });

  test('the words read on the empty and on the filled button', () {
    double contrast(Color a, Color b) {
      final la = a.computeLuminance(), lb = b.computeLuminance();
      return ((la > lb ? la : lb) + .05) / ((la > lb ? lb : la) + .05);
    }

    for (final theme in [
      DoctorTokens.theme(),
      DoctorTokens.doctorTheme(),
      DoctorTokens.darkTheme(),
      DoctorTokens.doctorDarkTheme()
    ]) {
      final care = theme.extension<CareColors>()!;
      final glass = theme.extension<CareGlass>()!;
      final sheet = theme.bottomSheetTheme.backgroundColor ??
          theme.colorScheme.surfaceContainerLow;
      final green = Color.alphaBlend(glass.selected, sheet);
      expect(contrast(HoldToConfirm.ink(care, danger: false), green),
          greaterThanOrEqualTo(4.5));
      expect(contrast(HoldToConfirm.ink(care, danger: true), care.roseLight),
          greaterThanOrEqualTo(4.5));
      expect(contrast(Colors.white, care.primary), greaterThanOrEqualTo(4.5));
      expect(
          contrast(Colors.white, care.dangerFill), greaterThanOrEqualTo(4.5));
    }
  });
}
