// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/patient_widgets.dart';
import 'auth_cubit.dart';
import 'auth_messages.dart';
import 'password_reset_success_page.dart';
import '../../core/widgets/appear.dart';

/// Phase 2 — step 3. The only screen that actually changes the password.
/// On success the backend has already revoked every existing session for
/// the account, so this page never signs the user in — it only moves on to
/// [PasswordResetSuccessPage], which sends them back to an ordinary sign-in
/// form. Once the time for it is over it pops `true`: a new code is needed.
class CreateNewPasswordPage extends StatefulWidget {
  const CreateNewPasswordPage({super.key, required this.auth});
  final AuthCubit auth;
  @override
  State<CreateNewPasswordPage> createState() => _CreateNewPasswordPageState();
}

class _CreateNewPasswordPageState extends State<CreateNewPasswordPage> {
  final password = TextEditingController();
  final confirm = TextEditingController();
  String? localError;
  bool navigated = false;

  @override
  void dispose() {
    password.dispose();
    confirm.dispose();
    super.dispose();
  }

  void submit() {
    if (password.text != confirm.text) {
      setState(() => localError = authL10n(context).authPasswordsDiffer);
      return;
    }
    setState(() => localError = null);
    widget.auth.completePasswordReset(password.text);
  }

  @override
  Widget build(BuildContext context) {
    final l = authL10n(context);
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      appBar: AppBar(title: Text(l.newPasswordScreenTitle)),
      body: SafeArea(
        child: Appear(
            child: BlocConsumer<AuthCubit, AuthState>(
          bloc: widget.auth,
          listenWhen: (_, s) => s is PasswordResetCompleted,
          listener: (context, state) {
            if (state is PasswordResetCompleted && !navigated) {
              navigated = true;
              showPasswordResetSuccess(context, widget.auth);
            }
          },
          builder: (context, state) {
            final busy = state is AuthBusy;
            final ended =
                state is AuthFailure && state.problem == AuthProblem.resetEnded;
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.newPasswordTitle,
                      style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 8),
                  Text(l.newPasswordRule,
                      style: const TextStyle(color: PatientTokens.textSub)),
                  const SizedBox(height: 24),
                  PatientField(
                      label: l.newPasswordLabel,
                      controller: password,
                      hint: l.newPasswordHint,
                      obscureText: true),
                  const SizedBox(height: 17),
                  PatientField(
                      label: l.newPasswordConfirmLabel,
                      controller: confirm,
                      hint: l.newPasswordConfirmHint,
                      obscureText: true),
                  if (localError != null) ...[
                    const SizedBox(height: 12),
                    Text(localError!,
                        style: const TextStyle(color: PatientTokens.danger)),
                  ],
                  if (state is AuthFailure) ...[
                    const SizedBox(height: 12),
                    Text(authFailureText(l, state),
                        style: const TextStyle(color: PatientTokens.danger)),
                  ],
                  const SizedBox(height: 26),
                  SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                          onPressed: busy
                              ? null
                              : ended
                                  ? () => Navigator.of(context).pop(true)
                                  : submit,
                          child: busy
                              ? const SizedBox(
                                  width: 19,
                                  height: 19,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : Text(ended
                                  ? l.otpStartAgain
                                  : l.resetPasswordButton))),
                ],
              ),
            );
          },
        )),
      ),
    );
  }
}
