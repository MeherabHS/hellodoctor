// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:convert';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/network/api_client.dart';
import '../../core/media/first_photo.dart';
import '../../core/cache/doctor_cache_store.dart';
import '../../core/cache/saved_content.dart';
import '../../core/cache/saved_documents.dart';
import '../../core/cache/saved_photos.dart';
import '../../core/notifications/local_notification_service.dart';
import 'code_step.dart';

sealed class AuthState {
  const AuthState();
}

/// Shown only while a saved session is being silently restored on app start,
/// so the UI doesn't flash the login form before falling back to it.
class SessionRestoring extends AuthState {
  const SessionRestoring();
}

class SignedOut extends AuthState {
  const SignedOut({this.notice});
  final String? notice;
}

class AuthBusy extends AuthState {
  const AuthBusy();
}

class MfaRequired extends AuthState {
  const MfaRequired(this.challenge,
      {this.error,
      this.newCode = false,
      this.reopened = false,
      this.waitUntil});
  final String challenge;
  final bool newCode;

  /// No new code was sent: this is the last one, which still works.
  final bool reopened;

  /// When the server takes another try, if it asked to wait.
  final DateTime? waitUntil;

  /// Why the last code was not accepted. The code step stays on screen with
  /// it (bug audit Care M1: a wrong or empty code brought back the email and
  /// password form).
  final String? error;
}

class SignedIn extends AuthState {
  const SignedIn({this.role});

  /// `DOCTOR` or `PEER` (the Care app serves both); null if unknown.
  final String? role;
  bool get isPeer => role == 'PEER';
}

/// The `role` claim of a JWT access token, without verifying it (the server
/// verifies every request; this only chooses which screens to show).
String? roleFromAccessToken(String? token) {
  if (token == null) return null;
  final parts = token.split('.');
  if (parts.length != 3) return null;
  try {
    final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    final role = (payload as Map)['role'];
    return role is String ? role : null;
  } catch (_) {
    return null;
  }
}

/// What a doctor or Peer Navigator reads when signing up did not end well.
/// Without an answer the account may be there: signing in finds out.
String signUpProblem(ApiException e) => e.isConflict
    ? 'Those registration details are already in use. '
        'If they are yours, sign in.'
    : e.code != 'CAPACITY_LIMIT_REACHED' &&
            (e.status == null && !e.offline || (e.status ?? 0) >= 500)
        ? 'We could not confirm this. Your account may already exist: '
            'try signing in.'
        : e.userMessage;

class AuthFailure extends AuthState {
  const AuthFailure(this.message, {this.waitUntil, this.locked = false});
  final String message;

  /// Too many wrong passwords: a new password ends the wait.
  final bool locked;

  /// When the server takes another try, if it asked to wait.
  final DateTime? waitUntil;
}

class RegistrationSubmitted extends AuthState {
  const RegistrationSubmitted(this.doctorId);
  final String doctorId;
}

/// Phase 2: Secure Email OTP Password Recovery — step 1 complete. The
/// backend never reveals whether [email] actually has an eligible account;
/// the UI must show the same "check your email" screen either way.
class PasswordResetOtpSent extends AuthState {
  const PasswordResetOtpSent(
      {required this.email, required this.expiresInSeconds});
  final String email;
  final int expiresInSeconds;
}

/// Step 2 complete: the OTP was correct. The resulting bearer secret is
/// held only in the cubit's private field, never exposed on this state.
class PasswordResetVerified extends AuthState {
  const PasswordResetVerified();
}

/// Step 3 complete. Every existing session for the account was revoked by
/// the backend as part of completing the reset, so the only correct next
/// screen is an ordinary sign-in form, never an auto-login.
class PasswordResetCompleted extends AuthState {
  const PasswordResetCompleted();
}

class AuthCubit extends Cubit<AuthState> {
  AuthCubit(this.api, {this.cache}) : super(const SignedOut()) {
    api.onSessionExpired = () {
      _challenge = null;
      _step = null;
      cache?.clear();
      unawaited(LocalNotificationService.clearShownServerNotifications());
      if (!isClosed) emit(const SignedOut());
    };
  }
  final ApiClient api;
  final DoctorCacheStore? cache;
  String? _challenge;
  bool _busy = false;

  Future<void> restore() async {
    if (_busy) return;
    _busy = true;
    // Emitted synchronously, before the first `await` below, so the very
    // first frame after app start already reflects "restoring" rather than
    // the default SignedOut() the cubit was seeded with.
    emit(const SessionRestoring());
    Future<void>? renewing;
    try {
      final refreshBeforeRestore =
          await api.read('refresh_token').timeout(const Duration(seconds: 4));
      if (refreshBeforeRestore == null) {
        await cache?.clear();
        if (await _findCodeStep()) return;
        emit(const SignedOut());
        return;
      }
      final accessBeforeRestore = await api.read('access_token');
      await cache?.initializeScope(accessBeforeRestore ?? refreshBeforeRestore);
      final role = roleFromAccessToken(accessBeforeRestore);
      if (role != null && await api.mayOpenStoredSession()) {
        // Home does not wait for the server: on a slow network the splash
        // stayed for as long as its answer took (measured 2026-12-26).
        renewing = _renewOpen();
        emit(SignedIn(role: role));
        return;
      }
      await api.refreshSession().timeout(const Duration(seconds: 8));
      final access =
          await api.read('access_token').timeout(const Duration(seconds: 4));
      final refresh =
          await api.read('refresh_token').timeout(const Duration(seconds: 4));
      if (access != null || refresh != null) {
        await cache?.initializeScope(access ?? refresh!);
      }
      emit(SignedIn(role: roleFromAccessToken(access)));
    } on ApiException catch (e) {
      if (!_rejects(e)) {
        emit(SignedIn(
            role: roleFromAccessToken(await api.read('access_token'))));
      } else {
        await cache?.clear();
        emit(const SignedOut());
      }
    } on TimeoutException {
      // A slow network at start is treated like no network (above): the
      // stored session is kept and used, and the next request refreshes it.
      // Before, this showed the sign-in screen but kept the session on the
      // phone (bug audit Care M4).
      await _keepStoredSession();
    } on UnexpectedRefreshResponse {
      // A page of the Wi-Fi network answered, not the server.
      await _keepStoredSession();
    } catch (_) {
      await _signOutLocally();
    } finally {
      _busy = false;
      await renewing;
    }
  }

  /// Renews the stored session while the app is already open on it. Only an
  /// answer that rejects the session ends it, and never one that came after
  /// for another account.
  Future<void> _renewOpen() async {
    final session = api.sessionGeneration;
    try {
      await api.refreshSession().timeout(const Duration(seconds: 8));
    } on ApiException catch (e) {
      // A 401 or 403 has already ended it (ApiClient). A server error or too
      // many requests say nothing about the session.
      if (_rejects(e) && session == api.sessionGeneration) {
        await api.expireSession();
      }
    } catch (_) {/* no answer yet, or not the API's: like being offline */}
  }

  /// Whether an answer to a renewal ends the session. No answer, a server
  /// error or too many requests say nothing about it.
  static bool _rejects(ApiException e) {
    final status = e.status ?? 0;
    return status >= 400 && status < 500 && status != 408 && status != 429;
  }

  Future<void> _keepStoredSession() async {
    String? access;
    try {
      access =
          await api.read('access_token').timeout(const Duration(seconds: 4));
    } catch (_) {}
    if (access == null) return _signOutLocally();
    emit(SignedIn(role: roleFromAccessToken(access)));
  }

  /// Signed out on screen means signed out on the phone too: the stored
  /// session and cached data are cleared (a refresh still running is
  /// discarded by the session generation).
  Future<void> _signOutLocally() async {
    try {
      await api.clearSession();
    } catch (_) {}
    try {
      await cache?.clear();
    } catch (_) {}
    emit(const SignedOut());
  }

  void restartLogin() {
    if (_busy) return;
    _challenge = null;
    _codeStep = false;
    _asked = null;
    _unstore();
    emit(const SignedOut());
  }

  /// The code screen somebody was on, also kept on the phone: closing the
  /// app does not lose it while the emailed code works. After "Back to sign
  /// in" only this copy is left, for a sign-in that came too soon.
  CodeStep? _step;

  /// The code screen that was open when the app was closed. Given once.
  CodeStep? _leftOpen;
  CodeStep? takeCodeStep() {
    final left = _leftOpen;
    _leftOpen = null;
    return left != null && left.works ? left : null;
  }

  /// Until when the last code works; null once its tries are used up.
  DateTime? get codeEnds => _step?.endsAt;

  /// The address the last code went to, for the form behind the code screen.
  String get codeEmail => _step?.email ?? '';

  // Not awaited by the screens: a slow storage must not hold up signing in,
  // and without it only closing the app loses the step.
  void _keep(CodeStep step) {
    _step = step;
    unawaited(api
        .writeSessionValue(CodeStep.storageKey, step.encode())
        .catchError((_) {}));
  }

  void _unstore() =>
      unawaited(api.deleteSessionValue(CodeStep.storageKey).catchError((_) {}));

  void _stepDone() {
    _step = null;
    _unstore();
  }

  /// The reset was left: its code screen, or the form behind it.
  void leftResetCode() {
    final kind = _step?.kind;
    if (kind == CodeStepKind.reset || kind == CodeStepKind.newPassword) {
      _stepDone();
    }
  }

  Future<bool> _findCodeStep() async {
    try {
      final text = await api
          .read(CodeStep.storageKey)
          .timeout(const Duration(seconds: 4));
      if (text == null) return false;
      final step = CodeStep.decode(text);
      if (step == null) {
        _unstore();
        return false;
      }
      _step = _leftOpen = step;
      if (step.kind == CodeStepKind.reset ||
          step.kind == CodeStepKind.newPassword) {
        _resetEmail = step.email;
        if (step.kind == CodeStepKind.newPassword) {
          _resetAuthorization = step.token;
        }
        emit(const SignedOut());
      } else {
        _openCodeStep(step);
      }
      return true;
    } catch (_) {
      return false; // starts at the form, as before
    }
  }

  void _openCodeStep(CodeStep step) {
    _challenge = step.token;
    _codeSentAt = step.sentAt;
    _codeStep = true;
    emit(MfaRequired(step.token, reopened: true));
  }

  /// The server sends no expiry for this code; it is good for five minutes.
  static const _codeLife = Duration(minutes: 5);

  void _codeSent(CodeStepKind kind, String email, [String token = '']) {
    final now = DateTime.now();
    if (kind != CodeStepKind.reset) _codeSentAt = now;
    _keep(CodeStep(
        kind: kind,
        email: email,
        token: token,
        sentAt: now,
        endsAt: now.add(_codeLife)));
  }

  /// When the server takes another try after "too many requests".
  static DateTime? _waitOf(ApiException e) => e.status == 429
      ? DateTime.now().add(e.retryAfter ?? const Duration(seconds: 60))
      : null;

  /// The code step is on screen: it stays there while a code is checked and
  /// after one is refused.
  bool _codeStep = false;
  bool get inCodeStep => _codeStep;

  /// What the last code was asked for with, for "Send a new code". Kept only
  /// during the code step.
  (String, String)? _asked;

  /// False after the app was closed: the password is never kept, so a new
  /// code starts at the form.
  bool get canSendNewCode => _asked != null;
  DateTime? _codeSentAt;

  /// Until the server sends another code to this address.
  Duration get newCodeWait {
    final sent = _codeSentAt;
    if (sent == null) return Duration.zero;
    final left = const Duration(seconds: 60) - DateTime.now().difference(sent);
    return left.isNegative ? Duration.zero : left;
  }

  /// A new code, on the same screen; the old one stops working.
  Future<void> sendNewCode() async {
    final asked = _asked;
    if (_busy || asked == null) return;
    _busy = true;
    emit(const AuthBusy());
    try {
      final response = await api.post('/auth/care/login',
          data: {'email': asked.$1, 'password': asked.$2});
      _challenge = response.data['data']['session_token'] as String;
      _codeSent(CodeStepKind.signIn, asked.$1, _challenge!);
      emit(MfaRequired(_challenge!, newCode: true));
    } on ApiException catch (e) {
      _refuse(e.userMessage, waitUntil: _waitOf(e));
    } catch (_) {
      _refuse('Unable to send a new code. Please retry.');
    } finally {
      _busy = false;
    }
  }

  Future<void> login(String email, String password) async {
    if (_busy) return;
    if (email.trim().isEmpty || password.isEmpty) {
      emit(const AuthFailure('Enter your email address and password.'));
      return;
    }
    _busy = true;
    _codeStep = false;
    emit(const AuthBusy());
    try {
      // One sign-in for doctors and peer navigators; the account's role
      // decides which flow the server runs.
      final response = await api.post('/auth/care/login',
          data: {'email': email.trim().toLowerCase(), 'password': password});
      final data = response.data['data'];
      _challenge = data['session_token'] as String;
      final debugOtp = data['debug_otp_code'] as String?;
      if (debugOtp != null &&
          developmentOtpEnabled(
              environment: const String.fromEnvironment('ENVIRONMENT'),
              flag: const bool.fromEnvironment('DEV_AUTH_OTP_ENABLED'))) {
        await _completeVerification(debugOtp);
      } else {
        _codeStep = true;
        _asked = (email.trim().toLowerCase(), password);
        _codeSent(CodeStepKind.signIn, _asked!.$1, _challenge!);
        emit(MfaRequired(_challenge!));
      }
    } on ApiException catch (e) {
      // Too soon for another code, but the last one still works: back to its
      // screen instead of a wait.
      final step = _step;
      final locked = e.code == 'ACCOUNT_LOCKED';
      if (e.status == 429 &&
          !locked &&
          step != null &&
          step.kind == CodeStepKind.signIn &&
          step.email == email.trim().toLowerCase() &&
          step.works) {
        _asked = (step.email, password);
        _keep(step);
        _openCodeStep(step);
        return;
      }
      emit(AuthFailure(
          e.status == 401
              ? 'The email address or password is incorrect.'
              : e.userMessage,
          waitUntil: _waitOf(e),
          locked: locked));
    } catch (_) {
      emit(const AuthFailure('Unable to sign in. Please retry.'));
    } finally {
      _busy = false;
    }
  }

  Future<void> registerDoctor({
    required String fullName,
    required String licenseNumber,
    required String phoneNumber,
    required String dateOfBirth,
    required String email,
    required String password,
    required String specialty,
    required String experienceYears,
    required String hospital,
    required String qualifications,
    required String address,
    required List<Map<String, String>> acceptedDocuments,
  }) async {
    if (_busy) return;
    if ([
      fullName,
      licenseNumber,
      phoneNumber,
      dateOfBirth,
      email,
      password,
      specialty,
      experienceYears,
      hospital,
      qualifications,
      address
    ].any((value) => value.trim().isEmpty)) {
      emit(const AuthFailure('Complete all required registration fields.'));
      return;
    }
    if (!email.contains('@') || !email.contains('.')) {
      emit(const AuthFailure('Enter a valid email address.'));
      return;
    }
    final years = int.tryParse(experienceYears.trim());
    if (years == null || years < 0 || years > 100) {
      emit(const AuthFailure(
          'Experience years must be a number from 0 to 100.'));
      return;
    }
    _busy = true;
    emit(const AuthBusy());
    try {
      final response = await api.post('/auth/doctor/register',
          data: {
            'full_name': fullName.trim(),
            'license_number': licenseNumber.trim(),
            'phone_number': phoneNumber.trim(),
            'date_of_birth': dateOfBirth,
            'email': email.trim().toLowerCase(),
            'password': password,
            'primary_specialty': specialty.trim(),
            'experience_years': years,
            'current_hospital': hospital.trim(),
            'qualifications': qualifications
                .split(',')
                .map((value) => value.trim())
                .where((value) => value.isNotEmpty)
                .toList(),
            'residential_address': address.trim(),
            'accepted_documents': acceptedDocuments,
          },
          idempotent: true);
      final data = Map<String, dynamic>.from(response.data['data'] as Map);
      emit(RegistrationSubmitted(data['doctor_id'].toString()));
    } on ApiException catch (e) {
      emit(AuthFailure(signUpProblem(e)));
    } catch (_) {
      emit(const AuthFailure('Unable to submit registration. Please retry.'));
    } finally {
      _busy = false;
    }
  }

  Future<void> verify(String otp) async {
    if (_busy || _challenge == null) return;
    if (otp.trim().isEmpty) {
      emit(MfaRequired(_challenge!, error: 'Enter the verification code.'));
      return;
    }
    _busy = true;
    emit(const AuthBusy());
    try {
      await _completeVerification(otp.trim());
    } finally {
      _busy = false;
    }
  }

  // Shared by the manual OTP screen (verify) and the automatic dev-backend
  // path (login). Callers own _busy/AuthBusy around this.
  Future<void> _completeVerification(String otp) async {
    try {
      final response = await api.post('/auth/care/verify-otp',
          data: {'session_token': _challenge, 'otp_code': otp});
      final data = response.data['data'];
      await api.saveTokens(
          data['access_token'] as String, data['refresh_token'] as String);
      // A new interactive login is an explicit session/account boundary.
      await cache?.clear();
      await cache?.initializeScope(data['access_token'] as String);
      final email = _step?.email ?? _asked?.$1;
      if (email != null) unawaited(FirstPhoto.current?.signedIn(email));
      _challenge = null;
      _codeStep = false;
      _asked = null;
      _stepDone();
      emit(SignedIn(
          role: (data['user'] as Map?)?['role']?.toString() ??
              roleFromAccessToken(data['access_token'] as String)));
    } on ApiException catch (e) {
      _refuse(e.status == 401 ? _wrongCode() : e.userMessage,
          waitUntil: _waitOf(e));
    } catch (_) {
      _refuse('Unable to verify this session. Please retry.');
    }
  }

  /// The server takes three tries for one code, and none after its end.
  String _wrongCode() {
    final step = _step?.afterWrongCode();
    final tries = step != null && step.wrongTries < 3;
    if (step == null || (tries && !step.works)) {
      return 'That code no longer works. Send a new one.';
    }
    tries ? _keep(step) : _stepDone();
    return tries
        ? 'That code did not work. Check it and try again.'
        : 'No tries left for this code. Send a new one.';
  }

  /// A refused code: on the code step it stays there with [message]; on the
  /// automatic development path the sign-in form shows it.
  void _refuse(String message, {DateTime? waitUntil}) {
    final challenge = _challenge;
    emit(_codeStep && challenge != null
        ? MfaRequired(challenge, error: message, waitUntil: waitUntil)
        : AuthFailure(message, waitUntil: waitUntil));
  }

  // ---------------- Phase 2: Secure Email OTP Password Recovery ----------------

  String? _resetEmail;
  String? _resetAuthorization;

  /// The ten minutes to choose a new password are over.
  static const resetEnded = 'Time ran out for this step.';

  Future<void> requestPasswordReset(String email) async {
    if (_busy) return;
    final trimmed = email.trim().toLowerCase();
    if (trimmed.isEmpty || !trimmed.contains('@')) {
      emit(const AuthFailure('Enter a valid email address.'));
      return;
    }
    _busy = true;
    emit(const AuthBusy());
    try {
      await api.post('/auth/password-reset/request', data: {'email': trimmed});
      _resetEmail = trimmed;
      _codeSent(CodeStepKind.reset, trimmed);
      // The request-reset response carries no expiry field (it never varies
      // by account existence) — 300s mirrors the backend's own
      // `PASSWORD_RESET_OTP_TTL_SECONDS` default, a countdown convenience
      // only, never relied on for correctness.
      emit(PasswordResetOtpSent(email: trimmed, expiresInSeconds: 300));
    } on ApiException catch (e) {
      emit(AuthFailure(e.userMessage, waitUntil: _waitOf(e)));
    } catch (_) {
      emit(const AuthFailure(
          'Unable to request a password reset. Please retry.'));
    } finally {
      _busy = false;
    }
  }

  Future<void> verifyPasswordResetOtp(String otpCode) async {
    if (_busy || _resetEmail == null) return;
    if (otpCode.trim().length != 6 || int.tryParse(otpCode.trim()) == null) {
      emit(const AuthFailure('Enter the 6-digit verification code.'));
      return;
    }
    // Back from the new password: this code was right already and is used up.
    final step = _step;
    if (step != null && step.kind == CodeStepKind.newPassword && step.works) {
      emit(const AuthBusy());
      emit(const PasswordResetVerified());
      return;
    }
    _busy = true;
    emit(const AuthBusy());
    try {
      final asked = DateTime.now();
      // A right code works once; the key lets the same check be sent again
      // when its answer got lost (EC-22).
      final response = await api.post('/auth/password-reset/verify-otp',
          data: {'email': _resetEmail, 'otp_code': otpCode.trim()},
          idempotent: true);
      final data = response.data['data'];
      final right = data['reset_authorization'] as String;
      final lasts = (data['expires_in'] as num?)?.toInt() ?? 600;
      _resetAuthorization = right;
      _keep(CodeStep(
          kind: CodeStepKind.newPassword,
          email: _resetEmail!,
          token: right,
          sentAt: asked,
          endsAt: asked.add(Duration(seconds: lasts))));
      emit(const PasswordResetVerified());
    } on ApiException catch (e) {
      emit(AuthFailure(
          e.status == 401
              ? 'The verification code is invalid or has expired.'
              : e.userMessage,
          waitUntil: _waitOf(e)));
    } catch (_) {
      emit(const AuthFailure('Unable to verify this code. Please retry.'));
    } finally {
      _busy = false;
    }
  }

  Future<void> completePasswordReset(String newPassword) async {
    if (_busy || _resetAuthorization == null) return;
    _busy = true;
    emit(const AuthBusy());
    try {
      await api.post('/auth/password-reset/complete', data: {
        'reset_authorization': _resetAuthorization,
        'new_password': newPassword,
      });
      _resetAuthorization = null;
      _resetEmail = null;
      _stepDone();
      emit(const PasswordResetCompleted());
    } on ApiException catch (e) {
      if (e.status == 401) {
        _resetAuthorization = null;
        _stepDone();
        emit(const AuthFailure(resetEnded));
        return;
      }
      emit(AuthFailure(e.status == 422
          ? e.message.isNotEmpty
              ? e.message
              : 'Choose a stronger password.'
          : e.userMessage));
    } catch (_) {
      emit(const AuthFailure('Unable to reset the password. Please retry.'));
    } finally {
      _busy = false;
    }
  }

  /// Abandons an in-progress reset (e.g. the user backs out) and returns to
  /// the ordinary sign-in screen.
  void restartPasswordReset() {
    if (_busy) return;
    _resetEmail = null;
    _resetAuthorization = null;
    _stepDone();
    emit(const SignedOut());
  }

  /// Ends the session on this phone at once. The server, which then also stops
  /// this phone's notifications for the account, is told in the background.
  Future<void> logout() async {
    if (_busy) return;
    _busy = true;
    try {
      await api.endSession();
      await cache?.clear();
      unawaited(LocalNotificationService.clearShownServerNotifications());
    } finally {
      _challenge = null;
      emit(const SignedOut());
      _busy = false;
    }
    unawaited(confirmSignOuts());
  }

  /// The sign-in screen says so for as long as the server has not confirmed a
  /// sign-out from this phone.
  Future<void> confirmSignOuts() async {
    final told = await api.tellSignOuts();
    final now = state;
    if (isClosed || now is! SignedOut || told == (now.notice == null)) return;
    emit(SignedOut(
        notice: told
            ? null
            : 'You are signed out on this phone. Our server does not know yet; '
                'the app will tell it when the internet is back.'));
  }

  /// However a session ends (sign-out, expiry, a failed restore), nothing of
  /// the account stays on the phone. Not awaited: deleting files must never
  /// hold up signing out, and the key goes first.
  @override
  void onChange(Change<AuthState> change) {
    super.onChange(change);
    if (change.nextState is SignedOut) {
      unawaited(SavedPhotos.clear());
      unawaited(SavedContent.clear());
      unawaited(SavedDocuments.clear());
    }
  }

  @override
  Future<void> close() {
    api.onSessionExpired = null;
    return super.close();
  }
}
