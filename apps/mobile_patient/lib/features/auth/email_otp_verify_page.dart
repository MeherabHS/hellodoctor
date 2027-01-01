// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/kenyan_ring.dart';
import '../../l10n/app_localizations.dart';
import 'auth_cubit.dart';
import 'auth_messages.dart';
import 'auth_scene.dart';
import 'otp_code_field.dart';

/// "Check your email": the six-digit code after sign-up or log in, in the
/// sign-up artwork (approved design, 2026-12-22). Digits fill with rising
/// water; the right code turns everything green before Home opens; a wrong
/// one turns red, shakes, pours out and clears for another try.
class EmailOtpVerifyPage extends StatefulWidget {
  const EmailOtpVerifyPage(
      {super.key, required this.auth, required this.challenge, this.email});
  final AuthCubit auth;
  final EmailChallengeSent challenge;

  /// Where the code went, shown on the screen when known.
  final String? email;
  @override
  State<EmailOtpVerifyPage> createState() => _EmailOtpVerifyPageState();
}

class _EmailOtpVerifyPageState extends State<EmailOtpVerifyPage>
    with AuthWaitCountdown {
  final code = TextEditingController();
  final focus = FocusNode();
  Timer? timer;
  int remaining = 0;

  /// When the code ends: the phone stops the counting while another app is
  /// open, such as the one with the email.
  late DateTime ends;
  void _count(int seconds) {
    remaining = seconds;
    ends = DateTime.now().add(Duration(seconds: seconds));
  }

  OtpLook look = OtpLook.entering;

  /// The last code was wrong; said until the patient types again.
  bool wrong = false;

  /// The server takes three tries for one code.
  late int wrongTries = widget.challenge.wrongTries;
  bool get usedUp => wrongTries >= 3;

  /// A sign-up whose answer was lost: the account may be there already.
  bool maybeMade = false;

  /// Changes when a new code is sent.
  late EmailChallengeSent challenge = widget.challenge;
  bool sentAgain = false;
  final List<Timer> _steps = [];

  @override
  void initState() {
    super.initState();
    _count(challenge.expiresInSeconds);
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final left = (ends.difference(DateTime.now()).inMilliseconds / 1000);
      setState(() => remaining = max(0, min(remaining - 1, left.ceil())));
    });
  }

  void _newCodeSent(EmailChallengeSent sent) {
    code.clear();
    setState(() {
      challenge = sent;
      _count(sent.expiresInSeconds);
      wrongTries = sent.wrongTries;
      wrong = false;
      sentAgain = !sent.reopened;
      look = OtpLook.entering;
    });
    focus.requestFocus();
  }

  @override
  void dispose() {
    timer?.cancel();
    widget.auth.leftCodeScreen();
    for (final t in _steps) {
      t.cancel();
    }
    code.dispose();
    focus.dispose();
    super.dispose();
  }

  bool get _still => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  void _after(int ms, VoidCallback step) =>
      _steps.add(Timer(Duration(milliseconds: _still ? 0 : ms), () {
        if (mounted) step();
      }));

  /// Registration sends the documents ticked on the Create account form;
  /// the server records them when it creates the account.
  void _verify() {
    if (look != OtpLook.entering || usedUp) return;
    if (code.text.length == 6) setState(() => look = OtpLook.checking);
    widget.auth.verifyPatientEmailOtp(
      code.text,
      challengeToken: challenge.challengeToken,
      acceptedDocuments: challenge.acceptedDocuments,
      // The right code: everything turns green, then Home opens.
      onVerified: () async {
        if (!mounted) return;
        setState(() => look = OtpLook.success);
        await Future<void>.delayed(Duration(milliseconds: _still ? 300 : 1000));
      },
    );
  }

  void _onFailure(AuthFailure failure) {
    if (challenge.registration &&
        failure.unanswered &&
        look == OtpLook.checking) {
      maybeMade = true;
    }
    if (failure.problem != AuthProblem.wrongCode) {
      setState(() => look = OtpLook.entering);
      return;
    }
    // A wrong code turns red and shakes, then the water pours out and the
    // boxes clear for another try.
    setState(() {
      look = OtpLook.wrong;
      wrong = true;
      sentAgain = false;
      wrongTries++;
    });
    _after(560, () {
      setState(() => look = OtpLook.draining);
      _after(680, () {
        code.clear();
        setState(() => look = OtpLook.entering);
        focus.requestFocus();
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = authL10n(context);
    return PopScope(
      // Home is about to open: no way back to a used code.
      canPop: look != OtpLook.success,
      child: Scaffold(
        backgroundColor: AuthColors.cream,
        body: BlocConsumer<AuthCubit, AuthState>(
          bloc: widget.auth,
          listener: (_, state) {
            watchWait(state);
            if (state is AuthFailure) _onFailure(state);
            if (state is EmailChallengeSent) _newCodeSent(state);
          },
          builder: (context, state) {
            final (status, statusColor) = _status(l, state);
            return AuthScene(
              name: 'register',
              headerRows: 474,
              overlap: 12,
              topColor: const Color(0xFFFEF6E6),
              sideMargin: 24,
              child: Container(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
                decoration: BoxDecoration(
                    color: AuthColors.cream,
                    borderRadius: BorderRadius.circular(32)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: look == OtpLook.entering
                            ? () => Navigator.of(context).maybePop()
                            : null,
                        style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            minimumSize: const Size(48, 40),
                            foregroundColor: AuthColors.link),
                        icon: const Icon(Icons.arrow_back_rounded, size: 20),
                        label: Text(l.authBack,
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Center(child: _RingBadge(look: look)),
                    const SizedBox(height: 14),
                    Text(l.otpCheckTitle,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontSize: 24,
                            height: 1.2,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -.3,
                            color: AuthColors.title)),
                    const SizedBox(height: 6),
                    _sentTo(l),
                    const SizedBox(height: 22),
                    OtpCodeField(
                      controller: code,
                      focusNode: focus,
                      look: look,
                      semanticsLabel: l.authVerificationCodeLabel,
                      onChanged: (value) {
                        if (wrong && value.isNotEmpty) {
                          setState(() => wrong = false);
                        } else {
                          setState(() {});
                        }
                      },
                      onCompleted: _verify,
                    ),
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(status,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              fontWeight: statusColor == AuthColors.body
                                  ? FontWeight.w500
                                  : FontWeight.w700,
                              color: statusColor)),
                    ),
                    if (challenge.debugOtpCode != null) ...[
                      const SizedBox(height: 14),
                      Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                              color: PatientTokens.warningLight,
                              borderRadius:
                                  BorderRadius.circular(PatientTokens.radius)),
                          child: Text(
                              'Development code: ${challenge.debugOtpCode}',
                              style: const TextStyle(
                                  color: PatientTokens.amberText,
                                  fontWeight: FontWeight.w600))),
                    ],
                    const SizedBox(height: 22),
                    AuthPrimaryButton(
                      label: l.otpVerifyButton,
                      busy: look == OtpLook.checking,
                      // No new try while a server-requested wait runs.
                      onPressed: look == OtpLook.entering &&
                              code.text.length == 6 &&
                              !waiting &&
                              !usedUp &&
                              remaining > 0
                          ? _verify
                          : null,
                    ),
                    const SizedBox(height: 8),
                    _newCode(l, state is AuthBusy),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// "Send a new code", once this one is over: one counter on the screen
  /// (product owner, 2027-01-02). A code whose tries are gone is over at once;
  /// then it counts down while the server would refuse another.
  Widget _newCode(AppLocalizations l, bool busy) {
    if (remaining > 0 && !usedUp) return const SizedBox.shrink();
    final wait = widget.auth.newCodeWait;
    final ready = wait == Duration.zero;
    // After the app was closed a new code needs the password again.
    final startAgain = challenge.reopened && !widget.auth.canSendNewCode;
    return Center(
      child: TextButton(
        key: const ValueKey('otp-new-code'),
        onPressed: ready && !busy && look == OtpLook.entering
            ? startAgain
                ? () => Navigator.of(context).maybePop()
                : widget.auth.sendNewCode
            : null,
        style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            foregroundColor: AuthColors.link,
            disabledForegroundColor: AuthColors.body),
        child: Text(
            !ready
                ? l.otpNewCodeIn(waitTime(wait))
                : startAgain
                    ? l.otpStartAgain
                    : l.otpNewCode,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 14,
                fontWeight: ready ? FontWeight.w700 : FontWeight.w500)),
      ),
    );
  }

  Widget _sentTo(AppLocalizations l) {
    final email = widget.email?.trim();
    const style = TextStyle(fontSize: 14, height: 1.45, color: AuthColors.body);
    if (email == null || email.isEmpty) {
      return Text(l.otpBody, textAlign: TextAlign.center, style: style);
    }
    // The address in bold inside the translated sentence.
    final sentence = l.otpSentTo(email);
    final at = sentence.indexOf(email);
    return Text.rich(
      TextSpan(style: style, children: [
        TextSpan(text: at < 0 ? sentence : sentence.substring(0, at)),
        if (at >= 0)
          TextSpan(
              text: email,
              style: const TextStyle(
                  fontWeight: FontWeight.w800, color: AuthColors.title)),
        if (at >= 0) TextSpan(text: sentence.substring(at + email.length)),
      ]),
      textAlign: TextAlign.center,
    );
  }

  /// The line under the boxes, and its colour.
  (String, Color) _status(AppLocalizations l, AuthState state) {
    if (look == OtpLook.success) {
      return (l.otpVerified, const Color(0xFF1F7A45));
    }
    if (look == OtpLook.checking) return (l.otpChecking, AuthColors.body);
    if (maybeMade) return (l.otpMaybeMade, PatientTokens.danger);
    if (look == OtpLook.wrong || look == OtpLook.draining || wrong) {
      return (
        usedUp ? l.otpUsedUp : l.otpWrong,
        PatientTokens.danger,
      );
    }
    if (usedUp) return (l.otpUsedUp, PatientTokens.danger);
    // A wrong code has its own message above, cleared once the patient
    // types again; any other refusal (a wait, no connection) shows here.
    if (state is AuthFailure && state.problem != AuthProblem.wrongCode) {
      return (
        authFailureText(l, state, remaining: waitRemaining),
        PatientTokens.danger
      );
    }
    if (sentAgain && remaining > challenge.expiresInSeconds - 10) {
      return (l.otpNewCodeSent, const Color(0xFF1F7A45));
    }
    if (challenge.reopened && remaining > challenge.expiresInSeconds - 10) {
      return (l.otpStillWorks, const Color(0xFF1F7A45));
    }
    return (
      remaining > 0
          ? l.otpExpiresThenNew(waitTime(Duration(seconds: remaining)))
          : l.otpExpired,
      AuthColors.body
    );
  }
}

/// The envelope in a Kenyan beadwork ring. Right code: the ring turns
/// green and settles with a small turn, and the envelope becomes a check.
class _RingBadge extends StatelessWidget {
  const _RingBadge({required this.look});
  final OtpLook look;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final ok = look == OtpLook.success;
    final red = look == OtpLook.wrong || look == OtpLook.draining;
    final ring = ok
        ? const Color(0xFF1F7A45)
        : red
            ? const Color(0xCCB42318)
            : const Color(0x8C0A7D5F);
    final speed = Duration(milliseconds: still ? 0 : 300);
    return SizedBox(
      width: 96,
      height: 96,
      child: Stack(alignment: Alignment.center, children: [
        TweenAnimationBuilder<double>(
          key: ValueKey(ok),
          tween: Tween(begin: ok && !still ? -.7 : 0, end: 0),
          duration: Duration(milliseconds: still ? 0 : 900),
          curve: Curves.easeOutCubic,
          builder: (context, turn, child) =>
              Transform.rotate(angle: turn, child: child),
          child: TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: ring),
            duration: speed,
            builder: (context, color, _) => CustomPaint(
                size: const Size.square(96),
                painter: KenyanRingPainter(color ?? ring)),
          ),
        ),
        AnimatedContainer(
          duration: speed,
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: ok
                ? const Color(0xFF1F7A45)
                : red
                    ? const Color(0xFFFBE4E1)
                    : const Color(0xFFDDEFE6),
          ),
          child: AnimatedSwitcher(
            duration: speed,
            child: ok
                ? const Icon(Icons.check_rounded,
                    key: ValueKey('check'), color: Colors.white, size: 28)
                : Icon(Icons.mail_outline_rounded,
                    key: const ValueKey('mail'),
                    color: red ? PatientTokens.danger : AuthColors.link,
                    size: 25),
          ),
        ),
      ]),
    );
  }
}
