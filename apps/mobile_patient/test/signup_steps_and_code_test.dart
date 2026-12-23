import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/email_otp_verify_page.dart';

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

  testWidgets('Continue checks step 1 first and says what is missing',
      (tester) async {
    await pumpPage(tester, (a) => AuthEntryPage(auth: a), right: true);
    await tester.tap(find.text('Create an account'));
    await tester.pumpAndSettle();
    final next = find.byKey(const ValueKey('register-continue'));
    await tester.ensureVisible(next);
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Full name is required.'), findsOneWidget);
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
