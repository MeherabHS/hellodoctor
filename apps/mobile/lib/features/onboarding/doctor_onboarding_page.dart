// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../core/network/api_client.dart';
import '../../l10n/app_localizations.dart';
import 'account_onboarding_gate.dart';
import 'role_welcome_page.dart';

const _picture = 'assets/onboarding/doctor.webp';

/// Key of this doctor's "onboarding seen" flag (kept on sign-out).
String doctorOnboardingSeenKey(String account) =>
    onboardingSeenKey('doctor', account);

/// Shows [DoctorOnboardingPage] instead of [child] the first time an
/// approved doctor account opens the app on this phone (first login, or
/// first launch after approval). See [AccountOnboardingGate].
class DoctorOnboardingGate extends StatelessWidget {
  const DoctorOnboardingGate(
      {super.key,
      required this.store,
      required this.account,
      this.loading = false,
      required this.child});
  final TokenStore store;

  /// See [AccountOnboardingGate.loading].
  final bool loading;

  /// Identifies the doctor (user id, else licence number); null until the
  /// profile has loaded.
  final String? account;
  final Widget child;
  @override
  Widget build(BuildContext context) => AccountOnboardingGate(
      store: store,
      kind: 'doctor',
      account: account,
      loading: loading,
      firstPicture: _picture,
      onboarding: (onDone) => DoctorOnboardingPage(onDone: onDone),
      child: child);
}

/// The Doctor's welcome: free times, visits, open questions. The names are
/// the ones on the Doctor's Home.
class DoctorOnboardingPage extends StatelessWidget {
  const DoctorOnboardingPage({super.key, required this.onDone});
  final VoidCallback onDone;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return RoleWelcomePage(
      picture: _picture,
      title: l.doctorWelcomeTitle,
      body: l.doctorWelcomeBody,
      points: [
        (
          icon: 'availability',
          title: l.doctorWelcomeTimes,
          text: l.doctorWelcomeTimesText
        ),
        (
          icon: 'appointments',
          title: l.doctorWelcomeVisits,
          text: l.doctorWelcomeVisitsText
        ),
        (
          icon: 'questions',
          title: l.doctorWelcomeQuestions,
          text: l.doctorWelcomeQuestionsText
        ),
      ],
      button: l.welcomeStart,
      buttonKey: const ValueKey('doctor-onboarding-finish'),
      onDone: onDone,
    );
  }
}
