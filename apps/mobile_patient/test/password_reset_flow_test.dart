// The whole password reset in the Patient app: address, code, new password. An
// answer that gets lost is no dead end; the same try can be sent again.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/forgot_password_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/password_reset_success_page.dart';

import 'fake_server.dart';

void main() {
  testWidgets('address, code, new password; a lost answer is sent again',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final server = FakeServer()
      ..answers.addAll({
        'POST /auth/password-reset/request': <String, dynamic>{},
        'POST /auth/password-reset/verify-otp': 401,
        'POST /auth/password-reset/complete': <String, dynamic>{},
      });
    final auth = AuthCubit(server.api);
    addTearDown(auth.close);
    await tester.pumpWidget(BlocProvider.value(
        value: auth,
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ForgotPasswordPage(auth: auth))));
    Future<void> tap(String label) async {
      await tester.tap(find.text(label).last);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    int sent(String step) => server.asked
        .where((a) => a == 'POST /auth/password-reset/$step')
        .length;

    await tester.pump(const Duration(seconds: 1));
    await tap('Reset password');
    expect(find.text('Enter a valid email address.'), findsOneWidget);
    expect(server.asked, isEmpty);
    await tester.enterText(find.byType(TextField), ' Doctor@Example.test ');
    await tap('Reset password');
    expect((server.bodies.single as Map)['email'], 'doctor@example.test');

    // Asking for another code is one step back.
    expect(find.text('Enter your verification code'), findsOneWidget);
    await tap("Didn't get a code? Start over");
    expect(find.text('Forgot your password?'), findsOneWidget);
    await tap('Reset password');
    expect(sent('request'), 2);

    await tester.enterText(find.byType(TextField), '000000');
    await tap('Verify code');
    expect(find.text('Choose a new password'), findsNothing);
    server.answers['POST /auth/password-reset/verify-otp'] = {
      'reset_authorization': 'reset-1'
    };
    await tester.enterText(find.byType(TextField), '123456');
    await tap('Verify code');
    expect(find.text('Choose a new password'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), 'New Passw0rd!');
    await tester.enterText(find.byType(TextField).at(1), 'New Passw0rd');
    await tap('Reset password');
    expect(find.text('Passwords do not match.'), findsOneWidget);
    expect(sent('complete'), 0);
    await tester.enterText(find.byType(TextField).at(1), 'New Passw0rd!');
    server.lost = true;
    await tap('Reset password');
    expect(find.text('Choose a new password'), findsOneWidget);
    expect(find.byType(PasswordResetSuccessPage), findsNothing);

    server.lost = false;
    await tap('Reset password');
    expect(find.byType(PasswordResetSuccessPage), findsOneWidget);
    final tries = [
      for (final (i, asked) in server.asked.indexed)
        if (asked.endsWith('/complete')) server.bodies[i]
    ];
    expect(tries, hasLength(2));
    expect(tries.first, tries.last, reason: 'the server knows it is the same');
    expect((tries.last as Map)['new_password'], 'New Passw0rd!');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 2));
  });
}
