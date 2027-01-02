// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Closing the app on the code screen lost a code that still worked, and the
// next sign-in was refused for a minute (product owner, 2027-01-01).
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/frost_backdrop.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_messages.dart';
import 'package:hellodoctor_mobile_patient/features/auth/code_step.dart';
import 'package:hellodoctor_mobile_patient/features/auth/create_new_password_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/email_otp_verify_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/forgot_password_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/reset_otp_verify_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

const _email = 'patient@example.test',
    _password = 'Secret!123',
    _right = '246810';

class _Store implements TokenStore {
  final values = <String, String>{};
  bool broken = false;
  void _check() => broken ? throw Exception('storage') : null;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    _check();
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _check();
    values.remove(key);
  }

  @override
  Future<void> clear() async => values.clear();
}

/// One phone and the real server's rule: one code a minute for one address.
class _Phone {
  final store = _Store();
  final codes = <String>[];
  final asked = <String>[];
  var tooSoon = false, locked = false, wait = 60;

  /// How the server answers a new password, and what it was sent.
  int? refuse;
  Map? sent;

  /// Opens the app; calling it again is a start after the app was closed.
  Future<AuthCubit> open() async {
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      asked.add(r.path);
      void no(int status) => h.reject(DioException(
          requestOptions: r,
          type: DioExceptionType.badResponse,
          response: Response(
              requestOptions: r,
              statusCode: status,
              headers: Headers.fromMap({
                if (status == 429) 'retry-after': ['$wait']
              }),
              data: {
                'success': false,
                'error': {
                  'code': locked ? 'ACCOUNT_LOCKED' : 'X',
                  'message': 'server words'
                }
              })));
      void yes(Map<String, Object?> data) => h.resolve(Response(
          requestOptions: r,
          statusCode: 200,
          data: {'success': true, 'data': data}));
      final body = r.data as Map? ?? const {};
      if (r.path.endsWith('/verify-otp')) {
        final token = body['challenge_token'] ?? body['session_token'];
        if (body['otp_code'] != _right ||
            (token != null && token != codes.last)) {
          return no(401);
        }
        return yes({
          'access_token': 'a.b.c',
          'refresh_token': 'r',
          'reset_authorization': 'reset-right',
          'expires_in': 600,
          'user': {
            'id': 'u',
            'role': 'PATIENT',
            'phone_number': '+254700000101'
          }
        });
      }
      if (r.path.endsWith('/password-reset/complete')) {
        sent = body;
        if (refuse != null) return no(refuse!);
      }
      if (r.path.endsWith('/login') ||
          r.path.endsWith('/register') ||
          r.path.endsWith('/request')) {
        if (tooSoon || locked) return no(429);
        codes.add('token-${codes.length + 1}');
        return yes({
          'challenge_token': codes.last,
          'session_token': codes.last,
          'expires_in': 300
        });
      }
      yes({});
    }));
    final auth = AuthCubit(ApiClient(dio: dio, tokenStore: store));
    addTearDown(auth.close);
    await auth.restore();
    await settle();
    return auth;
  }

  String? get kept => store.values[CodeStep.storageKey];

  /// As if the code had been sent [ago].
  void age(Duration ago, {int lasts = 5}) {
    final map = jsonDecode(kept!) as Map<String, dynamic>;
    final sent = DateTime.now().toUtc().subtract(ago);
    map['sent'] = sent.toIso8601String();
    map['ends'] = sent.add(Duration(minutes: lasts)).toIso8601String();
    store.values[CodeStep.storageKey] = jsonEncode(map);
  }
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));

const _documents = [
  {'document_type': 'PATIENT_TERMS', 'version': '3'}
];

Future<void> _signUp(AuthCubit auth) =>
    auth.requestPatientRegistration(_email, '0712345678', _password,
        fullName: 'Amina W',
        dateOfBirth: '2000-01-01',
        gender: 'OTHER',
        county: 'Nairobi',
        residentialAddress: 'Nairobi',
        acceptedDocuments: _documents);

void main() {
  test('the code of before the app was closed still signs in', () async {
    final phone = _Phone();
    await (await phone.open()).requestPatientLogin(' $_email ', _password);
    await settle();

    final auth = await phone.open();
    final step = auth.takeCodeStep()!;
    expect(step.kind, CodeStepKind.signIn);
    expect(step.email, _email);
    expect(auth.takeCodeStep(), isNull, reason: 'given once');
    await auth.verifyPatientEmailOtp(_right, challengeToken: step.token);
    await settle();
    expect(auth.state, isA<SignedIn>());
    expect(phone.codes, hasLength(1), reason: 'no second code was needed');
    expect(phone.kept, isNull, reason: 'a used code is not kept');
  });

  test('neither the password nor the code is ever written down', () async {
    final phone = _Phone();
    final auth = await phone.open();
    await auth.requestPatientLogin(_email, _password);
    await auth.verifyPatientEmailOtp('111111', challengeToken: 'token-1');
    await settle();
    expect(phone.kept, isNotNull);
    expect('${phone.store.values}', isNot(contains(_password)));
    expect('${phone.store.values}', isNot(contains('111111')));
  });

  test('a sign-up comes back with its ticked documents', () async {
    final phone = _Phone();
    await _signUp(await phone.open());
    await settle();
    final challenge =
        AuthCubit.challengeOf((await phone.open()).takeCodeStep()!);
    expect(challenge.registration, isTrue);
    expect(challenge.acceptedDocuments, _documents);
    expect(challenge.expiresInSeconds, inInclusiveRange(290, 300));
  });

  test('an old code, a clock set back or a damaged note starts at the form',
      () async {
    for (final spoil in <void Function(_Phone)>[
      (p) => p.age(const Duration(minutes: 5, seconds: 1)),
      (p) => p.age(const Duration(minutes: -3)),
      (p) => p.store.values[CodeStep.storageKey] = '{"kind":"other"}',
      (p) => p.store.values[CodeStep.storageKey] = 'not json',
    ]) {
      final phone = _Phone();
      await (await phone.open()).requestPatientLogin(_email, _password);
      await settle();
      spoil(phone);
      final auth = await phone.open();
      expect(auth.state, isA<SignedOut>());
      expect(auth.takeCodeStep(), isNull);
      expect(phone.kept, isNull);
    }
  });

  test('wrong tries are remembered; after the third the code is dropped',
      () async {
    final phone = _Phone();
    await (await phone.open()).requestPatientLogin(_email, _password);
    for (var tries = 1; tries <= 3; tries++) {
      await settle();
      final auth = await phone.open();
      await auth.verifyPatientEmailOtp('000000', challengeToken: 'token-1');
      await settle();
      expect(CodeStep.decode(phone.kept)?.wrongTries, tries < 3 ? tries : null);
    }
    expect((await phone.open()).takeCodeStep(), isNull);
  });

  test('a sign-in that comes too soon opens the code that still works',
      () async {
    final phone = _Phone();
    final auth = await phone.open();
    await auth.requestPatientLogin(_email, _password);
    auth.leftCodeScreen();
    await settle();
    expect(phone.kept, isNull, reason: 'left on purpose');
    phone.tooSoon = true;

    await auth.requestPatientLogin(_email, _password);
    final again = auth.state as EmailChallengeSent;
    expect(again.reopened, isTrue);
    expect(again.challengeToken, 'token-1');
    expect(phone.codes, hasLength(1));

    // Another address has no code, so it is told to wait.
    await auth.requestPatientLogin('other@example.test', _password);
    expect((auth.state as AuthFailure).problem, AuthProblem.wait);
  });

  // Edge cases 2027-01-01, EC-08: after five wrong passwords both apps said
  // "You do not have permission to perform this action."
  test('a locked account waits; its last code is not offered', () async {
    final phone = _Phone()..wait = 872;
    final auth = await phone.open();
    await auth.requestPatientLogin(_email, _password);
    auth.leftCodeScreen();
    phone.locked = true;
    await auth.requestPatientLogin(_email, _password);
    final failure = auth.state as AuthFailure;
    expect(failure.problem, AuthProblem.wait);
    expect(failure.locked, isTrue);
    expect(failure.retryAt!.difference(DateTime.now()).inSeconds,
        inInclusiveRange(870, 872));
  });

  test('"Send a new code" that is refused still says how long', () async {
    final phone = _Phone()..wait = 540;
    final auth = await phone.open();
    await auth.requestPatientLogin(_email, _password);
    phone.tooSoon = true;
    await auth.sendNewCode();
    final failure = auth.state as AuthFailure;
    expect(failure.retryAt!.difference(DateTime.now()).inSeconds,
        inInclusiveRange(538, 540));
    expect(waitTime(const Duration(seconds: 540)), '9:00');
    expect(waitTime(const Duration(seconds: 36610)), '10:10:10');
  });

  test('a phone that cannot store anything signs in as before', () async {
    final phone = _Phone()..store.broken = true;
    final auth = await phone.open();
    await auth.requestPatientLogin(_email, _password);
    expect(auth.state, isA<EmailChallengeSent>());
    await settle();
  });

  group('after a right reset code', () {
    const password = 'Mango7&x';
    Future<AuthCubit> choosing(_Phone phone) async {
      final auth = await phone.open();
      await auth.requestPasswordReset(_email);
      await auth.verifyPasswordResetOtp(_right);
      await settle();
      expect(auth.state, isA<PasswordResetVerified>());
      return auth;
    }

    test('closing the app does not ask for a second code', () async {
      final phone = _Phone();
      await choosing(phone);
      expect('${phone.store.values}', isNot(contains(_right)));

      final auth = await phone.open();
      expect(auth.takeCodeStep()!.kind, CodeStepKind.newPassword);
      await auth.completePasswordReset(password);
      await settle();
      expect(auth.state, isA<PasswordResetCompleted>());
      expect(phone.sent,
          {'reset_authorization': 'reset-right', 'new_password': password});
      expect(phone.codes, hasLength(1), reason: 'no second code was needed');
      expect(phone.kept, isNull, reason: 'a used right is not kept');
    });

    test('signing in within the same minute does not point to the used code',
        () async {
      final phone = _Phone()..wait = 40;
      final auth = await choosing(phone);
      await auth.completePasswordReset(password);
      phone.tooSoon = true;
      await auth.requestPatientLogin(_email, password);
      final failure = auth.state as AuthFailure;
      expect(failure.problem, AuthProblem.wait);
      expect(failure.codeJustSent, isFalse);
    });

    test('a refused password or no service keeps the step', () async {
      for (final status in [422, 429, 503]) {
        final phone = _Phone()..refuse = status;
        await (await choosing(phone)).completePasswordReset(password);
        phone.refuse = null;
        final auth = await phone.open();
        await auth.completePasswordReset(password);
        expect(auth.state, isA<PasswordResetCompleted>(), reason: '$status');
      }
    });

    test('it ends after ten minutes, on the phone and on the server', () async {
      final late = _Phone();
      await choosing(late);
      late.age(const Duration(minutes: 9, seconds: 50), lasts: 10);
      expect((await late.open()).takeCodeStep(), isNotNull);
      late.age(const Duration(minutes: 10, seconds: 1), lasts: 10);
      expect((await late.open()).takeCodeStep(), isNull);
      await settle();
      expect(late.kept, isNull);

      final phone = _Phone()..refuse = 401;
      final auth = await choosing(phone);
      await auth.completePasswordReset(password);
      await settle();
      expect(
          (auth.state as AuthFailure).message, 'Time ran out for this step.');
      expect(phone.kept, isNull);
    });
  });

  Future<AuthCubit> show(WidgetTester tester, _Phone phone,
      {String language = 'en'}) async {
    tester.view.physicalSize = const Size(411, 923);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final auth = (await tester.runAsync(phone.open))!;
    await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        theme: PatientTokens.theme(),
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AuthEntryPage(auth: auth)));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return auth;
  }

  Future<void> turn(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<_Phone> closedOnCode(
      WidgetTester tester, Future<void> Function(AuthCubit) ask) async {
    final phone = _Phone();
    await tester.runAsync(() async {
      await ask(await phone.open());
      await settle();
    });
    return phone;
  }

  testWidgets('the app opens on the code screen, and back is the form',
      (tester) async {
    final phone = await closedOnCode(
        tester, (a) => a.requestPatientLogin(_email, _password));
    phone.age(const Duration(seconds: 30));
    await show(tester, phone);
    expect(find.byType(EmailOtpVerifyPage), findsOneWidget);
    expect(find.text('We already sent you a code. It still works.'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('otp-new-code')), findsNothing,
        reason: 'one counter: a new code comes after this one');

    await tester.pump(const Duration(seconds: 11));
    expect(find.textContaining('Code expires in 4:'), findsOneWidget);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(EmailOtpVerifyPage), findsNothing);
    expect(find.widgetWithText(TextField, _email), findsOneWidget);
    await tester.runAsync(settle);
    expect(phone.kept, isNull);
  });

  testWidgets('a new code starts at the form, which says so', (tester) async {
    final phone = await closedOnCode(
        tester, (a) => a.requestPatientLogin(_email, _password));
    phone.age(const Duration(seconds: 90));
    await show(tester, phone, language: 'sw');
    expect(find.text('Tumeshakutumia msimbo. Bado unafanya kazi.'),
        findsOneWidget);
    final again = find.text('Anza upya ili upate msimbo mpya');
    expect(again, findsNothing);
    await tester.pump(const Duration(seconds: 11));
    expect(find.textContaining('Kisha unaweza kuomba mpya.'), findsOneWidget);
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(
        find.text('Msimbo umeisha muda. Tuma mwingine mpya.'), findsOneWidget);
    await tester.ensureVisible(again);
    await tester.tap(again);
    await tester.pumpAndSettle();
    expect(find.byType(EmailOtpVerifyPage), findsNothing);
    expect(phone.asked.where((p) => p.endsWith('/login')), hasLength(1));
  });

  testWidgets('a password reset opens on its code, with its form behind',
      (tester) async {
    final phone =
        await closedOnCode(tester, (a) => a.requestPasswordReset(_email));
    final auth = await show(tester, phone);
    expect(find.byType(ResetOtpVerifyPage), findsOneWidget);
    // Opened like any page: without this one it was black (2027-01-01).
    expect(
        find.ancestor(
            of: find.byType(ResetOtpVerifyPage),
            matching: find.byType(FrostBackdrop)),
        findsOneWidget);
    await tester.tap(find.text("Didn't get a code? Start over"));
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordPage), findsOneWidget);
    expect(find.widgetWithText(TextField, _email), findsOneWidget);
    await tester.runAsync(() => auth.verifyPasswordResetOtp(_right));
    expect(auth.state, isA<PasswordResetVerified>());
  });

  testWidgets(
      'a reset opens on its new password, and when its time is over '
      'the form is one tap away', (tester) async {
    final phone = await closedOnCode(tester, (a) async {
      await a.requestPasswordReset(_email);
      await a.verifyPasswordResetOtp(_right);
    });
    phone.refuse = 401;
    final auth = await show(tester, phone);
    expect(find.byType(CreateNewPasswordPage), findsOneWidget);
    await tester.runAsync(() => auth.completePasswordReset('Mango7&x'));
    await turn(tester);
    expect(find.text('Time ran out for this step.'), findsOneWidget);
    await tester.tap(find.text('Start again to get a new code'));
    await turn(tester);
    expect(find.byType(CreateNewPasswordPage), findsNothing);
    expect(find.byType(ForgotPasswordPage), findsOneWidget);
    expect(find.widgetWithText(TextField, _email), findsOneWidget);
  });

  testWidgets('Back on the new password: the used code still goes on',
      (tester) async {
    final phone =
        await closedOnCode(tester, (a) => a.requestPasswordReset(_email));
    final auth = await show(tester, phone);
    Future<void> verify() async {
      await tester.runAsync(() => auth.verifyPasswordResetOtp(_right));
      await turn(tester);
    }

    await verify();
    expect(find.byType(CreateNewPasswordPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(CreateNewPasswordPage))).pop();
    await turn(tester);
    expect(find.byType(CreateNewPasswordPage), findsNothing);
    final asked = phone.asked.length;
    await verify();
    expect(find.byType(CreateNewPasswordPage), findsOneWidget);
    expect(phone.asked, hasLength(asked), reason: 'the code is used up');

    phone.refuse = 401;
    await tester.runAsync(() => auth.completePasswordReset('Mango7&x'));
    await turn(tester);
    await tester.tap(find.text('Start again to get a new code'));
    await turn(tester);
    await turn(tester);
    expect(find.byType(ResetOtpVerifyPage), findsNothing);
    expect(find.byType(ForgotPasswordPage), findsOneWidget);
  });
}
