// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/network/api_client.dart';
import '../../core/network/client_error_reporter.dart';
import 'auth_models.dart';

/// Patient authentication: email + password, then an emailed one-time code
/// (`/auth/patient/*`). There is no SMS or phone-code sign-in (product-owner
/// decision 2026-11-14).
class AuthRepository {
  AuthRepository(this.api);
  final ApiClient api;

  dynamic _data(dynamic body) => (body as Map)['data'];

  Future<EmailChallengeResult> requestPatientLogin(
      {required String email, required String password}) async {
    final response = await api.post('/auth/patient/login',
        data: {'email': email, 'password': password});
    return EmailChallengeResult.fromJson(
        Map<String, dynamic>.from(_data(response.data) as Map));
  }

  Future<EmailChallengeResult> requestPatientRegistration(
      {required String email,
      required String phoneNumber,
      required String password,
      required String fullName,
      required String dateOfBirth,
      required String gender,
      required String county,
      required String residentialAddress}) async {
    final response = await api.post('/auth/patient/register', data: {
      'email': email,
      'phone_number': phoneNumber,
      'password': password,
      'full_name': fullName,
      'date_of_birth': dateOfBirth,
      'gender': gender,
      'county': county,
      'residential_address': residentialAddress
    });
    return EmailChallengeResult.fromJson(
        Map<String, dynamic>.from(_data(response.data) as Map));
  }

  Future<PatientUser> verifyPatientEmailOtp(
      {required String challengeToken,
      required String otpCode,
      List<Map<String, String>> acceptedDocuments = const []}) async {
    final response = await api.post('/auth/patient/verify-otp', data: {
      'challenge_token': challengeToken,
      'otp_code': otpCode,
      if (acceptedDocuments.isNotEmpty) 'accepted_documents': acceptedDocuments,
    });
    final data = Map<String, dynamic>.from(_data(response.data) as Map);
    await api.saveTokens(
        data['access_token'] as String, data['refresh_token'] as String);
    return PatientUser.fromJson(Map<String, dynamic>.from(data['user'] as Map));
  }

  /// Step 1 of Phase 2 self-service password recovery. Always succeeds for
  /// a syntactically valid email, by backend design, regardless of whether
  /// an eligible account exists — see
  /// `password_reset_service.rs::request_reset`'s doc comment. Never throws
  /// for "no such account"; only network/validation/rate-limit failures
  /// surface as [ApiException].
  Future<void> requestPasswordReset({required String email}) async {
    await api.post('/auth/password-reset/request', data: {'email': email});
  }

  /// Step 2: returns the one-time [ResetAuthorizationResult.resetAuthorization]
  /// the final step requires. Unlike step 1, a wrong/expired code genuinely
  /// fails here (401) — by this point the caller has already proven receipt
  /// of the emailed code, so there is no enumeration concern left to protect.
  /// A right code works once; the key lets the same check be sent again when
  /// its answer got lost (EC-22).
  Future<ResetAuthorizationResult> verifyPasswordResetOtp({
    required String email,
    required String otpCode,
  }) async {
    final response = await api.post('/auth/password-reset/verify-otp',
        data: {'email': email, 'otp_code': otpCode}, idempotent: true);
    return ResetAuthorizationResult.fromJson(
        Map<String, dynamic>.from(_data(response.data) as Map));
  }

  /// Step 3: the only call that actually changes the password. Does not
  /// sign the user in — the backend revokes every existing session for the
  /// account as part of completing the reset, so the app must send the
  /// person back to an ordinary sign-in screen afterward, never auto-login.
  Future<void> completePasswordReset({
    required String resetAuthorization,
    required String newPassword,
  }) async {
    await api.post('/auth/password-reset/complete', data: {
      'reset_authorization': resetAuthorization,
      'new_password': newPassword,
    });
  }

  Future<void> logout() async {
    try {
      final refresh = await api.read('refresh_token');
      if (refresh != null) {
        await api.post('/auth/logout', data: {'refresh_token': refresh});
      }
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Auth', operation: 'unhandled_async');
      rethrow;
    }
  }
}
