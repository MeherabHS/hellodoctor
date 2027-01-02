import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// Answers the sign-in request from [answers] in order: a status code (with
/// Retry-After: 60 on 429) or 200 with a challenge.
Dio _server(List<int> answers, {String code = 'RATE_LIMITED'}) {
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
                'code': code,
                'message':
                    'Too many requests — please slow down and try again shortly.'
              }
            })));
  }));
  return dio;
}

void main() {
  // Product owner (2026-12-22): "Too many attempts" misled a patient who had
  // done nothing wrong; the server sends one code per email per minute.
  test('a refusal just after a code was sent says so and gives the wait',
      () async {
    final auth = AuthCubit(ApiClient(dio: _server([200, 429])));
    addTearDown(auth.close);
    // Signing up, because a sign-in goes back to the code that still works
    // (code_step_test.dart); changed details need a new one.
    Future<void> signUp() => auth.requestPatientRegistration(
        'patient@example.test', '0712345678', 'Secret!123',
        fullName: 'Amina W',
        dateOfBirth: '2000-01-01',
        gender: 'OTHER',
        county: 'Nairobi',
        residentialAddress: 'Nairobi',
        acceptedDocuments: const []);
    await signUp();
    expect(auth.state, isA<EmailChallengeSent>());

    final before = DateTime.now();
    await signUp();
    final failure = auth.state as AuthFailure;
    expect(failure.problem, AuthProblem.wait);
    expect(failure.codeJustSent, isTrue);
    final wait = failure.retryAt!.difference(before);
    expect(wait.inSeconds, inInclusiveRange(59, 61));
  });

  test('a refusal with no recent code gives the general wait', () async {
    final auth = AuthCubit(ApiClient(dio: _server([429])));
    addTearDown(auth.close);
    await auth.requestPatientLogin('patient@example.test', 'Secret!123');
    final failure = auth.state as AuthFailure;
    expect(failure.problem, AuthProblem.wait);
    expect(failure.codeJustSent, isFalse);
  });

  Future<AuthCubit> pumpLogIn(WidgetTester tester, List<int> answers,
      {String language = 'en', String code = 'RATE_LIMITED'}) async {
    tester.view.physicalSize = const Size(411, 923);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final auth = AuthCubit(ApiClient(dio: _server(answers, code: code)));
    addTearDown(auth.close);
    await tester.pumpWidget(MaterialApp(
        theme: PatientTokens.theme(),
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AuthEntryPage(auth: auth)));
    await tester.pumpAndSettle();
    return auth;
  }

  testWidgets('the wait counts down, keeps Log in off, then lets it back',
      (tester) async {
    await pumpLogIn(tester, [429]);
    final logIn = find.widgetWithText(FilledButton, 'Log in');
    await tester.ensureVisible(logIn);
    await tester.tap(logIn);
    // The request and its refusal settle on real futures.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }

    expect(
        find.text("Let's take a short break to keep your account safe. "
            'You can try again in 1:00.'),
        findsOneWidget);
    expect(tester.widget<FilledButton>(logIn).onPressed, isNull);

    await tester.pump(const Duration(seconds: 15));
    expect(
        find.text("Let's take a short break to keep your account safe. "
            'You can try again in 0:45.'),
        findsOneWidget);
    expect(tester.widget<FilledButton>(logIn).onPressed, isNull);

    await tester.pump(const Duration(seconds: 46));
    expect(find.text('Thank you for waiting. You can try again now.'),
        findsOneWidget);
    expect(tester.widget<FilledButton>(logIn).onPressed, isNotNull);
  });

  // Edge cases 2027-01-01, EC-08.
  for (final (language, button, words) in [
    ('en', 'Log in', ['We paused sign-in', '1:00', 'Forgot password?']),
    ('sw', 'Ingia', ['Tumesitisha kuingia', '1:00', 'Umesahau nenosiri?']),
  ]) {
    testWidgets('five wrong passwords: friendly words and a way on ($language)',
        (tester) async {
      await pumpLogIn(tester, [429],
          language: language, code: 'ACCOUNT_LOCKED');
      final logIn = find.widgetWithText(FilledButton, button);
      await tester.ensureVisible(logIn);
      await tester.tap(logIn);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      final said = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? '')
          .where((t) => t.startsWith(words.first));
      expect(said, hasLength(1));
      for (final word in words) {
        expect(said.single, contains(word));
      }
      // Setting a new password ends the lock, so that link stays usable.
      await tester.pump(const Duration(seconds: 61));
    });
  }

  testWidgets('only the paused account waits, and a new password ends it',
      (tester) async {
    final auth = await pumpLogIn(tester, [429], code: 'ACCOUNT_LOCKED');
    final logIn = find.widgetWithText(FilledButton, 'Log in');
    final email = find.byType(TextField).first;
    bool on() => tester.widget<FilledButton>(logIn).onPressed != null;
    Future<void> paused() async {
      await tester.enterText(email, 'amina@example.test');
      await tester.ensureVisible(logIn);
      await tester.tap(logIn);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(find.textContaining('We paused sign-in'), findsOneWidget);
      expect(on(), isFalse);
    }

    await paused();
    // Somebody else on the same phone, then the first person again.
    await tester.enterText(email, 'peter@example.test');
    await tester.pump();
    expect(find.textContaining('We paused sign-in'), findsNothing);
    expect(on(), isTrue);
    await tester.enterText(email, ' Amina@example.test');
    await tester.pump();
    expect(find.textContaining('We paused sign-in'), findsOneWidget);
    expect(on(), isFalse);

    // The server ends the pause with a new password, and so does the page.
    auth.emit(const SignedOut());
    await tester.pump();
    await tester.pump();
    expect(on(), isTrue);
    await paused();
    await tester.pump(const Duration(seconds: 61));
    expect(find.textContaining('Thank you for waiting'), findsOneWidget);
    expect(on(), isTrue);
  });

  testWidgets('log in and sign-up read in Swahili', (tester) async {
    await pumpLogIn(tester, [200], language: 'sw');
    expect(find.text('Karibu tena'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Ingia'), findsOneWidget);
    expect(find.text('Welcome back'), findsNothing);

    final signUp = find.text('Fungua akaunti');
    await tester.ensureVisible(signUp);
    await tester.tap(signUp);
    await tester.pumpAndSettle();
    expect(find.text('Tuanze na picha yako ya wasifu'), findsOneWidget);
    expect(find.text('Hatua ya 1 kati ya 3'), findsOneWidget);
    expect(find.text('Rudi kuingia'), findsOneWidget);
    final later = find.text('Ruka, nitafanya baadaye');
    await tester.ensureVisible(later);
    await tester.tap(later);
    await tester.pumpAndSettle();
    expect(find.text('Tuambie kukuhusu'), findsOneWidget);
    expect(find.text('Hatua ya 2 kati ya 3'), findsOneWidget);
    expect(find.text('Mwanamke'), findsOneWidget);
    expect(find.text('Tell us about you'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
