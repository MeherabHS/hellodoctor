// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/legal/legal_links.dart';
import '../../core/media/first_photo.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/birth_date_picker.dart';
import '../../core/widgets/onboarding_language_switch.dart';
import '../../core/widgets/patient_widgets.dart';
import '../../core/widgets/photo_review.dart';
import '../../core/validation/person_name.dart';
import '../../core/validation/programme_counties.dart';
import 'auth_cubit.dart';
import 'auth_messages.dart';
import 'auth_scene.dart';
import 'code_step.dart';
import 'create_new_password_page.dart';
import 'email_otp_verify_page.dart';
import 'first_photo_step.dart';
import 'forgot_password_page.dart';
import 'registration_legal_section.dart';
import 'reset_otp_verify_page.dart';

class AuthEntryPage extends StatefulWidget {
  const AuthEntryPage({super.key, required this.auth, this.onOpenPage});
  final AuthCubit auth;

  /// Replaces the browser launch for a legal page (tests).
  final void Function(LegalWebPage page)? onOpenPage;
  @override
  State<AuthEntryPage> createState() => _AuthEntryPageState();
}

class _AuthEntryPageState extends State<AuthEntryPage> with AuthWaitCountdown {
  bool register = false, navigated = false, _obscure = true;

  /// Sign-up step: 1 the profile picture (product owner, 2027-01-02),
  /// 2 "Tell us about you", 3 "Almost there!".
  int step = 1;
  ReviewedPhoto? photo;
  final email = TextEditingController();
  final phone = TextEditingController();
  final password = TextEditingController();
  final confirmPassword = TextEditingController();
  final fullName = TextEditingController();
  final dateOfBirth = TextEditingController();
  final address = TextEditingController();

  /// Both are chosen by the patient; nothing is set beforehand (product
  /// owner, 2027-01-02), so that nobody is counted as what they did not say.
  String? gender, county;

  /// Patient documents ticked on the Create account form (loaded when the
  /// form opens). Null while loading or after a failed load.
  List<PatientLegalDocument>? legalDocuments;
  String? legalLoadError, formError;

  /// [PatientLegalDocument.key]s (type and version) of the ticked documents.
  final Set<String> accepted = {};

  @override
  void initState() {
    super.initState();
    waitPerAccount(email);
    final step = widget.auth.takeCodeStep();
    if (step == null) return;
    email.text = step.email;
    navigated = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reopen(step);
    });
  }

  /// Back on the code screen that was open when the app was closed.
  Future<void> _reopen(CodeStep step) async {
    final navigator = Navigator.of(context);
    Future<void> show(Widget page) =>
        navigator.push<void>(MaterialPageRoute(builder: (_) => page));
    final newPassword = step.kind == CodeStepKind.newPassword;
    if (newPassword || step.kind == CodeStepKind.reset) {
      navigated = false;
      unawaited(show(ForgotPasswordPage(auth: widget.auth, email: step.email)));
      await show(newPassword
          ? CreateNewPasswordPage(auth: widget.auth)
          : ResetOtpVerifyPage(
              auth: widget.auth,
              challenge: PasswordResetOtpSent(
                  email: step.email, expiresInSeconds: step.secondsLeft)));
      return;
    }
    if (step.kind == CodeStepKind.signUp) _openRegister();
    await show(EmailOtpVerifyPage(
        auth: widget.auth,
        challenge: AuthCubit.challengeOf(step),
        email: step.email));
    _returnedFromCode();
  }

  Future<void> _loadLegalDocuments() async {
    final unavailable = authL10n(context).signUpLegalLoadError;
    setState(() => legalLoadError = null);
    String? problem;
    List<PatientLegalDocument>? docs;
    try {
      final response = await widget.auth.api.get('/legal/documents');
      docs = patientLegalDocuments(response.data['data']);
      if (docs.isEmpty) {
        docs = null;
        problem = unavailable;
      }
    } on ApiException {
      problem = unavailable;
    } catch (_) {
      problem = unavailable;
    }
    if (!mounted) return;
    setState(() {
      legalDocuments = docs;
      legalLoadError = problem;
    });
  }

  void _openRegister() {
    setState(() {
      register = true;
      step = 1;
      formError = null;
    });
    if (legalDocuments == null) _loadLegalDocuments();
  }

  /// Back from the code screen. The server refuses a document version that
  /// is no longer current, so reload: a newer version shows unticked.
  void _returnedFromCode() {
    navigated = false;
    if (mounted && register) _loadLegalDocuments();
  }

  void _openLogin() {
    unawaited(FirstPhoto.current?.left());
    setState(() {
      register = false;
      photo = null;
      formError = null;
    });
  }

  /// Step 2's fields, checked before step 3 opens (the server re-checks).
  String? _aboutProblem() {
    final name = fullName.text.trim(), home = address.text.trim();
    final problem = name.isEmpty
        ? AuthProblem.fullNameRequired
        : !isPersonName(name)
            ? AuthProblem.notAName
            : dateOfBirth.text.trim().isEmpty
                ? AuthProblem.dateOfBirthRequired
                : gender == null
                    ? AuthProblem.genderRequired
                    : county == null
                        ? AuthProblem.countyRequired
                        : home.isEmpty
                            ? AuthProblem.addressRequired
                            : home.length < 3 || home.length > 300
                                ? AuthProblem.addressLength
                                : null;
    return problem == null ? null : authProblemText(authL10n(context), problem);
  }

  void _continue() {
    final problem = _aboutProblem();
    setState(() {
      formError = problem;
      if (problem == null) step = 3;
    });
    // The documents are on step 3: an answer lost on the way is asked again.
    if (problem == null && legalLoadError != null) _loadLegalDocuments();
  }

  void _backAStep() {
    setState(() {
      step--;
      formError = null;
    });
  }

  /// The password typed a second time must match (the server only gets one).
  String? _confirmProblem() {
    final l = authL10n(context);
    if (confirmPassword.text.isEmpty) return l.signUpConfirmMissing;
    if (confirmPassword.text != password.text) return l.authPasswordsDiffer;
    return null;
  }

  /// Why the ticks block sign-up, or null when every document is ticked.
  String? _legalProblem() {
    final docs = legalDocuments;
    final l = authL10n(context);
    if (docs == null) return l.signUpLegalUnavailable;
    if (docs.any((d) => !accepted.contains(d.key))) {
      return l.signUpTickDocuments;
    }
    return null;
  }

  @override
  void dispose() {
    email.dispose();
    phone.dispose();
    password.dispose();
    confirmPassword.dispose();
    fullName.dispose();
    dateOfBirth.dispose();
    address.dispose();
    super.dispose();
  }

  /// Which form the last server request came from, so its failure shows only
  /// on that form (bug audit B11: a sign-in error appeared on sign-up).
  bool? requestFromRegister;

  void submit() {
    requestFromRegister = register;
    if (register) {
      // Field errors come first (the cubit reports them), then the password
      // confirmation, then the ticks.
      final fieldError = registrationFieldProblem(
          fullName: fullName.text,
          phone: phone.text,
          email: email.text,
          dateOfBirth: dateOfBirth.text,
          residentialAddress: address.text,
          password: password.text);
      final problem =
          fieldError == null ? _confirmProblem() ?? _legalProblem() : null;
      setState(() => formError = problem);
      if (problem != null) return;
      final docs = legalDocuments ?? const <PatientLegalDocument>[];
      unawaited(FirstPhoto.current?.belongsTo(email.text));
      widget.auth.requestPatientRegistration(
          email.text, phone.text, password.text,
          fullName: fullName.text,
          dateOfBirth: dateOfBirth.text,
          gender: gender!,
          county: county!,
          residentialAddress: address.text,
          acceptedDocuments: [for (final d in docs) d.acceptance]);
    } else {
      widget.auth.requestPatientLogin(email.text, password.text);
    }
  }

  Future<void> pickDate() async {
    final picked = await pickBirthDate(context, chosen: dateOfBirth.text);
    if (picked == null || !mounted) return;
    setState(() {
      if (birthDateNotChosen(picked)) {
        formError = authL10n(context).authSelectDateOfBirth;
      } else {
        formError = null;
        dateOfBirth.text = birthDateText(picked);
      }
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
      // Sign-up is a scene of this screen, not a route: the phone's back
      // goes back a step, then to log in, instead of closing the app.
      canPop: !register,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !register) return;
        if (step > 1) {
          _backAStep();
        } else {
          _openLogin();
        }
      },
      child: Scaffold(
        backgroundColor: register ? AuthColors.cream : const Color(0xFFCFE9DD),
        body: BlocConsumer<AuthCubit, AuthState>(
            bloc: widget.auth,
            listenWhen: (_, s) => s is! AuthBusy,
            listener: (context, state) {
              watchWait(state);
              if (state is EmailChallengeSent && !navigated) {
                navigated = true;
                Navigator.of(context)
                    .push(MaterialPageRoute(
                        builder: (_) => EmailOtpVerifyPage(
                            auth: widget.auth,
                            challenge: state,
                            email: email.text)))
                    .then((_) => _returnedFromCode());
              }
            },
            builder: (context, state) {
              final busy = state is AuthBusy;
              final error = formError ??
                  (state is AuthFailure &&
                          requestFromRegister == register &&
                          !(state.retryAt != null && otherAccount)
                      ? authFailureText(authL10n(context), state,
                          remaining: waitRemaining)
                      : null);
              return register
                  // Step 2 shows only its own checks; a server reply
                  // belongs to step 3, where its fields are.
                  ? _registerScene(context, busy, step == 3 ? error : formError)
                  : _loginScene(context, busy, error,
                      note: state is SignedOut && state.notice != null
                          ? authL10n(context).authSignedOutUnconfirmed
                          : null);
            }),
      ));

  Widget _eye() => IconButton(
      onPressed: () => setState(() => _obscure = !_obscure),
      tooltip: _obscure
          ? authL10n(context).authShowPassword
          : authL10n(context).authHidePassword,
      icon: Icon(
          _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
          size: 21,
          color: AuthColors.body));

  Widget _error(String? message) => message == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(message,
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: PatientTokens.danger)));

  /// A neutral note (not an error), e.g. after a sign-out the server could
  /// not confirm (bug audit B14: that notice was never shown).
  Widget _note(String? message) => message == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(message,
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: PatientTokens.textSub)));

  /// "Welcome back": frosted glass card over the clinic scene.
  Widget _loginScene(BuildContext context, bool busy, String? error,
      {String? note}) {
    final l = authL10n(context);
    return AuthScene(
      name: 'login',
      headerRows: 548,
      topColor: const Color(0xFFB9E6ED),
      // Premium layer L2 (2026-12-22): frosted glass over the clinic scene,
      // brighter at the top edge. The scene behind the card is already a
      // blurred picture, so nothing is blurred live while typing.
      child: Container(
        padding: const EdgeInsets.fromLTRB(22, 26, 22, 22),
        decoration: BoxDecoration(
            gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.white.withValues(alpha: .74),
                  Colors.white.withValues(alpha: .56),
                ],
                stops: const [
                  0,
                  .45
                ]),
            borderRadius: BorderRadius.circular(36),
            border: Border.all(
                color: Colors.white.withValues(alpha: .9), width: 1.5)),
        child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(l.signInWelcome,
                            style: const TextStyle(
                                fontSize: 30,
                                height: 1.15,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -.4,
                                color: AuthColors.title)),
                      ),
                      // L1: switch language before having an account, as
                      // on the welcome tour.
                      SizedBox(
                        width: 80,
                        height: 30,
                        child: OnboardingLanguageSwitch(
                            fill: Colors.white.withValues(alpha: .8),
                            active: PatientTokens.primary,
                            text: AuthColors.title,
                            fontSize: 13.5),
                      ),
                    ]),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(l.signInSubtitle,
                    style:
                        const TextStyle(fontSize: 14, color: AuthColors.body)),
              ),
              const SizedBox(height: 22),
              PatientField(
                  label: l.authEmailLabel,
                  controller: email,
                  hint: 'you@example.com',
                  keyboardType: TextInputType.emailAddress,
                  labelIcon: Icons.mail_outline_rounded,
                  labelColor: AuthColors.label,
                  fillColor: Colors.white.withValues(alpha: .62),
                  borderColor: Colors.white,
                  borderRadius: 18),
              const SizedBox(height: 16),
              PatientField(
                  label: l.authPasswordLabel,
                  controller: password,
                  hint: l.signInPasswordHint,
                  obscureText: _obscure,
                  suffixIcon: _eye(),
                  labelIcon: Icons.lock_outline_rounded,
                  labelColor: AuthColors.label,
                  fillColor: Colors.white.withValues(alpha: .62),
                  borderColor: Colors.white,
                  borderRadius: 18),
              Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                      onPressed: busy
                          ? null
                          : () => Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) =>
                                  ForgotPasswordPage(auth: widget.auth))),
                      child: Text(l.signInForgotPassword,
                          style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: AuthColors.link,
                              decoration: TextDecoration.underline,
                              decorationColor: AuthColors.link)))),
              _error(error),
              _note(error == null ? note : null),
              const SizedBox(height: 12),
              AuthPrimaryButton(
                  label: l.signInButton,
                  icon: Icons.login_rounded,
                  busy: busy,
                  gradient: const [
                    AuthColors.buttonTop,
                    AuthColors.buttonBottom
                  ],
                  // No new try while a server-requested wait runs.
                  onPressed: busy || waiting ? null : submit),
              const SizedBox(height: 18),
              Row(children: [
                const SizedBox(
                    width: 16, child: Divider(color: Color(0x66406058))),
                const SizedBox(width: 8),
                Expanded(
                  child: Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(l.signInNewHere,
                            style: const TextStyle(
                                fontSize: 12.5, color: AuthColors.body)),
                        GestureDetector(
                            onTap: busy ? null : _openRegister,
                            child: Text(l.signInCreateAccount,
                                style: const TextStyle(
                                    fontSize: 12.5,
                                    color: AuthColors.link,
                                    fontWeight: FontWeight.w800,
                                    decoration: TextDecoration.underline,
                                    decorationColor: AuthColors.link))),
                      ]),
                ),
                const SizedBox(width: 8),
                const SizedBox(
                    width: 16, child: Divider(color: Color(0x66406058))),
              ]),
            ]),
      ),
    );
  }

  /// The choices side by side: one tap instead of opening a list.
  Widget _choice(String name, List<(String, String)> options, String? chosen,
          ValueChanged<String>? onChosen) =>
      Row(
        children: [
          for (final (value, label) in options) ...[
            if (value != options.first.$1) const SizedBox(width: 8),
            Expanded(
                child: _option('$name-$value', label, chosen == value,
                    onChosen == null ? null : () => onChosen(value))),
          ],
        ],
      );

  Widget _option(String key, String label, bool selected, VoidCallback? onTap) {
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        key: ValueKey(key),
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? AuthColors.link
                : Colors.white.withValues(alpha: .55),
            border: Border.all(
              color: selected ? AuthColors.link : AuthColors.fieldBorder,
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : AuthColors.title,
            ),
          ),
        ),
      ),
    );
  }

  Widget _choiceLabel(IconData icon, String label) => Row(children: [
        Icon(icon, size: 19, color: AuthColors.title),
        const SizedBox(width: 8),
        Text.rich(
            TextSpan(text: label, children: const [
              TextSpan(
                  text: ' *',
                  style: TextStyle(
                      color: PatientTokens.danger,
                      fontWeight: FontWeight.w800)),
            ]),
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AuthColors.title)),
      ]);

  /// Sign-up in two short steps on a cream card over the countryside scene
  /// (approved design, 2026-12-22): "Tell us about you" (name, date of
  /// birth, gender, county, address), then "Almost there!" (phone, email, password,
  /// terms). The account details sit next to Create account, so a server
  /// reply about them shows where it can be fixed. Nothing typed is lost
  /// between the steps, and one request is sent after step 3, as before.
  /// Every field is required and marked *.
  Widget _registerScene(BuildContext context, bool busy, String? error) {
    final l = authL10n(context);
    final first = step == 1, about = step == 2;
    PatientField f(
            String label, TextEditingController c, String hint, IconData icon,
            {TextInputType? type,
            bool obscure = false,
            bool readOnly = false,
            int? maxLength,
            VoidCallback? onTap,
            Widget? suffix}) =>
        PatientField(
            label: label,
            requiredMark: true,
            controller: c,
            hint: hint,
            keyboardType: type,
            obscureText: obscure,
            readOnly: readOnly,
            maxLength: maxLength,
            onTap: onTap,
            suffixIcon: suffix,
            labelIcon: icon,
            labelColor: AuthColors.title,
            fillColor: Colors.white.withValues(alpha: .55),
            borderColor: AuthColors.fieldBorder,
            borderRadius: 14,
            floatingLabel: true);
    const note = TextStyle(fontSize: 12, height: 1.4, color: AuthColors.body);
    return AuthScene(
      name: 'register',
      headerRows: 474,
      overlap: 12,
      topColor: const Color(0xFFFEF6E6),
      sideMargin: 24,
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
        decoration: BoxDecoration(
            color: AuthColors.cream, borderRadius: BorderRadius.circular(32)),
        child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextButton.icon(
                key: ValueKey(first
                    ? 'register-back-to-login'
                    : about
                        ? 'register-back-to-photo'
                        : 'register-back-to-about'),
                onPressed: busy
                    ? null
                    : first
                        ? _openLogin
                        : _backAStep,
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    minimumSize: const Size(48, 40),
                    foregroundColor: AuthColors.link),
                icon: const Icon(Icons.arrow_back_rounded, size: 20),
                label: Text(first ? l.authBackToLogin : l.authBack,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(height: 6),
              Text(l.signUpStepOf(step),
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: AuthColors.link)),
              const SizedBox(height: 8),
              ExcludeSemantics(
                child: Row(children: [
                  for (var i = 1; i <= 3; i++) ...[
                    if (i > 1) const SizedBox(width: 6),
                    Expanded(
                      child: Container(
                        height: 4,
                        decoration: BoxDecoration(
                            color: i <= step
                                ? AuthColors.link
                                : AuthColors.fieldBorder,
                            borderRadius: BorderRadius.circular(2)),
                      ),
                    ),
                  ],
                ]),
              ),
              const SizedBox(height: 16),
              Text(
                  first
                      ? l.signUpPhotoTitle
                      : about
                          ? l.signUpAboutTitle
                          : l.signUpAccountTitle,
                  style: const TextStyle(
                      fontSize: 24,
                      height: 1.2,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -.3,
                      color: AuthColors.title)),
              const SizedBox(height: 6),
              Text(
                  first
                      ? l.signUpPhotoBody
                      : about
                          ? l.signUpAboutBody
                          : l.signUpAccountBody,
                  style: const TextStyle(
                      fontSize: 14, height: 1.45, color: AuthColors.body)),
              const SizedBox(height: 20),
              if (first)
                FirstPhotoStep(
                    api: widget.auth.api,
                    photo: photo,
                    onPhoto: (value) => setState(() => photo = value),
                    onNext: () => setState(() => step = 2))
              else if (about) ...[
                f(l.authFullNameLabel, fullName, l.signUpFullNameHint,
                    Icons.person_outline_rounded,
                    maxLength: 120),
                const SizedBox(height: 14),
                f(l.authDateOfBirthLabel, dateOfBirth, 'YYYY-MM-DD',
                    Icons.cake_outlined,
                    readOnly: true,
                    onTap: pickDate,
                    suffix:
                        const Icon(Icons.calendar_today_outlined, size: 18)),
                const SizedBox(height: 14),
                _choiceLabel(Icons.wc_rounded, l.authGenderLabel),
                const SizedBox(height: 8),
                _choice(
                    'gender',
                    [
                      ('FEMALE', l.genderFemale),
                      ('MALE', l.genderMale),
                      ('OTHER', l.genderOther),
                    ],
                    gender,
                    busy ? null : (value) => setState(() => gender = value)),
                const SizedBox(height: 14),
                _choiceLabel(Icons.location_on_outlined, l.profileCounty),
                const SizedBox(height: 8),
                _choice(
                    'county',
                    [for (final name in programmeCounties) (name, name)],
                    county,
                    busy ? null : (value) => setState(() => county = value)),
                const SizedBox(height: 14),
                f(l.profileAddress, address, l.signUpAddressHint,
                    Icons.home_outlined,
                    type: TextInputType.streetAddress),
                _error(error),
                const SizedBox(height: 24),
                AuthPrimaryButton(
                    key: const ValueKey('register-continue'),
                    label: l.continueButton,
                    trailingIcon: Icons.arrow_forward_rounded,
                    busy: false,
                    onPressed: busy ? null : _continue),
              ] else ...[
                f(l.authPhoneNumberLabel, phone, '07XX XXX XXX',
                    Icons.phone_outlined,
                    type: TextInputType.phone),
                const SizedBox(height: 14),
                f(l.authEmailLabel, email, 'you@example.com',
                    Icons.mail_outline_rounded,
                    type: TextInputType.emailAddress),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(l.signUpEmailNote, style: note),
                ),
                const SizedBox(height: 14),
                f(l.signUpPasswordLabel, password, l.signUpPasswordHint,
                    Icons.lock_outline_rounded,
                    obscure: _obscure, suffix: _eye()),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(l.signUpPasswordRule,
                      style: note.copyWith(fontSize: 11.5)),
                ),
                const SizedBox(height: 14),
                f(l.signUpConfirmLabel, confirmPassword, l.signUpConfirmHint,
                    Icons.lock_outline_rounded,
                    obscure: _obscure, suffix: _eye()),
                const SizedBox(height: 18),
                RegistrationLegalSection(
                  documents: legalDocuments,
                  loadError: legalLoadError,
                  accepted: accepted,
                  enabled: !busy,
                  onChanged: (key, value) => setState(() {
                    if (value) {
                      accepted.add(key);
                    } else {
                      accepted.remove(key);
                    }
                    formError = null;
                  }),
                  onRetry: _loadLegalDocuments,
                  onOpenPage: widget.onOpenPage,
                ),
                _error(error),
                const SizedBox(height: 22),
                AuthPrimaryButton(
                    label: l.signUpButton,
                    icon: Icons.person_add_alt_1_outlined,
                    busy: busy,
                    // No new try while a server-requested wait runs.
                    onPressed: busy || waiting ? null : submit),
              ],
              const SizedBox(height: 14),
              Center(
                  child: Wrap(alignment: WrapAlignment.center, children: [
                Text(l.signUpHaveAccount,
                    style:
                        const TextStyle(fontSize: 13, color: AuthColors.body)),
                GestureDetector(
                    onTap: busy ? null : _openLogin,
                    child: Text(l.signInButton,
                        style: const TextStyle(
                            fontSize: 13,
                            color: AuthColors.link,
                            fontWeight: FontWeight.w800)))
              ])),
            ]),
      ),
    );
  }
}
