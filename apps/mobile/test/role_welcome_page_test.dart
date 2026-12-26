import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/device/light_mode.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/features/onboarding/doctor_onboarding_page.dart';
import 'package:hellodoctor_mobile/features/onboarding/peer_onboarding_page.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

/// The onboarding of the Doctor and of the Peer Navigator: one screen and one
/// button each (product owner, 2026-12-26).
void main() {
  var done = 0;
  setUp(() => done = 0);

  final roles = <String, (Widget, Map<String, List<String>>)>{
    'doctor': (
      DoctorOnboardingPage(onDone: () => done++),
      {
        'en': [
          'Welcome, Doctor!',
          'Availability',
          'My Appointments',
          'Open questions',
          'Get Started'
        ],
        'sw': [
          'Karibu, Daktari!',
          'Upatikanaji',
          'Miadi Yangu',
          'Maswali ya Wazi',
          'Anza'
        ],
      }
    ),
    'peer': (
      PeerOnboardingPage(onDone: () => done++),
      {
        'en': [
          'Welcome, Peer Navigator',
          'Schedule & Availability',
          'Support Requests',
          'Chats',
          'Get Started'
        ],
        'sw': [
          'Karibu, Mwelekezi Rika',
          'Ratiba na Upatikanaji',
          'Maombi ya Msaada',
          'Mazungumzo',
          'Anza'
        ],
      }
    ),
  };

  Future<void> show(WidgetTester tester, Widget page,
      {Size size = const Size(360, 780),
      String language = 'en',
      double text = 1,
      double navigationBar = 24,
      bool still = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: 26, bottom: navigationBar);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        theme: DoctorTokens.theme(),
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(text), disableAnimations: still),
            child: child!),
        home: page));
  }

  for (final MapEntry(key: role, value: (page, words)) in roles.entries) {
    final button = find.byKey(ValueKey('$role-onboarding-finish'));
    final person = find.byWidgetPredicate((w) =>
        w is Image &&
        w.image is AssetImage &&
        (w.image as AssetImage).assetName == 'assets/onboarding/$role.webp');

    testWidgets('$role: everything is there from the first frame, one button',
        (tester) async {
      for (final language in ['en', 'sw']) {
        await show(tester, page, language: language);
        for (final word in words[language]!) {
          expect(find.text(word), findsOneWidget, reason: '$language $word');
        }
        expect(find.byType(PageView), findsNothing);
      }
      expect(done, 0);
      await tester.tap(button);
      expect(done, 1);
    });

    testWidgets('$role: fits any phone, large text too', (tester) async {
      for (final (size, text, bar) in const [
        (Size(320, 568), 1.0, 48.0),
        (Size(360, 640), 1.0, 48.0),
        (Size(360, 780), 1.0, 24.0),
        (Size(360, 780), 2.0, 48.0),
        (Size(411, 914), 1.3, 24.0),
        (Size(800, 1280), 1.0, 24.0),
        (Size(780, 360), 1.0, 24.0),
      ]) {
        for (final language in ['en', 'sw']) {
          final why = '$size text $text $language';
          await show(tester, page,
              size: size, text: text, navigationBar: bar, language: language);
          expect(tester.takeException(), isNull, reason: why);
          final screen = Offset.zero & size;
          final at = tester.getRect(button);
          expect(at.bottom, lessThanOrEqualTo(size.height - bar), reason: why);
          expect(at.height, greaterThanOrEqualTo(48), reason: why);
          final sw = tester
              .getRect(find.byKey(const ValueKey('onboarding-language-sw')));
          expect(screen.contains(sw.topLeft) && screen.contains(sw.bottomRight),
              isTrue,
              reason: why);
          // The last line can be read above the button, scrolled to if need be.
          final last = find.text(words[language]![3]);
          for (var i = 0; i < 3; i++) {
            await tester.drag(
                find.byType(CustomScrollView), const Offset(0, -900),
                warnIfMissed: false);
            await tester.pump(const Duration(seconds: 1));
          }
          expect(tester.getRect(last).bottom, lessThan(at.top), reason: why);
        }
      }
    });

    testWidgets('$role: comes up from behind the hill once, then is still',
        (tester) async {
      await show(tester, page);
      final floor = tester.getRect(person).bottom;
      final start = tester.getRect(person).top;
      // Waits for the picture, but never longer than 0.7 s.
      await tester.pump(const Duration(milliseconds: 700));
      var before = start;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        final top = tester.getRect(person).top;
        expect(top, lessThanOrEqualTo(before), reason: 'frame $i');
        before = top;
      }
      await tester.pumpAndSettle();
      final rest = tester.getRect(person);
      expect(start - rest.top, closeTo(rest.height - 10, .1),
          reason: 'only the crown of the head was behind the hill');
      expect(rest.top, greaterThan(26), reason: 'below the status bar');
      expect(rest.bottom, lessThan(floor));
      await tester.pump(const Duration(seconds: 30));
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.getRect(person), rest);
    });

    testWidgets('$role: "remove animations" and weak phones: simply there',
        (tester) async {
      await show(tester, page);
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      final rest = tester.getRect(person);

      await show(tester, page, still: true);
      expect(tester.getRect(person), rest);
      expect(tester.hasRunningAnimations, isFalse);

      LightMode.on = true;
      addTearDown(() => LightMode.on = false);
      await show(tester, page);
      expect(tester.getRect(person), rest);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('$role: read out as a heading, three lines and a button',
        (tester) async {
      final handle = tester.ensureSemantics();
      await show(tester, page, still: true);
      final names = words['en']!;
      expect(tester.getSemantics(find.text(names.first)),
          isSemantics(label: names.first, isHeader: true));
      for (final name in names.sublist(1, 4)) {
        expect(tester.getSemantics(find.text(name)).label,
            matches(RegExp('^${RegExp.escape(name)}\n.+')),
            reason: 'the name together with its sentence');
      }
      expect(tester.getSemantics(find.text(names.last)),
          isSemantics(label: names.last, isButton: true, hasTapAction: true));
      handle.dispose();
    });
  }

  test('the pictures are in the app, the old slides are not', () {
    final files = [
      for (final f in Directory('assets/onboarding').listSync())
        f.uri.pathSegments.last
    ]..sort();
    expect(files, ['doctor.webp', 'peer.webp']);
  });
}
