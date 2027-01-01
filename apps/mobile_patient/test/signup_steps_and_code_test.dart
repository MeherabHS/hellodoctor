import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/email_otp_verify_page.dart';

import 'skip_photo.dart';

/// Answers the code check: [right] accepts it, otherwise 401.
Dio _codeServer({required bool right}) {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
  dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
    if (r.path == '/legal/documents') {
      h.resolve(Response(
          requestOptions: r, statusCode: 200, data: {'data': <Object>[]}));
      return;
    }
    if (!right) {
      h.reject(DioException(
          requestOptions: r,
          type: DioExceptionType.badResponse,
          response: Response(
              requestOptions: r, statusCode: 401, data: {'message': 'no'})));
      return;
    }
    h.resolve(Response(requestOptions: r, statusCode: 200, data: {
      'data': {
        'access_token': 'a',
        'refresh_token': 'r',
        'user': {
          'id': 'patient-a',
          'role': 'PATIENT',
          'phone_number': '+254712345678'
        }
      }
    }));
  }));
  return dio;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<AuthCubit> pumpPage(
      WidgetTester tester, Widget Function(AuthCubit) page,
      {required bool right, bool still = false}) async {
    tester.view.physicalSize = const Size(411, 923);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final auth = AuthCubit(ApiClient(dio: _codeServer(right: right)));
    addTearDown(auth.close);
    await tester.pumpWidget(MaterialApp(
        theme: PatientTokens.theme(),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: still),
            child: child!),
        home: page(auth)));
    await tester.pumpAndSettle();
    return auth;
  }

  Widget codePage(AuthCubit auth) => EmailOtpVerifyPage(
      auth: auth,
      email: 'amina.w@example.com',
      challenge: const EmailChallengeSent(
          challengeToken: 'challenge',
          expiresInSeconds: 300,
          registration: true));

  testWidgets('Continue checks step 2 first and says what is missing',
      (tester) async {
    await pumpPage(tester, (a) => AuthEntryPage(auth: a), right: true);
    await tester.tap(find.text('Create an account'));
    await tester.pumpAndSettle();
    await skipPhoto(tester);
    final next = find.byKey(const ValueKey('register-continue'));
    await tester.ensureVisible(next);
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Full name is required.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'coolboy76');
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(
        find.text(
            'Use letters for the name, without numbers or signs like @ or _.'),
        findsOneWidget);
    expect(find.text('Tell us about you'), findsOneWidget);
    expect(find.text('Almost there!'), findsNothing);
  });

  testWidgets('the code screen names the address the code went to',
      (tester) async {
    await pumpPage(tester, codePage, right: true);
    expect(find.text('Check your email'), findsOneWidget);
    expect(
        find.textContaining('We sent a 6-digit code to amina.w@example.com',
            findRichText: true),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a right code turns green before Home opens', (tester) async {
    final auth = await pumpPage(tester, codePage, right: true);
    await tester.enterText(find.byKey(const ValueKey('otp-input')), '482913');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // The green moment: verified, but not yet signed in.
    expect(
        find.text('Email verified. Welcome to AfyaMkononi!'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(auth.state, isNot(isA<SignedIn>()));
    await tester.pump(const Duration(milliseconds: 1100));
    expect(auth.state, isA<SignedIn>());
  });

  /// Requests a code like the form does, then shows the page for it. Every
  /// code is refused; with [lost] the server fails instead of answering.
  Future<(AuthCubit, List<String>)> pumpAsked(WidgetTester tester,
      {bool lost = false}) async {
    tester.view.physicalSize = const Size(411, 923);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sent = <String>[];
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      sent.add('${r.path} ${r.data}');
      if (r.path.endsWith('/login') || r.path.endsWith('/register')) {
        final n = sent
            .where((s) => s.contains('/login') || s.contains('/register'))
            .length;
        h.resolve(Response(requestOptions: r, statusCode: 200, data: {
          'data': {'challenge_token': 'challenge-$n', 'expires_in': 300}
        }));
        return;
      }
      h.reject(DioException(
          requestOptions: r,
          type: DioExceptionType.badResponse,
          response: Response(
              requestOptions: r,
              statusCode: lost ? 503 : 401,
              data: {'message': 'no'})));
    }));
    final auth = AuthCubit(ApiClient(dio: dio));
    addTearDown(auth.close);
    final asked =
        auth.requestPatientLogin('amina.w@example.com', 'Synthetic-1!');
    await tester.pump(const Duration(seconds: 1));
    await asked;
    final challenge = auth.state as EmailChallengeSent;
    await tester.pumpWidget(MaterialApp(
        theme: PatientTokens.theme(),
        home: EmailOtpVerifyPage(
            auth: auth,
            email: 'amina.w@example.com',
            challenge: EmailChallengeSent(
                challengeToken: challenge.challengeToken,
                expiresInSeconds: 300,
                registration: lost))));
    await tester.pumpAndSettle();
    return (auth, sent);
  }

  final input = find.byKey(const ValueKey('otp-input'));
  final newCode = find.byKey(const ValueKey('otp-new-code'));
  bool canAsk(WidgetTester tester) =>
      tester.widget<TextButton>(newCode).onPressed != null;
  Future<void> enter(WidgetTester tester, String code) async {
    await tester.enterText(input, code);
    // The answer, the shake and the draining. Digits that stay in the boxes
    // keep their waves, so the page never settles.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('three wrong tries use the code up; a new one starts afresh',
      (tester) async {
    final (auth, sent) = await pumpAsked(tester);
    expect(newCode, findsNothing, reason: 'one counter at a time');
    expect(
        find.textContaining('Then you can ask for a new one.'), findsOneWidget);
    for (final code in ['111111', '222222', '333333']) {
      await enter(tester, code);
    }
    expect(find.text('No tries left for this code. Send a new one.'),
        findsOneWidget);
    expect(canAsk(tester), isFalse, reason: 'one code a minute');
    expect(find.textContaining('Send a new code in'), findsOneWidget);
    expect(find.textContaining('expires'), findsNothing);
    final before = sent.length;
    await enter(tester, '444444');
    expect(sent.length, before, reason: 'a used-up code is not sent again');

    auth.codeSentAt = DateTime.now().subtract(const Duration(minutes: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(canAsk(tester), isTrue);
    await tester.tap(newCode);
    await tester.pumpAndSettle();
    expect(find.text('New code sent. The old one no longer works.'),
        findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(newCode, findsNothing);
    await enter(tester, '555555');
    expect(sent.last, contains('challenge-2'));
    expect(find.text("That code didn't match. Try again."), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a sign-up without an answer says the account may be there',
      (tester) async {
    await pumpAsked(tester, lost: true);
    await enter(tester, '482913');
    expect(find.text('Your account may be ready already. Go back and log in.'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final still in [false, true]) {
    testWidgets(
        'a wrong code says so and clears the boxes'
        '${still ? ' (animations off)' : ''}', (tester) async {
      final auth = await pumpPage(tester, codePage, right: false, still: still);
      final input = find.byKey(const ValueKey('otp-input'));
      await tester.enterText(input, '111111');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text("That code didn't match. Try again."), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      expect(find.text("That code didn't match. Try again."), findsOneWidget);
      expect(find.byType(EmailOtpVerifyPage), findsOneWidget);
      expect(auth.state, isA<AuthFailure>());
      // Typing again clears the message, and no older refusal takes its
      // place: the line goes back to the code's time left.
      await tester.enterText(input, '4');
      await tester.pump();
      expect(find.text("That code didn't match. Try again."), findsNothing);
      expect(find.text('The verification code is invalid or expired.'),
          findsNothing);
      expect(find.textContaining('Code expires in 4:'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
