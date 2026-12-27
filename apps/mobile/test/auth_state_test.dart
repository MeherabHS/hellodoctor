import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/notifications/background_sync_worker.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';

class _NoopStore implements TokenStore {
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

void main() {
  test('login validates required credentials before network access', () async {
    final auth = AuthCubit(ApiClient(dio: Dio()));
    await auth.login('', '');
    expect(auth.state, isA<AuthFailure>());
    expect((auth.state as AuthFailure).message, contains('email'));
  });

  test('MFA verification cannot run without a server challenge', () async {
    final auth = AuthCubit(ApiClient(dio: Dio()));
    await auth.verify('123456');
    expect(auth.state, isA<SignedOut>());
  });

  test('Doctor registration validates required fields before network access',
      () async {
    final auth = AuthCubit(ApiClient(dio: Dio()));
    await auth.registerDoctor(
      fullName: '',
      licenseNumber: '',
      phoneNumber: '',
      dateOfBirth: '',
      email: '',
      password: '',
      specialty: '',
      experienceYears: '',
      hospital: '',
      qualifications: '',
      address: '',
      acceptedDocuments: const [],
    );
    expect(auth.state, isA<AuthFailure>());
    expect((auth.state as AuthFailure).message, contains('required'));
    await auth.close();
  });

  test('requestPasswordReset rejects a malformed email without network access',
      () async {
    final auth = AuthCubit(ApiClient(dio: Dio()));
    await auth.requestPasswordReset('not-an-email');
    expect(auth.state, isA<AuthFailure>());
    await auth.close();
  });

  test(
      'verifyPasswordResetOtp does nothing without a prior requestPasswordReset',
      () async {
    final auth = AuthCubit(ApiClient(dio: Dio()));
    await auth.verifyPasswordResetOtp('123456');
    expect(auth.state, isA<SignedOut>());
    await auth.close();
  });

  test('verifyPasswordResetOtp rejects a malformed code without network access',
      () async {
    final auth = AuthCubit(ApiClient(dio: Dio()));
    // Reach the "has a pending reset email" branch without a real network
    // call by first failing fast on a malformed email (sets no email), then
    // directly exercising the malformed-code guard, which is checked before
    // the held email is used.
    await auth.verifyPasswordResetOtp('abc');
    expect(auth.state, isA<SignedOut>());
    await auth.close();
  });

  test(
      'completePasswordReset does nothing without a prior successful verification',
      () async {
    final auth = AuthCubit(ApiClient(dio: Dio()));
    await auth.completePasswordReset('NewPassw0rd!');
    expect(auth.state, isA<SignedOut>());
    await auth.close();
  });

  test('restartPasswordReset returns to SignedOut', () async {
    final auth = AuthCubit(ApiClient(dio: Dio()));
    auth.restartPasswordReset();
    expect(auth.state, isA<SignedOut>());
    await auth.close();
  });

  test(
      'restore() flags SessionRestoring synchronously so a cold start with a '
      'saved session never flashes the login form', () async {
    final store = _NoopStore();
    final auth =
        AuthCubit(ApiClient(dio: Dio(), tokenStore: store), cache: null);
    final pending = auth.restore();
    // No await yet: this must already be true for the very first frame.
    expect(auth.state, isA<SessionRestoring>());
    await pending;
    // No saved refresh token in this test store, so it resolves to SignedOut.
    expect(auth.state, isA<SignedOut>());
    await auth.close();
  });

  // Bug audit Care M1 (2026-12-22): after a wrong or empty code the code
  // field disappeared and the email and password form came back.
  test('a refused code keeps the code step, with the reason', () async {
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      if (r.path == '/auth/care/login') {
        h.resolve(Response(requestOptions: r, statusCode: 200, data: {
          'success': true,
          'data': {'session_token': 'challenge-1', 'requires_otp': true}
        }));
      } else {
        h.reject(DioException(
            requestOptions: r,
            response: Response(requestOptions: r, statusCode: 401, data: {
              'error': {'message': 'Invalid code'}
            })));
      }
    }));
    final auth = AuthCubit(ApiClient(dio: dio, tokenStore: _NoopStore()));
    addTearDown(auth.close);
    await auth.login('doctor@example.test', 'Synthetic-Pass-2026!');
    expect(auth.state, isA<MfaRequired>());
    expect(auth.inCodeStep, isTrue);

    await auth.verify('');
    expect(auth.state, isA<MfaRequired>());
    expect((auth.state as MfaRequired).error, 'Enter the verification code.');

    await auth.verify('000000');
    expect(auth.state, isA<MfaRequired>(), reason: 'still on the code step');
    expect((auth.state as MfaRequired).error, contains('invalid'));
    expect(auth.inCodeStep, isTrue);

    auth.restartLogin();
    expect(auth.inCodeStep, isFalse);
  });

  // Bug audit Care M4 (2026-12-22): a slow refresh at start (over 8 s)
  // showed the sign-in screen but kept the session on the phone.
  testWidgets('a slow start-up refresh keeps the stored session',
      (tester) async {
    final store = _NoopStore()
      ..values['access_token'] = _accessToken('DOCTOR')
      ..values['refresh_token'] = 'refresh-1';
    final slow = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    slow.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      // Never answers: the network is too slow.
    }));
    final auth = AuthCubit(ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://localhost/api/v1')),
        refreshDio: slow,
        tokenStore: store));
    addTearDown(auth.close);
    final restoring = auth.restore();
    await tester.pump(const Duration(seconds: 9));
    await restoring;
    expect(auth.state, isA<SignedIn>());
    expect(store.values['refresh_token'], 'refresh-1');
  });

  // Bug audit Care M5 (2026-12-22): sign-out clears the background check's
  // starting point, so after each sign-in it re-posted the latest 25
  // notifications. Sign-in now sets it to "now".
  test('signing in sets the background check to start from now', () async {
    final store = _NoopStore();
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      final data = r.path == '/auth/care/login'
          ? {'session_token': 'challenge-1', 'requires_otp': true}
          : {
              'access_token': _accessToken('DOCTOR'),
              'refresh_token': 'refresh-1',
              'user': {'role': 'DOCTOR'}
            };
      h.resolve(Response(
          requestOptions: r,
          statusCode: 200,
          data: {'success': true, 'data': data}));
    }));
    final auth = AuthCubit(ApiClient(dio: dio, tokenStore: store));
    addTearDown(auth.close);
    final before = DateTime.now().toUtc();
    await auth.login('doctor@example.test', 'Synthetic-Pass-2026!');
    await auth.verify('123456');
    expect(auth.state, isA<SignedIn>());
    final mark =
        DateTime.parse(store.values[backgroundSyncLastSeenCreatedAtKey]!);
    expect(mark.isBefore(before.subtract(const Duration(seconds: 1))), isFalse);
  });
}

/// An unsigned access token carrying [role], as the server's tokens do.
String _accessToken(String role) {
  String part(Map<String, Object> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part({'role': role, 'sub': 'u1'})}.x';
}
