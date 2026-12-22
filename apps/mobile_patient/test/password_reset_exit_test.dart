import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/password_reset_success_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

class _MemoryStore implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

// B1 (bug audit 2026-12-22): after a password reset every route was removed,
// so "Continue to sign in" had nowhere to go and the patient was stuck.
void main() {
  testWidgets('Continue after a password reset returns to the sign-in screen',
      (tester) async {
    final auth = AuthCubit(ApiClient(dio: Dio(), tokenStore: _MemoryStore()));
    addTearDown(auth.close);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Text('SIGN IN SCREEN')),
    ));
    // The reset flow sits above sign-in: forgot password, code, new password.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    for (final step in ['FORGOT', 'CODE', 'NEW PASSWORD']) {
      navigator.push(MaterialPageRoute<void>(
          builder: (context) => Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                      onPressed: () => showPasswordResetSuccess(context, auth),
                      child: Text(step))))));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('NEW PASSWORD'));
    await tester.pumpAndSettle();
    expect(find.byType(PasswordResetSuccessPage), findsOneWidget);

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(find.text('SIGN IN SCREEN'), findsOneWidget);
    expect(find.byType(PasswordResetSuccessPage), findsNothing);
    expect(find.text('CODE'), findsNothing, reason: 'the reset steps are gone');
  });
}
