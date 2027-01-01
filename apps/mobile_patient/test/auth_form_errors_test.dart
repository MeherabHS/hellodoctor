import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_messages.dart';
import 'package:hellodoctor_mobile_patient/features/auth/forgot_password_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// Answers the sign-in request from [answers] in order: a status code (with
/// Retry-After: 60 on 429) or 200 with a challenge.
Dio _server(List<int> answers) {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
  var i = 0;
  dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
    final status = answers[i++ % answers.length];
    if (status == 200) {
      h.resolve(Response(requestOptions: r, statusCode: 200, data: {
        'success': true,
        'data': {'challenge_token': 'challenge', 'expires_in': 300},
      }));
      return;
    }
    h.reject(DioException(
        requestOptions: r,
        type: DioExceptionType.badResponse,
        response: Response(
            requestOptions: r,
            statusCode: status,
            headers: Headers.fromMap({
              'retry-after': ['60']
            }),
            data: {
              'success': false,
              'error': {
                'code': 'RATE_LIMITED',
                'message':
                    'Too many requests — please slow down and try again shortly.'
              }
            })));
  }));
  return dio;
}

class _MemoryStore implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async =>
      values.removeWhere((key, _) => key != signOutsToTellKey);
}

// B11 (bug audit 2026-12-22): a failed sign-in's error also showed on the
// sign-up form and on the forgot-password page.
void main() {
  testWidgets('a sign-in failure shows only on the sign-in form',
      (tester) async {
    tester.view.physicalSize = const Size(411, 923);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final auth = AuthCubit(ApiClient(dio: _server([429])));
    addTearDown(auth.close);
    await tester.pumpWidget(MaterialApp(
        theme: PatientTokens.theme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AuthEntryPage(auth: auth)));
    await tester.pumpAndSettle();
    final logIn = find.widgetWithText(FilledButton, 'Log in');
    await tester.ensureVisible(logIn);
    await tester.tap(logIn);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    final wait = find.textContaining('You can try again in');
    expect(wait, findsOneWidget, reason: 'shown on sign-in');

    final forgot = find.text('Forgot password?');
    await tester.ensureVisible(forgot);
    await tester.tap(forgot);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ForgotPasswordPage), findsOneWidget);
    expect(wait, findsNothing, reason: 'not on the forgot-password page');
    // Nor the same failure's wording without a countdown.
    final arrival = authFailureText(
        lookupAppLocalizations(const Locale('en')), auth.state as AuthFailure);
    expect(find.text(arrival), findsNothing);
    // Let the countdown finish so no timer is left running.
    await tester.pump(const Duration(seconds: 61));
  });

  // B14 (bug audit 2026-12-22): a sign-out the server could not confirm set a
  // notice that no screen showed.
  testWidgets('an unconfirmed sign-out is explained on the sign-in screen',
      (tester) async {
    tester.view.physicalSize = const Size(411, 923);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1/api/v1')),
        tokenStore: _MemoryStore());
    final auth = AuthCubit(api);
    addTearDown(auth.close);
    await tester.runAsync(() async {
      await api.saveTokens('access', 'refresh');
      await auth.logout();
      await auth.confirmSignOuts(); // the server cannot be reached
    });
    expect((auth.state as SignedOut).notice, isNotNull);
    await tester.pumpWidget(MaterialApp(
        theme: PatientTokens.theme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AuthEntryPage(auth: auth)));
    await tester.pumpAndSettle();
    final l = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l.authSignedOutUnconfirmed), findsOneWidget);
  });
}
