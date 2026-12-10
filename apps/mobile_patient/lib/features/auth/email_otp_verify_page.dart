// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/patient_widgets.dart';
import 'auth_cubit.dart';

class EmailOtpVerifyPage extends StatefulWidget {
  const EmailOtpVerifyPage(
      {super.key, required this.auth, required this.challenge});
  final AuthCubit auth;
  final EmailChallengeSent challenge;
  @override
  State<EmailOtpVerifyPage> createState() => _EmailOtpVerifyPageState();
}

class _EmailOtpVerifyPageState extends State<EmailOtpVerifyPage> {
  final code = TextEditingController();
  Timer? timer;
  int remaining = 0;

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
    code.dispose();
    super.dispose();
  }

  /// Registration sends the documents ticked on the Create account form;
  /// the server records them when it creates the account.
  void _verify() {
    widget.auth.verifyPatientEmailOtp(
      code.text,
      challengeToken: widget.challenge.challengeToken,
      acceptedDocuments: widget.challenge.acceptedDocuments,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PatientTokens.bg,
      appBar: AppBar(title: const Text('Verify your email')),
      body: SafeArea(
        child: BlocBuilder<AuthCubit, AuthState>(
          bloc: widget.auth,
          builder: (context, state) {
            final busy = state is AuthBusy;
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 28),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Check your inbox',
                        style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 8),
                    const Text(
                        'Enter the six-digit code sent to your email address.',
                        style: TextStyle(color: PatientTokens.textSub)),
                    const SizedBox(height: 24),
                    PatientField(
                        label: 'Verification code',
                        controller: code,
                        hint: '000000',
                        keyboardType: TextInputType.number),
                    const SizedBox(height: 8),
                    Text(
                        remaining > 0
                            ? 'Code expires in ${remaining}s'
                            : 'Code expired. Start again.',
                        style: const TextStyle(
                            fontSize: 12, color: PatientTokens.textSub)),
                    if (widget.challenge.debugOtpCode != null) ...[
                      const SizedBox(height: 16),
                      Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                              color: PatientTokens.warningLight,
                              borderRadius:
                                  BorderRadius.circular(PatientTokens.radius)),
                          child: Text(
                              'Development code: ${widget.challenge.debugOtpCode}',
                              style: const TextStyle(
                                  color: PatientTokens.amberText,
                                  fontWeight: FontWeight.w600))),
                    ],
                    const SizedBox(height: 26),
                    SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                            onPressed: busy ? null : _verify,
                            child: busy
                                ? const SizedBox(
                                    width: 19,
                                    height: 19,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: Colors.white))
                                : const Text('Verify and continue'))),
                    if (state is AuthFailure)
                      Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text((state).message,
                              style: const TextStyle(
                                  color: PatientTokens.danger))),
                  ]),
            );
          },
        ),
      ),
    );
  }
}
