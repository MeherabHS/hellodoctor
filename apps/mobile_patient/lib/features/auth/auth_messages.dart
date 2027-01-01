// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../l10n/app_localizations.dart';
import 'auth_cubit.dart';

/// The auth screens' texts, falling back to English where no translations
/// are loaded (a bare MaterialApp, as in tests).
AppLocalizations authL10n(BuildContext context) =>
    Localizations.of<AppLocalizations>(context, AppLocalizations) ??
    lookupAppLocalizations(const Locale('en'));

/// [problem] in the patient's language.
String authProblemText(AppLocalizations l, AuthProblem problem) =>
    switch (problem) {
      AuthProblem.wrongCredentials => l.authErrWrongCredentials,
      AuthProblem.wrongCode => l.authErrWrongCode,
      AuthProblem.sixDigits => l.authErrSixDigits,
      AuthProblem.invalidPhone => l.authErrInvalidPhone,
      AuthProblem.invalidEmail => l.authErrInvalidEmail,
      AuthProblem.fullNameRequired => l.authErrFullNameRequired,
      AuthProblem.phoneRequired => l.authErrPhoneRequired,
      AuthProblem.emailRequired => l.authErrEmailRequired,
      AuthProblem.dateOfBirthRequired => l.authErrDateOfBirthRequired,
      AuthProblem.addressRequired => l.authErrAddressRequired,
      AuthProblem.addressLength => l.profileAddressInvalid,
      AuthProblem.passwordRequired => l.authErrPasswordRequired,
      AuthProblem.strongerPassword => l.authErrStrongerPassword,
      AuthProblem.startSignIn => l.authErrStartSignIn,
      AuthProblem.startRegistration => l.authErrStartRegistration,
      AuthProblem.verify => l.authErrVerify,
      AuthProblem.resetRequest => l.authErrResetRequest,
      AuthProblem.reset => l.authErrReset,
      AuthProblem.resetEnded => l.authErrResetEnded,
      AuthProblem.offline => l.authErrOffline,
      AuthProblem.server => l.authErrServer,
      AuthProblem.wait => l.authWaitOver,
    };

/// What to show for [failure]: in the patient's language when the app
/// describes it, the server's own words otherwise. A wait shows the time
/// left ([remaining]), counting down.
String authFailureText(AppLocalizations l, AuthFailure failure,
    {Duration remaining = Duration.zero}) {
  final problem = failure.problem;
  if (problem == null) return failure.message;
  if (problem == AuthProblem.wait && remaining > Duration.zero) {
    final time = waitTime(remaining);
    return failure.codeJustSent
        ? l.authWaitCodeSent(time)
        : l.authWaitGeneric(time);
  }
  return authProblemText(l, problem);
}

/// 42 s as "0:42", 75 s as "1:15", two hours as "2:00:00".
String waitTime(Duration d) {
  final seconds = (d.inMilliseconds / 1000).ceil();
  if (seconds >= 3600) {
    String two(int n) => '$n'.padLeft(2, '0');
    return '${seconds ~/ 3600}:${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  }
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// Counts down a server-requested wait ([AuthFailure.retryAt]) once a
/// second, so the message shows the time left and the screen can keep its
/// button off until the wait is over.
mixin AuthWaitCountdown<T extends StatefulWidget> on State<T> {
  Timer? _waitTimer;
  DateTime? _waitUntil;
  int _secondsLeft = 0;

  /// Time left to wait; zero when there is nothing to wait for.
  Duration get waitRemaining => Duration(seconds: _secondsLeft);

  bool get waiting => _secondsLeft > 0;

  /// Call with every new auth state.
  void watchWait(AuthState state) {
    if (state is! AuthFailure || state.retryAt == null) return;
    if (state.retryAt == _waitUntil) return;
    _waitUntil = state.retryAt;
    final left = state.retryAt!.difference(DateTime.now());
    _secondsLeft = left.isNegative ? 0 : (left.inMilliseconds / 1000).ceil();
    _waitTimer?.cancel();
    if (_secondsLeft == 0) return;
    // Counted in ticks, one a second, from the server's wait.
    _waitTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return timer.cancel();
      setState(() => _secondsLeft--);
      if (_secondsLeft <= 0) timer.cancel();
    });
  }

  @override
  void dispose() {
    _waitTimer?.cancel();
    super.dispose();
  }
}
