// Bug audit F23 (2026-12-22): if the phone app could not open, the emergency
// card's tap was ignored and seemed to do nothing.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/module_screens.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

void main() {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');

  Future<void> tapDial(WidgetTester tester, bool phoneAppOpens) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add('${call.method} ${(call.arguments as Map)['url']}');
      return phoneAppOpens;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => dialEmergency(context),
                    child: const Text('Emergency'))))));
    await tester.tap(find.text('Emergency'));
    await tester.pumpAndSettle();
    expect(calls, contains('launch tel:999'));
  }

  testWidgets('no phone app: the number is shown to dial by hand',
      (tester) async {
    await tapDial(tester, false);
    expect(find.text("Couldn't open your phone app. Call 999 now."),
        findsOneWidget);
  });

  testWidgets('the phone app opens: no message', (tester) async {
    await tapDial(tester, true);
    expect(find.byType(SnackBar), findsNothing);
  });
}
