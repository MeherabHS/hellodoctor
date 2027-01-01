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
  var tooSoon = false, wait = 60;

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
                'error': {'code': 'X', 'message': 'server words'}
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
          'reset_authorization': 'reset',
          'user': {'id': 'u', 'role': 'DOCTOR', 'phone_number': '+254700000101'}
        });
      }
      if (r.path.endsWith('/login') ||
          r.path.endsWith('/register') ||
          r.path.endsWith('/request')) {
        if (tooSoon) return no(429);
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
  void age(Duration ago) {
    final map = jsonDecode(kept!) as Map<String, dynamic>;
    final sent = DateTime.now().toUtc().subtract(ago);
    map['sent'] = sent.toIso8601String();
    map['ends'] = sent.add(const Duration(minutes: 5)).toIso8601String();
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

  test('a phone that cannot store anything signs in as before', () async {
    final phone = _Phone()..store.broken = true;
    final auth = await phone.open();
    await auth.login(_email, _password);
    expect(auth.state, isA<MfaRequired>());
    await settle();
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
    await show(tester, phone);
    expect(find.text('Check your email'), findsOneWidget);
    expect(find.text('We already sent you a code. It still works.'),
        findsOneWidget);
    final again = find.text('Start again to get a new code');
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
    expect(find.textContaining('please wait 0:4'), findsOneWidget);
    expect(waitTime(540), '9:00');
    expect(waitTime(36610), '10:10:10');
    await tester.pumpWidget(MaterialApp(
        theme: DoctorTokens.theme(),
        home: Scaffold(
            body: AfyaFormError('x',
                waitUntil:
                    DateTime.now().subtract(const Duration(seconds: 1))))));
    expect(find.text('You can try again now.'), findsOneWidget);
  });
}
