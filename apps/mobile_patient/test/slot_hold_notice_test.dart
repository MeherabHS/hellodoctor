import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/slot_hold_notice.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

Widget _host(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child));

void main() {
  testWidgets('the countdown, calm at first and urgent near the end',
      (tester) async {
    Future<void> show(int seconds) => tester.pumpWidget(_host(SlotHoldNotice(
        holdUntil: DateTime.now().add(Duration(seconds: seconds)),
        note: null)));
    await show(105);
    expect(find.text('This time is saved for you'), findsOneWidget);
    expect(find.textContaining('Please confirm within 1:4'), findsOneWidget);
    await show(20);
    expect(find.textContaining('Confirm now to keep it.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('why a time is no longer chosen, in both languages',
      (tester) async {
    for (final (note, english) in [
      (SlotNote.busy, 'Someone else is confirming this time'),
      (SlotNote.taken, 'That time is no longer open'),
      (SlotNote.over, 'Your 2 minutes are up'),
    ]) {
      await tester
          .pumpWidget(_host(SlotHoldNotice(holdUntil: null, note: note)));
      expect(find.text(english), findsOneWidget);
      await tester.pumpWidget(_host(SlotHoldNotice(holdUntil: null, note: note),
          locale: const Locale('sw')));
      await tester.pumpAndSettle();
      expect(find.text(english), findsNothing);
    }
    await tester
        .pumpWidget(_host(const SlotHoldNotice(holdUntil: null, note: null)));
    expect(find.byKey(const ValueKey('slot-hold-notice')), findsNothing);
  });
}
