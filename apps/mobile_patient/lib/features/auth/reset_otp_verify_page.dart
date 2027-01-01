// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/patient_widgets.dart';
import 'auth_cubit.dart';
import 'auth_messages.dart';
import 'create_new_password_page.dart';
import '../../core/widgets/appear.dart';

/// Phase 2 — step 2 ("Check your email"). Enters the 6-digit code; on
/// success, the backend returns a one-time `reset_authorization` the cubit
/// holds privately, and this screen moves on to
/// [CreateNewPasswordPage] — it never sees or displays that value itself.
class ResetOtpVerifyPage extends StatefulWidget {
  const ResetOtpVerifyPage(
      {super.key, required this.auth, required this.challenge});
  final AuthCubit auth;
  final PasswordResetOtpSent challenge;
  @override
  State<ResetOtpVerifyPage> createState() => _ResetOtpVerifyPageState();
}

class _ResetOtpVerifyPageState extends State<ResetOtpVerifyPage>
    with AuthWaitCountdown {
  final code = TextEditingController();
  Timer? timer;
  int remaining = 0;
  bool navigated = false;

  @override
  void initState() {
    super.initState();
    remaining = widget.challenge.expiresInSeconds;
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (remaining <= 1) {
        timer?.cancel();
        setState(() => remaining = 0);
      } else {
        setState(() => remaining--);
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    widget.auth.leftCodeScreen();
    code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = authL10n(context);
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      appBar: AppBar(title: Text(l.resetOtpScreenTitle)),
      body: SafeArea(
        child: Appear(
            child: BlocConsumer<AuthCubit, AuthState>(
          bloc: widget.auth,
          listenWhen: (_, s) => s is PasswordResetVerified || s is AuthFailure,
          listener: (context, state) {
            watchWait(state);
            if (state is PasswordResetVerified && !navigated) {
              navigated = true;
              final navigator = Navigator.of(context);
              navigator
                  .push(MaterialPageRoute<bool>(
                      builder: (_) => CreateNewPasswordPage(auth: widget.auth)))
                  .then((startAgain) {
                navigated = false;
                if (startAgain == true && mounted) navigator.pop();
              });
            }
          },
          builder: (context, state) {
            final busy = state is AuthBusy;
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.resetOtpTitle,
                      style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 8),
                  Text(l.resetOtpBody(widget.challenge.email),
                      style: const TextStyle(color: PatientTokens.textSub)),
                  const SizedBox(height: 24),
                  PatientField(
                      label: l.authVerificationCodeLabel,
                      controller: code,
                      hint: '000000',
                      keyboardType: TextInputType.number),
                  const SizedBox(height: 8),
                  Text(
                      remaining > 0
                          ? l.otpExpiresIn(
                              waitTime(Duration(seconds: remaining)))
                          : l.resetOtpMayHaveExpired,
                      style: const TextStyle(
                          fontSize: 12, color: PatientTokens.textSub)),
                  if (state is AuthFailure) ...[
                    const SizedBox(height: 12),
                    Text(authFailureText(l, state, remaining: waitRemaining),
                        style: const TextStyle(color: PatientTokens.danger)),
                  ],
                  const SizedBox(height: 26),
                  SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                          // No new try while a server-requested wait
                          // runs.
                          onPressed: busy || waiting
                              ? null
                              : () =>
                                  widget.auth.verifyPasswordResetOtp(code.text),
                          child: busy
                              ? const SizedBox(
                                  width: 19,
                                  height: 19,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : Text(l.resetOtpVerifyButton))),
                  const SizedBox(height: 16),
                  Center(
                    child: TextButton(
                      onPressed:
                          busy ? null : () => Navigator.of(context).pop(),
                      child: Text(l.resetOtpStartOver),
                    ),
                  ),
                ],
              ),
            );
          },
        )),
      ),
    );
  }
}
