// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/l10n/app_words.dart';
import '../../core/notifications/local_notification_service.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/network/api_client.dart';
import '../../core/media/first_photo.dart';
import '../../core/cache/offline_documents.dart';
import '../../core/cache/patient_cache_store.dart';
import '../../core/cache/saved_content.dart';
import '../../core/cache/saved_photos.dart';
import '../../core/validation/kenya_phone.dart';
import '../../core/validation/person_name.dart';
import '../patient/education/education_library.dart';
import '../patient/facilities/facility_library.dart';
import 'auth_repository.dart';
import 'code_step.dart';

sealed class AuthState {
  const AuthState();
}

/// Shown only while a saved session is being silently restored on app start,
/// so the UI doesn't flash the phone-entry screen before falling back to it.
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

class EmailChallengeSent extends AuthState {
  const EmailChallengeSent(
      {required this.challengeToken,
      required this.expiresInSeconds,
      required this.registration,
      this.debugOtpCode,
      this.acceptedDocuments = const [],
      this.reopened = false,
      this.wrongTries = 0});
  final String challengeToken;
  final int expiresInSeconds;
  final bool registration;
  final String? debugOtpCode;

  /// No new code was sent: this is the last one, which still works.
  final bool reopened;

  /// Tries already used for this code.
  final int wrongTries;

  /// Registration only: the legal documents (type and version) ticked on
  /// the Create account form, recorded when the code is verified.
  final List<Map<String, String>> acceptedDocuments;
}

class SignedIn extends AuthState {
  const SignedIn();
}

class AuthFailure extends AuthState {
  const AuthFailure(this.message,
      {this.problem,
      this.retryAt,
      this.codeJustSent = false,
      this.locked = false,
      this.unanswered = false});

  /// A failure the app itself describes; screens show it in the patient's
  /// language ([message] stays the English text).
  AuthFailure.of(AuthProblem this.problem)
      : message = authProblemEnglish[problem]!,
        retryAt = null,
        codeJustSent = false,
        locked = false,
        unanswered = false;

  /// It was sent and may have worked: no answer came, or a server error.
  final bool unanswered;

  /// English, or the server's own words when [problem] is null.
  final String message;
  final AuthProblem? problem;

  /// [AuthProblem.wait]: when the server allows another try.
  final DateTime? retryAt;

  /// [AuthProblem.wait]: a code was sent less than a minute ago, so the
  /// wait is the one-code-per-minute limit.
  final bool codeJustSent;

  /// [AuthProblem.wait]: too many wrong passwords; a new password ends it.
  final bool locked;
}

/// What went wrong, so each screen can say it in the patient's language.
enum AuthProblem {
  wrongCredentials,
  wrongCode,
  sixDigits,
  invalidPhone,
  invalidEmail,
  fullNameRequired,
  notAName,
  phoneRequired,
  emailRequired,
  dateOfBirthRequired,
  genderRequired,
  countyRequired,
  addressRequired,
  addressLength,
  passwordRequired,
  strongerPassword,
  startSignIn,
  startRegistration,
  verify,
  resetRequest,
  reset,

  /// The ten minutes to choose a new password are over.
  resetEnded,
  offline,
  server,

  /// The server asked the app to wait (HTTP 429).
  wait,
}

const authProblemEnglish = <AuthProblem, String>{
  AuthProblem.wrongCredentials: 'Email or password is incorrect.',
  AuthProblem.wrongCode: 'The verification code is invalid or expired.',
  AuthProblem.sixDigits: 'Enter the 6-digit verification code.',
  AuthProblem.invalidPhone: 'Enter a Kenyan mobile number, e.g. 0712 345 678.',
  AuthProblem.invalidEmail: 'Enter a valid email address.',
  AuthProblem.fullNameRequired: 'Full name is required.',
  AuthProblem.notAName:
      'Use letters for the name, without numbers or signs like @ or _.',
  AuthProblem.phoneRequired: 'Phone number is required.',
  AuthProblem.emailRequired: 'Email address is required.',
  AuthProblem.dateOfBirthRequired: 'Date of birth is required.',
  AuthProblem.genderRequired: 'Choose your gender.',
  AuthProblem.countyRequired: 'Choose your county.',
  AuthProblem.addressRequired: 'Address is required.',
  AuthProblem.addressLength: 'Enter your address (3 to 300 characters).',
  AuthProblem.passwordRequired: 'Password is required.',
  AuthProblem.strongerPassword: 'Choose a stronger password.',
  AuthProblem.startSignIn: 'Unable to start sign in. Please retry.',
  AuthProblem.startRegistration: 'Unable to start registration. Please retry.',
  AuthProblem.verify: 'Unable to verify this code. Please retry.',
  AuthProblem.resetRequest: 'Unable to request a password reset. Please retry.',
  AuthProblem.reset: 'Unable to reset the password. Please retry.',
  AuthProblem.resetEnded: 'Time ran out for this step.',
  AuthProblem.offline:
      'You appear to be offline. Check your connection and retry.',
  AuthProblem.server: kNetworkErrorMessage,
  AuthProblem.wait: 'Please wait a moment, then try again.',
};

/// The server has password reset switched off (`PASSWORD_RESET_ENABLED`):
/// `POST /auth/password-reset/request` answers 404 only in that case, since
/// for an unknown email it answers exactly as for a known one.
class PasswordResetUnavailable extends AuthState {
  const PasswordResetUnavailable();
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

/// Step 2 complete: the OTP was correct. [resetAuthorization] is held only
/// in the cubit's private field, never exposed on this state, so no widget
/// can accidentally log or display it.
class PasswordResetVerified extends AuthState {
  const PasswordResetVerified();
}

/// Step 3 complete. Deliberately carries no session — every existing
/// session for the account was revoked by the backend as part of
/// completing the reset, so the only correct next screen is an ordinary
/// sign-in form, never an auto-login.
class PasswordResetCompleted extends AuthState {
  const PasswordResetCompleted();
}

/// First missing or malformed required registration field, in form order
/// (full name, phone, email, date of birth, address, password); null when
/// the form can be sent. The backend re-checks every rule.
AuthProblem? registrationFieldProblem({
  required String fullName,
  required String phone,
  required String email,
  required String dateOfBirth,
  required String residentialAddress,
  required String password,
}) {
  if (fullName.trim().isEmpty) return AuthProblem.fullNameRequired;
  if (!isPersonName(fullName)) return AuthProblem.notAName;
  if (phone.trim().isEmpty) return AuthProblem.phoneRequired;
  if (email.trim().isEmpty) return AuthProblem.emailRequired;
  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email.trim())) {
    return AuthProblem.invalidEmail;
  }
  if (dateOfBirth.trim().isEmpty) return AuthProblem.dateOfBirthRequired;
  final address = residentialAddress.trim();
  if (address.isEmpty) return AuthProblem.addressRequired;
  if (address.length < 3 || address.length > 300) {
    return AuthProblem.addressLength;
  }
  if (password.isEmpty) return AuthProblem.passwordRequired;
  return null;
}

/// [registrationFieldProblem] in English.
String? registrationFieldError({
  required String fullName,
  required String phone,
  required String email,
  required String dateOfBirth,
  required String residentialAddress,
  required String password,
}) {
  final problem = registrationFieldProblem(
      fullName: fullName,
      phone: phone,
      email: email,
      dateOfBirth: dateOfBirth,
      residentialAddress: residentialAddress,
      password: password);
  return problem == null ? null : authProblemEnglish[problem];
}

/// The state's name for diagnostics, spelled out so it survives obfuscated
/// release builds (runtimeType names are scrambled there).
String authStateName(AuthState state) => switch (state) {
      SessionRestoring() => 'SessionRestoring',
      SignedOut() => 'SignedOut',
      AuthBusy() => 'AuthBusy',
      EmailChallengeSent() => 'EmailChallengeSent',
      SignedIn() => 'SignedIn',
      AuthFailure() => 'AuthFailure',
      PasswordResetUnavailable() => 'PasswordResetUnavailable',
      PasswordResetOtpSent() => 'PasswordResetOtpSent',
      PasswordResetVerified() => 'PasswordResetVerified',
      PasswordResetCompleted() => 'PasswordResetCompleted',
    };

class AuthCubit extends Cubit<AuthState> {
  AuthCubit(this.api,
      {this.cache,
      AuthRepository? repository,
      this.storageReadLimit = const Duration(seconds: 20)})
      : repository = repository ?? AuthRepository(api),
        super(const SignedOut()) {
    api.onSessionExpired = () {
      authDiag('auth.signedOutByExpiry', {'state': authStateName(state)});
      cache?.clear();
      unawaited(OfflineDocuments.clear());
      unawaited(LocalNotificationService.clearShownServerNotifications());
      if (!isClosed) emit(const SignedOut());
    };
  }
  final ApiClient api;
  final AuthRepository repository;
  final PatientCacheStore? cache;

  /// How long [restore] waits for secure storage to say whether a session
  /// is stored. The first read on a phone creates the storage key, which
  /// takes several seconds on a low-end device.
  final Duration storageReadLimit;
  bool _busy = false;

  /// When this app last had a sign-in or reset code sent (the server sends
  /// one per email per minute).
  DateTime? _codeSentAt;
  @visibleForTesting
  set codeSentAt(DateTime at) => _codeSentAt = at;

  /// The request that had the last code sent, for "Send a new code". Kept
  /// only until the patient is signed in or back at the form.
  Future<void> Function()? _askAgain;
  Future<void> sendNewCode() async => _askAgain?.call();

  /// False after the app was closed: the password is never kept, so a new
  /// code starts at the form.
  bool get canSendNewCode => _askAgain != null;

  /// The code screen was left. The phone forgets the step; until the app
  /// closes, [_step] still answers a sign-in that came too soon.
  void leftCodeScreen() {
    _askAgain = null;
    _unstore();
  }

  CodeStep? _step, _leftOpen;

  /// The code screen that was open when the app was closed. Given once.
  CodeStep? takeCodeStep() {
    final left = _leftOpen;
    _leftOpen = null;
    return left != null && left.works ? left : null;
  }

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

  Future<void> _findCodeStep() async {
    try {
      final text =
          await api.read(CodeStep.storageKey).timeout(storageReadLimit);
      if (text == null) return;
      final step = CodeStep.decode(text);
      if (step == null) return _unstore();
      _step = _leftOpen = step;
      if (step.kind == CodeStepKind.newPassword) {
        _resetEmail = step.email;
        _resetAuthorization = step.token;
        return;
      }
      _codeSentAt = step.sentAt;
      if (step.kind == CodeStepKind.reset) _resetEmail = step.email;
    } catch (_) {/* starts at the form, as before */}
  }

  static EmailChallengeSent challengeOf(CodeStep step) => EmailChallengeSent(
      challengeToken: step.token,
      expiresInSeconds: step.secondsLeft,
      registration: step.kind == CodeStepKind.signUp,
      acceptedDocuments: step.documents,
      reopened: true,
      wrongTries: step.wrongTries);

  /// Until the server sends another code to this address.
  Duration get newCodeWait {
    final sent = _codeSentAt;
    if (sent == null) return Duration.zero;
    final left = const Duration(seconds: 60) - DateTime.now().difference(sent);
    return left.isNegative ? Duration.zero : left;
  }

  Future<void> requestPatientLogin(String email, String password) =>
      _requestLogin(email, password);

  Future<void> _requestLogin(String email, String password,
      {bool fromCodeScreen = false}) async {
    if (_busy) return;
    _busy = true;
    emit(const AuthBusy());
    try {
      final result = await repository.requestPatientLogin(
          email: email.trim().toLowerCase(), password: password);
      _codeSentAt = DateTime.now();
      _askAgain = () => _requestLogin(email, password, fromCodeScreen: true);
      _keep(CodeStep(
          kind: CodeStepKind.signIn,
          email: email.trim().toLowerCase(),
          token: result.challengeToken,
          sentAt: _codeSentAt!,
          endsAt:
              _codeSentAt!.add(Duration(seconds: result.expiresInSeconds))));
      emit(EmailChallengeSent(
          challengeToken: result.challengeToken,
          expiresInSeconds: result.expiresInSeconds,
          registration: false,
          debugOtpCode: developmentOtpEnabled(
                  environment: const String.fromEnvironment('ENVIRONMENT'),
                  flag: const bool.fromEnvironment('DEV_AUTH_OTP_ENABLED'))
              ? result.debugOtpCode
              : null));
    } on ApiException catch (e) {
      // Too soon for another code, but the last one still works: back to its
      // screen instead of a wait.
      final step = _step;
      if (e.status == 429 &&
          e.code != 'ACCOUNT_LOCKED' &&
          !fromCodeScreen &&
          step != null &&
          step.kind == CodeStepKind.signIn &&
          step.email == email.trim().toLowerCase() &&
          step.wrongTries < 3 &&
          step.works) {
        _codeSentAt = step.sentAt;
        _askAgain = () => _requestLogin(email, password, fromCodeScreen: true);
        _keep(step);
        emit(challengeOf(step));
        return;
      }
      emit(_authFailure(e));
    } catch (_) {
      emit(AuthFailure.of(AuthProblem.startSignIn));
    } finally {
      _busy = false;
    }
  }

  Future<void> requestPatientRegistration(
      String email, String phone, String password,
      {required String fullName,
      required String dateOfBirth,
      required String gender,
      required String county,
      required String residentialAddress,
      required List<Map<String, String>> acceptedDocuments}) async {
    if (_busy) return;
    final missing = registrationFieldProblem(
        fullName: fullName,
        phone: phone,
        email: email,
        dateOfBirth: dateOfBirth,
        residentialAddress: residentialAddress,
        password: password);
    if (missing != null) {
      emit(AuthFailure.of(missing));
      return;
    }
    _busy = true;
    emit(const AuthBusy());
    try {
      final normalized = newAccountPhone(phone, staff: false);
      if (normalized == null) {
        emit(AuthFailure.of(AuthProblem.invalidPhone));
        return;
      }
      final result = await repository.requestPatientRegistration(
          email: email.trim().toLowerCase(),
          phoneNumber: normalized,
          password: password,
          fullName: fullName,
          dateOfBirth: dateOfBirth,
          gender: gender,
          county: county,
          residentialAddress: residentialAddress.trim());
      _codeSentAt = DateTime.now();
      _askAgain = () => requestPatientRegistration(email, phone, password,
          fullName: fullName,
          dateOfBirth: dateOfBirth,
          gender: gender,
          county: county,
          residentialAddress: residentialAddress,
          acceptedDocuments: acceptedDocuments);
      _keep(CodeStep(
          kind: CodeStepKind.signUp,
          email: email.trim().toLowerCase(),
          token: result.challengeToken,
          sentAt: _codeSentAt!,
          endsAt: _codeSentAt!.add(Duration(seconds: result.expiresInSeconds)),
          documents: acceptedDocuments));
      emit(EmailChallengeSent(
          challengeToken: result.challengeToken,
          expiresInSeconds: result.expiresInSeconds,
          registration: true,
          acceptedDocuments: List.unmodifiable(acceptedDocuments),
          debugOtpCode: developmentOtpEnabled(
                  environment: const String.fromEnvironment('ENVIRONMENT'),
                  flag: const bool.fromEnvironment('DEV_AUTH_OTP_ENABLED'))
              ? result.debugOtpCode
              : null));
    } on ApiException catch (e) {
      emit(_authFailure(e));
    } catch (_) {
      emit(AuthFailure.of(AuthProblem.startRegistration));
    } finally {
      _busy = false;
    }
  }

  /// [onVerified] runs once the server has accepted the code, before the
  /// app switches to the signed-in screens (the code screen's success
  /// animation). A failure there never blocks signing in.
  Future<void> verifyPatientEmailOtp(String otp,
      {required String challengeToken,
      List<Map<String, String>> acceptedDocuments = const [],
      Future<void> Function()? onVerified}) async {
    if (_busy || otp.length != 6 || int.tryParse(otp) == null) {
      if (!_busy) emit(AuthFailure.of(AuthProblem.sixDigits));
      return;
    }
    _busy = true;
    emit(const AuthBusy());
    try {
      await repository.verifyPatientEmailOtp(
          challengeToken: challengeToken,
          otpCode: otp.trim(),
          acceptedDocuments: acceptedDocuments);
      final email = _step?.email;
      if (email != null) unawaited(FirstPhoto.current?.signedIn(email));
      _stepDone();
      await cache?.clear();
      unawaited(OfflineDocuments.clear());
      final access = await api.read('access_token');
      if (access != null) await cache?.initializeScope(access);
      try {
        await onVerified?.call();
      } catch (_) {/* the animation is optional */}
      emit(const SignedIn());
    } on ApiException catch (e) {
      final step = _step;
      if (e.status == 401 && step != null && step.token == challengeToken) {
        final after = step.afterWrongCode();
        after.wrongTries < 3 ? _keep(after) : _stepDone();
      }
      emit(_authFailure(e, otp: true));
    } catch (_) {
      emit(AuthFailure.of(AuthProblem.verify));
    } finally {
      _busy = false;
    }
  }

  AuthFailure _authFailure(ApiException e, {bool otp = false}) {
    if (e.status == 401) {
      return AuthFailure.of(
          otp ? AuthProblem.wrongCode : AuthProblem.wrongCredentials);
    }
    if (e.status == 422) {
      return AuthFailure(e.message.isNotEmpty
          ? e.message
          : say(
              (t) => t.apiCheckInput, 'Please check the entered information.'));
    }
    return _commonFailure(e, locked: !otp && e.code == 'ACCOUNT_LOCKED');
  }

  /// Failures every auth step shares: waiting, offline, server trouble.
  AuthFailure _commonFailure(ApiException e, {bool locked = false}) {
    final status = e.status;
    if (status == 429) {
      final now = DateTime.now();
      final sent = _codeSentAt;
      return AuthFailure(e.userMessage,
          problem: AuthProblem.wait,
          retryAt: now.add(e.retryAfter ?? const Duration(seconds: 60)),
          locked: locked,
          codeJustSent: sent != null && now.difference(sent).inSeconds < 60);
    }
    if (status == null) {
      return AuthFailure(e.userMessage,
          problem: AuthProblem.offline,
          unanswered: const {'TIMEOUT', 'UNREACHABLE'}.contains(e.clientKind));
    }
    if (status >= 500) {
      return AuthFailure(e.userMessage,
          problem: AuthProblem.server, unanswered: true);
    }
    return AuthFailure(e.userMessage);
  }

  /// Only an answer that rejects the session signs out at start-up (bug
  /// audit B2: 5xx, 429, redirects and Wi-Fi sign-in pages used to sign a
  /// valid session out and wipe the cache).
  static bool _rejectsSession(int? status) =>
      status != null &&
      status >= 400 &&
      status < 500 &&
      status != 408 &&
      status != 429;

  Future<void> restore() async {
    if (_busy) return;
    _busy = true;
    // Emitted synchronously, before the first `await` below, so the very
    // first frame after app start already reflects "restoring" rather than
    // the default SignedOut() the cubit was seeded with.
    emit(const SessionRestoring());
    Future<void>? renewing;
    try {
      final String? refreshBeforeRestore;
      try {
        refreshBeforeRestore =
            await api.read('refresh_token').timeout(storageReadLimit);
      } on TimeoutException {
        // Storage, not the network, is slow: whether a session exists is
        // unknown, so it must not count as signed in. Nothing is deleted;
        // the next sign-in replaces whatever is stored.
        authDiag('restore.storageTimeout', {'state': 'signed out'});
        emit(const SignedOut());
        return;
      }
      if (refreshBeforeRestore == null) {
        await cache?.clear();
        unawaited(OfflineDocuments.clear());
        await _findCodeStep();
        emit(const SignedOut());
        return;
      }
      final accessBeforeRestore = await api.read('access_token');
      await cache?.initializeScope(accessBeforeRestore ?? refreshBeforeRestore);
      if (await api.mayOpenStoredSession()) {
        // Home does not wait for the server: on a slow network the splash
        // stayed for as long as its answer took (measured 2026-12-26).
        renewing = _renewOpen();
        emit(const SignedIn());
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
      emit(const SignedIn());
    } on ApiException catch (e) {
      if (_rejectsSession(e.status)) {
        await cache?.clear();
        unawaited(OfflineDocuments.clear());
        emit(const SignedOut());
      } else {
        // No answer, a server error, rate limiting or a redirect says
        // nothing about the session: keep it, like being offline. A real
        // rejection later still signs out through onSessionExpired.
        authDiag('restore.kept', {'status': e.status});
        emit(const SignedIn());
      }
    } on UnexpectedRefreshResponse {
      authDiag('restore.kept', {'status': 'unexpected answer'});
      emit(const SignedIn());
    } on TimeoutException {
      // A slow network or a slow device-proof signature is not a rejected
      // session. Treat it like being offline: stay signed in with the stored
      // tokens. If the refresh still in flight is later rejected (401/403),
      // ApiClient expires the session and onSessionExpired signs out then.
      authDiag('restore.timeout', {'state': 'kept signed in'});
      emit(const SignedIn());
    } catch (_) {
      emit(const SignedOut());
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
      // A 401 or 403 has already ended it (ApiClient).
      if (_rejectsSession(e.status) && session == api.sessionGeneration) {
        await api.expireSession(reason: 'start-up refresh rejected');
      }
    } catch (_) {
      // No answer yet, or not the API's: like being offline.
      authDiag('restore.kept', {'status': 'no answer'});
    }
  }

  void restartLogin() {
    if (_busy) return;
    emit(const SignedOut());
  }

  // ---------------- Phase 2: Secure Email OTP Password Recovery ----------------

  String? _resetEmail;
  String? _resetAuthorization;

  Future<void> requestPasswordReset(String email) async {
    if (_busy) return;
    final trimmed = email.trim().toLowerCase();
    if (trimmed.isEmpty || !trimmed.contains('@')) {
      emit(AuthFailure.of(AuthProblem.invalidEmail));
      return;
    }
    _busy = true;
    emit(const AuthBusy());
    try {
      await repository.requestPasswordReset(email: trimmed);
      _resetEmail = trimmed;
      _codeSentAt = DateTime.now();
      _keep(CodeStep(
          kind: CodeStepKind.reset,
          email: trimmed,
          sentAt: _codeSentAt!,
          endsAt: _codeSentAt!.add(const Duration(seconds: 300))));
      // The backend's request-reset response carries no expiry field (it
      // never varies by account existence, so there is nothing
      // account-specific to report back) — 300s mirrors the backend's own
      // `PASSWORD_RESET_OTP_TTL_SECONDS` default, shown only as a countdown
      // convenience, never relied on for correctness.
      emit(PasswordResetOtpSent(email: trimmed, expiresInSeconds: 300));
    } on ApiException catch (e) {
      emit(e.status == 404
          ? const PasswordResetUnavailable()
          : _commonFailure(e));
    } catch (_) {
      emit(AuthFailure.of(AuthProblem.resetRequest));
    } finally {
      _busy = false;
    }
  }

  Future<void> verifyPasswordResetOtp(String otpCode) async {
    if (_busy || _resetEmail == null) return;
    if (otpCode.trim().length != 6 || int.tryParse(otpCode.trim()) == null) {
      emit(AuthFailure.of(AuthProblem.sixDigits));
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
      final result = await repository.verifyPasswordResetOtp(
          email: _resetEmail!, otpCode: otpCode.trim());
      _resetAuthorization = result.resetAuthorization;
      _keep(CodeStep(
          kind: CodeStepKind.newPassword,
          email: _resetEmail!,
          token: result.resetAuthorization,
          sentAt: asked,
          endsAt: asked.add(Duration(seconds: result.expiresInSeconds))));
      emit(const PasswordResetVerified());
    } on ApiException catch (e) {
      emit(_authFailure(e, otp: true));
    } catch (_) {
      emit(AuthFailure.of(AuthProblem.verify));
    } finally {
      _busy = false;
    }
  }

  Future<void> completePasswordReset(String newPassword) async {
    if (_busy || _resetAuthorization == null) return;
    _busy = true;
    emit(const AuthBusy());
    try {
      await repository.completePasswordReset(
          resetAuthorization: _resetAuthorization!, newPassword: newPassword);
      _resetAuthorization = null;
      _resetEmail = null;
      _codeSentAt = null; // That code is used: nothing to look for any more.
      _stepDone();
      emit(const PasswordResetCompleted());
    } on ApiException catch (e) {
      if (e.status == 401) {
        _resetAuthorization = null;
        _stepDone();
        emit(AuthFailure.of(AuthProblem.resetEnded));
        return;
      }
      emit(e.status == 422
          ? e.message.isNotEmpty
              ? AuthFailure(e.message)
              : AuthFailure.of(AuthProblem.strongerPassword)
          : _commonFailure(e));
    } catch (_) {
      emit(AuthFailure.of(AuthProblem.reset));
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
      unawaited(OfflineDocuments.clear());
      unawaited(LocalNotificationService.clearShownServerNotifications());
    } finally {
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
      unawaited(EducationLibrary.library.clear());
      unawaited(FacilityLibrary.library.clear());
    }
  }

  @override
  Future<void> close() {
    api.onSessionExpired = null;
    return super.close();
  }
}
