import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/slot_picker.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// Edge cases 2027-01-01, EC-18: 1 February and 1 March 2027 are both a
/// Monday, and both day buttons said only "Mon 1".
void main() {
  Future<DateTime?> show(WidgetTester tester, Locale locale, String tap) async {
    DateTime? chosen;
    await tester.pumpWidget(MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: SlotPicker(
                slots: [
              (id: 'feb', start: DateTime(2027, 2, 1, 9)),
              (id: 'mar', start: DateTime(2027, 3, 1, 9)),
            ],
                selectedDay: DateTime(2027, 2),
                selectedSlotId: null,
                onDay: (day) => chosen = day,
                onSlot: (_) {}))));
    await tester.tap(find.text(tap));
    return chosen;
  }

  testWidgets('two days with the same number can be told apart',
      (tester) async {
    final handle = tester.ensureSemantics();
    expect(await show(tester, const Locale('en'), 'Mar'), DateTime(2027, 3));
    expect(find.text('Mon'), findsNWidgets(2));
    expect(find.text('Feb'), findsOneWidget);
    expect(find.bySemanticsLabel('Monday 1 February'), findsOneWidget);
    expect(find.bySemanticsLabel('Monday 1 March'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('in Kiswahili too', (tester) async {
    expect(await show(tester, const Locale('sw'), 'Feb'), DateTime(2027, 2));
    expect(find.text('Mac'), findsOneWidget);
  });
}
