// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import '../../core/theme/tokens.dart';
import 'auth_cubit.dart';
import 'auth_messages.dart';
import '../../core/widgets/appear.dart';

/// Shows the success screen above the sign-in screen, which stays underneath
/// so "Continue to sign in" has somewhere to return to (bug audit B1: every
/// route was removed and the patient was stuck on this screen).
void showPasswordResetSuccess(BuildContext context, AuthCubit auth) {
  Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => PasswordResetSuccessPage(auth: auth)),
      (route) => route.isFirst);
}

/// Phase 2 — final screen. Deliberately does not sign the user in: every
/// existing session for the account was revoked when the reset completed,
/// so "Continue to sign in" always lands on the ordinary sign-in form.
class PasswordResetSuccessPage extends StatelessWidget {
  const PasswordResetSuccessPage({super.key, required this.auth});
  final AuthCubit auth;

  void _continue(BuildContext context) {
    auth.restartPasswordReset();
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final l = authL10n(context);
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      body: SafeArea(
        child: Appear(
            child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: const BoxDecoration(
                      color: PatientTokens.primary, shape: BoxShape.circle),
                  child: const Icon(Icons.check_rounded,
                      color: Colors.white, size: 40),
                ),
                const SizedBox(height: 24),
                Text(l.resetDoneTitle,
                    style: Theme.of(context).textTheme.headlineSmall,
                    textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(l.resetDoneBody,
                    style: const TextStyle(color: PatientTokens.textSub),
                    textAlign: TextAlign.center),
                const SizedBox(height: 28),
                SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                        onPressed: () => _continue(context),
                        child: Text(l.resetDoneButton))),
              ],
            ),
          ),
        )),
      ),
    );
  }
}
