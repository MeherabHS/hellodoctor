// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../app.dart';
import '../../core/legal/legal_links.dart';
import '../../core/media/first_photo.dart';
import '../../core/theme/tokens.dart';
import '../../core/validation/kenya_phone.dart';
import '../../core/validation/person_name.dart';
import '../../core/widgets/afya_auth_widgets.dart';
import '../../core/widgets/birth_date_picker.dart';
import '../../core/widgets/photo_review.dart';
import '../../core/network/api_client.dart';
import '../peer/peer_repository.dart';
import 'auth_cubit.dart';
import 'code_step.dart';
import 'create_new_password_page.dart';
import 'first_photo_step.dart';
import 'forgot_password_page.dart';
import 'reset_otp_verify_page.dart';
import 'role_choice.dart';
import 'sign_up_steps.dart';
import '../../core/widgets/motion.dart';

/// Signed-out entry screen and the Peer Navigator application form, built to
/// `docs/design/afyamkononi-doctor-welcome-reference.png` and
/// `docs/design/afyamkononi-peer-registration-reference.png`. The two staff
/// badges that choose the role are [RoleChoice] (product owner, 2026-12-26).

const _wordmark = Color(0xFF0E4A4A);

/// Mark, wordmark and the "Prevent · Test · Treat · Stay Healthy" line.
class AfyaBrandLockup extends StatelessWidget {
  const AfyaBrandLockup({super.key, this.scale = 1});
  final double scale;
  @override
  Widget build(BuildContext context) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        AfyaLogoMark(size: 74 * scale),
        SizedBox(width: 8 * scale),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('AfyaMkononi',
              style: TextStyle(
                  fontSize: 34 * scale,
                  height: 1.05,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                  color: _wordmark)),
          Text('Prevent  ·  Test  ·  Treat  ·  Stay Healthy',
              style: TextStyle(
                  fontSize: 11.5 * scale,
                  fontWeight: FontWeight.w600,
                  color: _wordmark)),
        ])
      ]));
}

class _Wave extends StatelessWidget {
  const _Wave();
  @override
  Widget build(BuildContext context) =>
      Image.asset('assets/auth/wave_footer.webp',
          width: double.infinity,
          height: 40,
          fit: BoxFit.fill,
          excludeFromSemantics: true);
}

class WelcomePage extends StatefulWidget {
  const WelcomePage({super.key, required this.auth});
  final AuthCubit auth;
  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  AuthCubit get auth => widget.auth;

  @override
  void initState() {
    super.initState();
    final step = auth.takeCodeStep();
    if (step == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reopen(step);
    });
  }

  /// Back on the code screen that was open when the app was closed.
  void _reopen(CodeStep step) {
    final navigator = Navigator.of(context);
    void show(Widget page) =>
        navigator.push<void>(MaterialPageRoute(builder: (_) => page));
    show(LoginPage(auth: auth));
    final newPassword = step.kind == CodeStepKind.newPassword;
    if (!newPassword && step.kind != CodeStepKind.reset) return;
    show(ForgotPasswordPage(auth: auth, email: step.email));
    show(newPassword
        ? CreateNewPasswordPage(auth: auth)
        : ResetOtpVerifyPage(
            auth: auth,
            challenge: PasswordResetOtpSent(
                email: step.email, expiresInSeconds: step.secondsLeft)));
  }

  void _open(BuildContext context, Widget page) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: DoctorTokens.screen,
      body: SafeArea(
          bottom: false,
          child: LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                  child: Appear(
                      child: ConstrainedBox(
                          constraints: BoxConstraints(minHeight: box.maxHeight),
                          child: Center(
                              child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 460),
                                  child: Column(children: [
                                    const SizedBox(height: 26),
                                    const Padding(
                                        padding: EdgeInsets.symmetric(
                                            horizontal: 48),
                                        child: AfyaBrandLockup()),
                                    const SizedBox(height: 30),
                                    AspectRatio(
                                        aspectRatio: 827 / 520,
                                        child: Image.asset(
                                            'assets/auth/welcome_scene.webp',
                                            fit: BoxFit.cover,
                                            excludeFromSemantics: true)),
                                    const SizedBox(height: 8),
                                    const Text('Welcome, Team',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                            fontSize: 34,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: -0.5,
                                            color: DoctorTokens.navy)),
                                    const SizedBox(height: 6),
                                    const Padding(
                                        padding: EdgeInsets.symmetric(
                                            horizontal: 44),
                                        child: Text(
                                            'Join AfyaMkononi’s team to provide care, support and services to our patients.',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                                fontSize: 17,
                                                height: 1.3,
                                                color: DoctorTokens.slate))),
                                    const SizedBox(height: 18),
                                    Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 18),
                                        child: RoleChoice(
                                            onDoctor: () => _open(context,
                                                RegistrationPage(auth: auth)),
                                            onPeer: () => _open(
                                                context,
                                                PeerRegistrationPage(
                                                    repo: PeerRepository(
                                                        auth.api))))),
                                    const SizedBox(height: 14),
                                    const Padding(
                                        padding: EdgeInsets.symmetric(
                                            horizontal: 30),
                                        child: Divider(
                                            height: 1,
                                            color: DoctorTokens.fieldBorder)),
                                    const SizedBox(height: 12),
                                    const Text('Already have an account?',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                            fontSize: 14,
                                            color: DoctorTokens.fieldText)),
                                    const SizedBox(height: 10),
                                    Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 23),
                                        child: AfyaPrimaryButton(
                                            label: 'Sign In',
                                            onPressed: () => _open(context,
                                                LoginPage(auth: auth)))),
                                    BlocBuilder<AuthCubit, AuthState>(
                                        bloc: auth,
                                        builder: (_, s) => s is SignedOut &&
                                                s.notice != null
                                            ? Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 24),
                                                child: AfyaFormError(s.notice!))
                                            : const SizedBox.shrink()),
                                    const SizedBox(height: 14),
                                    const _Wave(),
                                  ])))))))));
}

/// Kenya's 47 counties, used as the required location list. Whether location
/// should be finer than county is an open product decision.
const kenyaCounties = [
  'Baringo',
  'Bomet',
  'Bungoma',
  'Busia',
  'Elgeyo-Marakwet',
  'Embu',
  'Garissa',
  'Homa Bay',
  'Isiolo',
  'Kajiado',
  'Kakamega',
  'Kericho',
  'Kiambu',
  'Kilifi',
  'Kirinyaga',
  'Kisii',
  'Kisumu',
  'Kitui',
  'Kwale',
  'Laikipia',
  'Lamu',
  'Machakos',
  'Makueni',
  'Mandera',
  'Marsabit',
  'Meru',
  'Migori',
  'Mombasa',
  'Murang’a',
  'Nairobi',
  'Nakuru',
  'Nandi',
  'Narok',
  'Nyamira',
  'Nyandarua',
  'Nyeri',
  'Samburu',
  'Siaya',
  'Taita-Taveta',
  'Tana River',
  'Tharaka-Nithi',
  'Trans Nzoia',
  'Turkana',
  'Uasin Gishu',
  'Vihiga',
  'Wajir',
  'West Pokot',
];

/// The Peer Navigator application form.
///
/// Sends one application to `POST /auth/peer/register`; an Admin approves it
/// before the account can be used. It asks for no KMPDC number, licence,
/// specialty or any other clinical credential, by design.
class PeerRegistrationPage extends StatefulWidget {
  const PeerRegistrationPage({super.key, required this.repo, this.onOpenPage});

  /// Replaces the browser launch for a legal page (tests).
  final void Function(LegalWebPage page)? onOpenPage;

  /// Peer sign-up and the three Peer documents (Terms, Privacy Notice,
  /// Confidentiality, Conduct & Safeguarding Agreement).
  final PeerRepository repo;
  @override
  State<PeerRegistrationPage> createState() => _PeerRegistrationState();
}

class _PeerRegistrationState extends State<PeerRegistrationPage> {
  final name = TextEditingController(),
      email = TextEditingController(),
      phone = TextEditingController(),
      birthDateShown = TextEditingController(),
      password = TextEditingController(),
      confirm = TextEditingController(),
      facility = TextEditingController();
  String? location, error;

  /// As the server wants it (2001-06-15); [birthDateShown] is for reading.
  String birthDate = '';
  bool agreed = false, hide = true, hideConfirm = true, checked = false;
  bool busy = false;
  List<Map<String, dynamic>>? documents;
  bool documentsFailed = false;

  /// Three screens like the Patient sign-up (product owner, 2026-12-23 and
  /// 2027-01-02): 1 the profile picture, 2 the account, 3 the location,
  /// organization and documents. Nothing typed is lost between them, and one
  /// request is sent after step 3.
  int _step = 1;
  ReviewedPhoto? _photo;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _loadDocuments();
  }

  /// Asked for again after a failure, by "Retry" and by "Register": once they
  /// were missing at the start, only leaving the form brought them (edge
  /// cases 2027-01-01, EC-14).
  Future<void> _loadDocuments() async {
    setState(() => documentsFailed = false);
    List<Map<String, dynamic>>? docs;
    try {
      docs = await widget.repo.peerDocuments();
    } catch (_) {/* shown below */}
    if (!mounted) return;
    setState(() {
      if (docs != null && docs.length >= 3) {
        documents = docs;
      } else {
        documentsFailed = true;
      }
    });
  }

  /// The server's versioned text, with its full public version on
  /// afyamkononi.app linked right under it (same as the Doctor form).
  void _readDocument(Map<String, dynamic> doc) => showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
              title: Text(doc['title']?.toString() ?? 'Document'),
              content: SingleChildScrollView(
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(doc['body']?.toString() ?? ''),
                    const SizedBox(height: 14),
                    LegalWebLinks(
                        pages: legalWebPagesFor(
                            doc['document_type']?.toString() ?? ''),
                        color: DoctorTokens.primary,
                        onOpen: widget.onOpenPage),
                  ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('Close'))
              ]));

  @override
  void dispose() {
    for (final c in [
      name,
      email,
      phone,
      birthDateShown,
      password,
      confirm,
      facility
    ]) {
      c.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  /// Step 2's fields, checked before step 3 opens.
  String? _validateAccount() {
    if (name.text.trim().isEmpty) return 'Enter your full name.';
    if (!isPersonName(name.text)) return personNameProblem;
    final mail = email.text.trim();
    if (!mail.contains('@') || !mail.contains('.')) {
      return 'Enter a valid email address.';
    }
    if (newAccountPhone(phone.text, staff: true) == null) {
      return 'Enter a Kenyan phone number, e.g. 0712 345 678.';
    }
    final birthProblem = birthDateProblem(birthDate);
    if (birthProblem != null) return birthProblem;
    final p = password.text;
    if (p.length < 8 ||
        !p.contains(RegExp(r'[A-Z]')) ||
        !p.contains(RegExp(r'[a-z]')) ||
        !p.contains(RegExp(r'[0-9]')) ||
        !p.contains(RegExp(r'[^A-Za-z0-9]'))) {
      return 'Password needs 8+ characters with upper, lower, number and symbol.';
    }
    if (p != confirm.text) return 'Passwords do not match.';
    return null;
  }

  /// Step 3's fields and the agreement.
  String? _validateWork() {
    if (location == null) return 'Select your location.';
    if (facility.text.trim().length < 2) {
      return 'Enter your facility or organization.';
    }
    if (!agreed) {
      return 'Read and accept the Peer Navigator documents to continue.';
    }
    return null;
  }

  Future<void> _submit() async {
    if (busy) return;
    if (documents == null) {
      setState(() {
        busy = true;
        error = null;
      });
      await _loadDocuments();
      if (!mounted) return;
      setState(() => busy = false);
    }
    final problem = _validateAccount() ??
        (documents == null
            ? 'The Peer Navigator documents could not be loaded. Check your connection and try again.'
            : _validateWork());
    setState(() => error = problem);
    if (problem != null) return;
    setState(() => busy = true);
    unawaited(FirstPhoto.current?.belongsTo(email.text));
    try {
      await widget.repo.register(
          fullName: name.text.trim(),
          email: email.text.trim().toLowerCase(),
          phone: newAccountPhone(phone.text, staff: true)!,
          dateOfBirth: birthDate,
          password: password.text,
          county: location!,
          organization: facility.text,
          acceptedDocuments: documents!);
      if (mounted) setState(() => checked = true);
    } on ApiException catch (e) {
      if (mounted) setState(() => error = signUpProblem(e));
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Unable to register right now. Please retry.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _pickBirthDate() async {
    // Or the keyboard of the field before comes back after the calendar.
    FocusManager.instance.primaryFocus?.unfocus();
    final picked = await pickBirthDate(context, chosen: birthDate);
    if (picked == null || !mounted) return;
    setState(() {
      if (birthDateNotChosen(picked)) {
        error = birthDateMissing;
      } else {
        error = null;
        birthDate = birthDateText(picked);
        birthDateShown.text = birthDateWords(picked);
      }
    });
  }

  void _continue() {
    final problem = _validateAccount();
    setState(() {
      error = problem;
      if (problem == null) _step = 3;
    });
    if (problem == null) _toTop();
  }

  /// Back goes a step back (keeping what was typed); from step 1 it leaves
  /// the form.
  void _back() {
    if (_step > 1) {
      setState(() {
        _step--;
        error = null;
      });
      _toTop();
    } else {
      Navigator.pop(context);
    }
  }

  void _toTop() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });

  Widget _label(String text, {String? suffix, bool required = false}) =>
      Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 0, 6),
          child: Text.rich(TextSpan(
              text: text,
              style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  color: DoctorTokens.navy),
              children: [
                if (required)
                  const TextSpan(
                      text: ' *',
                      style: TextStyle(color: DoctorTokens.primary)),
                if (suffix != null)
                  TextSpan(
                      text: ' $suffix',
                      style: const TextStyle(
                          fontWeight: FontWeight.w500,
                          color: DoctorTokens.fieldText))
              ])));

  @override
  Widget build(BuildContext context) {
    if (checked) {
      return Scaffold(
          backgroundColor: DoctorTokens.screen,
          body: AfyaReviewStatusView(
              icon: Icons.groups_outlined,
              title: 'Application submitted',
              message:
                  'Thank you. An AfyaMkononi Admin will review your Peer Navigator application. Sign in with your email and password to check its status.',
              steps: const [],
              primaryLabel: 'Back',
              onPrimary: () => Navigator.pop(context)));
    }
    final account = _step == 2;
    // The phone's back goes back a step first, like the Patient sign-up.
    return PopScope(
        canPop: _step == 1,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            unawaited(FirstPhoto.current?.left());
          } else if (!busy) {
            _back();
          }
        },
        child: Scaffold(
            backgroundColor: DoctorTokens.screen,
            body: SafeArea(
                bottom: false,
                child: SingleChildScrollView(
                    controller: _scroll,
                    child: Appear(
                        child: Center(
                            child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 460),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      SizedBox(
                                          height: 56,
                                          child: Stack(
                                              alignment: Alignment.center,
                                              children: [
                                                Align(
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    child: IconButton(
                                                        onPressed:
                                                            busy ? null : _back,
                                                        tooltip: 'Back',
                                                        icon: const Icon(
                                                            Icons.arrow_back,
                                                            color: DoctorTokens
                                                                .navy))),
                                                const Padding(
                                                    padding:
                                                        EdgeInsets.symmetric(
                                                            horizontal: 60),
                                                    child: AfyaBrandLockup(
                                                        scale: .58)),
                                              ])),
                                      AspectRatio(
                                          aspectRatio: 827 / 377,
                                          child: Image.asset(
                                              'assets/auth/peer_scene.webp',
                                              fit: BoxFit.cover,
                                              excludeFromSemantics: true)),
                                      const SizedBox(height: 6),
                                      const Text('Register as Peer Navigator',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                              fontSize: 24,
                                              fontWeight: FontWeight.w800,
                                              letterSpacing: -0.3,
                                              color: DoctorTokens.navy)),
                                      const SizedBox(height: 6),
                                      const Padding(
                                          padding: EdgeInsets.symmetric(
                                              horizontal: 34),
                                          child: Text(
                                              'Join our support team to offer guidance, encourage care, and link patients to health services.',
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                  fontSize: 15,
                                                  height: 1.35,
                                                  color: DoctorTokens.slate))),
                                      Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              18, 14, 18, 0),
                                          child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                SignUpSteps(
                                                    step: _step,
                                                    title: _step == 1
                                                        ? firstPhotoTitle
                                                        : account
                                                            ? "Let's get started"
                                                            : 'Almost there!',
                                                    body: _step == 1
                                                        ? firstPhotoBody
                                                        : account
                                                            ? 'Please enter your details to create your account.'
                                                            : 'Please tell us where you work and read the documents below.'),
                                                const SizedBox(height: 14),
                                                if (_step == 1)
                                                  FirstPhotoStep(
                                                      api: widget.repo.api,
                                                      photo: _photo,
                                                      onPhoto: (photo) =>
                                                          setState(() =>
                                                              _photo = photo),
                                                      onNext: () {
                                                        setState(
                                                            () => _step = 2);
                                                        _toTop();
                                                      })
                                                else if (account) ...[
                                                  AfyaAuthField(
                                                      controller: name,
                                                      hint: 'Full name',
                                                      icon:
                                                          Icons.person_outline,
                                                      maxLength: 120),
                                                  const SizedBox(height: 10),
                                                  AfyaAuthField(
                                                      controller: email,
                                                      hint: 'Email address',
                                                      icon: Icons.mail_outline,
                                                      keyboardType:
                                                          TextInputType
                                                              .emailAddress,
                                                      maxLength: 255),
                                                  const SizedBox(height: 10),
                                                  AfyaAuthField(
                                                      controller: phone,
                                                      hint: 'Phone number',
                                                      icon:
                                                          Icons.phone_outlined,
                                                      keyboardType:
                                                          TextInputType.phone,
                                                      maxLength: 20),
                                                  const SizedBox(height: 10),
                                                  AfyaAuthField(
                                                      controller:
                                                          birthDateShown,
                                                      hint:
                                                          'Select your date of birth',
                                                      semanticLabel:
                                                          'Date of birth',
                                                      icon: Icons
                                                          .calendar_today_outlined,
                                                      onTap: _pickBirthDate),
                                                  const SizedBox(height: 10),
                                                  AfyaAuthField(
                                                      controller: password,
                                                      hint: 'Password',
                                                      icon: Icons.lock_outline,
                                                      obscure: hide,
                                                      onToggleObscure: () =>
                                                          setState(() =>
                                                              hide = !hide)),
                                                  const SizedBox(height: 10),
                                                  AfyaAuthField(
                                                      controller: confirm,
                                                      hint: 'Confirm password',
                                                      icon: Icons.lock_outline,
                                                      obscure: hideConfirm,
                                                      onToggleObscure: () =>
                                                          setState(() =>
                                                              hideConfirm =
                                                                  !hideConfirm)),
                                                  if (error != null)
                                                    AfyaFormError(error!),
                                                  const SizedBox(height: 16),
                                                  AfyaPrimaryButton(
                                                      label: 'Continue',
                                                      onPressed: _continue),
                                                ] else ...[
                                                  _label('Location',
                                                      required: true),
                                                  DropdownButtonFormField<
                                                          String>(
                                                      initialValue: location,
                                                      isExpanded: true,
                                                      icon: const Icon(Icons.keyboard_arrow_down,
                                                          color: DoctorTokens
                                                              .navy),
                                                      hint: const Text(
                                                          'Select your location (required)',
                                                          style: TextStyle(
                                                              fontSize: 15,
                                                              color: DoctorTokens
                                                                  .slate)),
                                                      decoration: InputDecoration(
                                                          isDense: true,
                                                          filled: true,
                                                          fillColor:
                                                              Colors.white,
                                                          contentPadding:
                                                              const EdgeInsets.fromLTRB(
                                                                  0, 15, 12, 15),
                                                          prefixIcon: const Padding(
                                                              padding: EdgeInsets.only(
                                                                  left: 16,
                                                                  right: 12),
                                                              child: Icon(
                                                                  Icons.location_on_outlined,
                                                                  size: 22,
                                                                  color: DoctorTokens.fieldText)),
                                                          prefixIconConstraints: const BoxConstraints(minWidth: 0),
                                                          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: DoctorTokens.fieldBorder))),
                                                      items: [
                                                        for (final county
                                                            in peerCounties)
                                                          DropdownMenuItem(
                                                              value: county,
                                                              child:
                                                                  Text(county))
                                                      ],
                                                      onChanged: (v) => setState(() => location = v)),
                                                  _label(
                                                      'Facility / Organization',
                                                      required: true),
                                                  AfyaAuthField(
                                                      controller: facility,
                                                      hint:
                                                          'Facility or organization name',
                                                      icon: Icons
                                                          .apartment_outlined,
                                                      maxLength: 150),
                                                  const SizedBox(height: 12),
                                                  const Text(
                                                      'Peer Navigator documents (required)',
                                                      style: TextStyle(
                                                          fontWeight:
                                                              FontWeight.w800,
                                                          color: DoctorTokens
                                                              .navy)),
                                                  if (documentsFailed)
                                                    Row(children: [
                                                      const Expanded(
                                                          child: Text(
                                                              'The documents could not be loaded.',
                                                              style: TextStyle(
                                                                  color: DoctorTokens
                                                                      .fieldText))),
                                                      TextButton(
                                                          onPressed:
                                                              _loadDocuments,
                                                          child: const Text(
                                                              'Retry')),
                                                    ])
                                                  else if (documents == null)
                                                    const Padding(
                                                        padding:
                                                            EdgeInsets.all(8),
                                                        child:
                                                            LinearProgressIndicator())
                                                  else
                                                    for (final doc
                                                        in documents!)
                                                      TextButton.icon(
                                                          style: TextButton
                                                              .styleFrom(
                                                                  alignment:
                                                                      Alignment
                                                                          .centerLeft),
                                                          onPressed: () =>
                                                              _readDocument(
                                                                  doc),
                                                          icon: const Icon(
                                                              Icons
                                                                  .description_outlined,
                                                              size: 18),
                                                          label: Text(doc[
                                                                      'title']
                                                                  ?.toString() ??
                                                              '')),
                                                  Row(children: [
                                                    Checkbox(
                                                        value: agreed,
                                                        activeColor:
                                                            DoctorTokens
                                                                .primary,
                                                        // Nothing to agree to
                                                        // before they are here.
                                                        onChanged: documents ==
                                                                null
                                                            ? null
                                                            : (v) => setState(
                                                                () => agreed =
                                                                    v ??
                                                                        false)),
                                                    const Expanded(
                                                        child: Text.rich(
                                                            TextSpan(
                                                                text:
                                                                    'I have read and agree to the Peer Navigator Terms, Privacy Notice and Confidentiality, Conduct & Safeguarding Agreement.'),
                                                            style: TextStyle(
                                                                fontSize: 14.5,
                                                                color: DoctorTokens
                                                                    .fieldText)))
                                                  ]),
                                                  if (error != null)
                                                    AfyaFormError(error!),
                                                  const SizedBox(height: 8),
                                                  AfyaPrimaryButton(
                                                      label:
                                                          'Register as Peer Navigator',
                                                      busy: busy,
                                                      onPressed: busy
                                                          ? null
                                                          : _submit),
                                                ],
                                              ])),
                                      const SizedBox(height: 16),
                                      const _Wave(),
                                    ]))))))));
  }
}
