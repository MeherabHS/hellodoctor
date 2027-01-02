// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Closing the app on the code screen lost a code that still worked, and the
// next sign-in was refused for a minute (product owner, 2027-01-01).
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/afya_auth_widgets.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/auth/code_step.dart';
import 'package:hellodoctor_mobile/features/auth/create_new_password_page.dart';
import 'package:hellodoctor_mobile/features/auth/forgot_password_page.dart';
import 'package:hellodoctor_mobile/features/auth/reset_otp_verify_page.dart';
import 'package:hellodoctor_mobile/features/auth/welcome_pages.dart';

const _email = 'doctor@example.test',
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
          'user': {'id': 'u', 'role': 'DOCTOR', 'phone_number': '+254700000101'}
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

void main() {
  test('the code of before the app was closed still signs in', () async {
    final phone = _Phone();
    await (await phone.open()).login(' $_email ', _password);
    await settle();

    final auth = await phone.open();
    expect((auth.state as MfaRequired).reopened, isTrue);
    expect(auth.takeCodeStep()!.email, _email);
    expect(auth.takeCodeStep(), isNull, reason: 'given once');
    await auth.verify('000000');
    expect((auth.state as MfaRequired).error, contains('did not work'));
    await auth.verify(_right);
    await settle();
    expect(auth.state, isA<SignedIn>());
    expect(phone.codes, hasLength(1), reason: 'no second code was needed');
    expect(phone.kept, isNull, reason: 'a used code is not kept');
  });

  test('neither the password nor the code is ever written down', () async {
    final phone = _Phone();
    final auth = await phone.open();
    await auth.login(_email, _password);
    await auth.verify('111111');
    await settle();
    expect(phone.kept, isNotNull);
    expect('${phone.store.values}', isNot(contains(_password)));
    expect('${phone.store.values}', isNot(contains('111111')));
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
      await (await phone.open()).login(_email, _password);
      await settle();
      spoil(phone);
      final auth = await phone.open();
      expect(auth.state, isA<SignedOut>());
      expect(auth.takeCodeStep(), isNull);
      expect(phone.kept, isNull);
    }
  });

  test('a sign-in that comes too soon opens the code that still works',
      () async {
    final phone = _Phone();
    final auth = await phone.open();
    await auth.login(_email, _password);
    auth.restartLogin();
    await settle();
    expect(phone.kept, isNull, reason: 'left on purpose');
    phone.tooSoon = true;

    await auth.login(_email, _password);
    expect((auth.state as MfaRequired).challenge, 'token-1');
    expect((auth.state as MfaRequired).reopened, isTrue);
    expect(auth.canSendNewCode, isTrue);

    phone.wait = 540;
    await auth.login('other@example.test', _password);
    final wait = (auth.state as AuthFailure).waitUntil!;
    expect(
        wait.difference(DateTime.now()).inSeconds, inInclusiveRange(538, 540));
  });

  // Edge cases 2027-01-01, EC-08: after five wrong passwords both apps said
  // "You do not have permission to perform this action."
  test('a locked account waits; its last code is not offered', () async {
    final phone = _Phone()..wait = 872;
    final auth = await phone.open();
    await auth.login(_email, _password);
    auth.restartLogin();
    phone.locked = true;
    await auth.login(_email, _password);
    final failure = auth.state as AuthFailure;
    expect(failure.locked, isTrue);
    expect(failure.waitUntil!.difference(DateTime.now()).inSeconds,
        inInclusiveRange(870, 872));
  });

  test('a phone that cannot store anything signs in as before', () async {
    final phone = _Phone()..store.broken = true;
    final auth = await phone.open();
    await auth.login(_email, _password);
    expect(auth.state, isA<MfaRequired>());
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

  Future<AuthCubit> show(WidgetTester tester, _Phone phone) async {
    tester.view.physicalSize = const Size(411, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final auth = (await tester.runAsync(phone.open))!;
    await tester.pumpWidget(BlocProvider.value(
        value: auth,
        child: MaterialApp(
            key: UniqueKey(),
            theme: DoctorTokens.theme(),
            home: WelcomePage(auth: auth))));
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
    final phone = await closedOnCode(tester, (a) => a.login(_email, _password));
    phone.age(const Duration(seconds: 90));
    final auth = await show(tester, phone);
    expect(find.text('Check your email'), findsOneWidget);
    expect(find.text('We already sent you a code. It still works.'),
        findsOneWidget);
    final again = find.text('Start again to get a new code');
    expect(again, findsNothing);
    expect(find.textContaining('Code expires in 3:'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => auth.verify('000000'));
    }
    await turn(tester);
    expect(find.text('No tries left for this code. Send a new one.'),
        findsOneWidget);
    await tester.ensureVisible(again);
    await tester.tap(again);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Check your email'), findsNothing);
    expect(find.widgetWithText(TextField, _email), findsOneWidget);
    await tester.runAsync(settle);
    expect(phone.kept, isNull);
  });

  testWidgets('a password reset opens on its code, with its form behind',
      (tester) async {
    final phone =
        await closedOnCode(tester, (a) => a.requestPasswordReset(_email));
    final auth = await show(tester, phone);
    expect(find.byType(ResetOtpVerifyPage), findsOneWidget);
    await tester.tap(find.text("Didn't get a code? Start over"));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ForgotPasswordPage), findsOneWidget);
    expect(find.widgetWithText(TextField, _email), findsOneWidget);
    await tester.runAsync(() => auth.verifyPasswordResetOtp(_right));
    expect(auth.state, isA<PasswordResetVerified>());
  });

  testWidgets('"It still works" goes away when the code ends', (tester) async {
    final phone = await closedOnCode(tester, (a) => a.login(_email, _password));
    phone.age(const Duration(minutes: 4, seconds: 50));
    await show(tester, phone);
    final note = find.text('We already sent you a code. It still works.');
    expect(note, findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    expect(note, findsNothing);
    expect(find.text('Check your email'), findsOneWidget);
  });

  testWidgets('a wait is counted down and then over', (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: DoctorTokens.theme(),
        home: Scaffold(
            body: AfyaFormError('x',
                waitUntil: DateTime.now().add(const Duration(seconds: 42))))));
    expect(find.textContaining('You can try again in 0:4'), findsOneWidget);
    expect(find.textContaining('Forgot password'), findsNothing);
    expect(waitTime(540), '9:00');
    expect(waitTime(36610), '10:10:10');
    await tester.pumpWidget(MaterialApp(
        theme: DoctorTokens.theme(),
        home: Scaffold(
            body: AfyaFormError('x',
                waitUntil:
                    DateTime.now().subtract(const Duration(seconds: 1))))));
    expect(find.text('Thank you for waiting. You can try again now.'),
        findsOneWidget);
    await tester.pumpWidget(MaterialApp(
        theme: DoctorTokens.theme(),
        home: Scaffold(
            body: AfyaFormError('x',
                locked: true,
                waitUntil: DateTime.now().add(const Duration(minutes: 9))))));
    expect(find.textContaining('We paused sign-in'), findsOneWidget);
    expect(find.textContaining('Forgot password'), findsOneWidget);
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
