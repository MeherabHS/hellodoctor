// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/media/first_photo.dart';
import '../../core/widgets/photo_review.dart';
import '../../app.dart' show RegistrationSubmittedView;
import '../../core/legal/legal_links.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/tokens.dart';
import '../../core/validation/kenya_phone.dart';
import '../../core/validation/person_name.dart';
import '../../core/widgets/afya_auth_widgets.dart';
import '../../core/widgets/birth_date_picker.dart';
import 'auth_cubit.dart';
import 'first_photo_step.dart';
import 'sign_up_steps.dart';
import 'welcome_pages.dart' show kenyaCounties;
import '../../core/widgets/motion.dart';

/// The exact document_type values a Doctor registration applies to.
/// GET /legal/documents is a single shared, role-agnostic registry (no
/// audience filter exists server-side), so it also returns Patient-only and
/// Peer-only document types that must never reach a Doctor registration.
/// An explicit allow-list, so a future Patient-only type is excluded by
/// default -- mirrors
/// apps/doctor-web/src/lib/legalConsent.ts::DOCTOR_APPLICABLE_DOCUMENT_TYPES.
const _doctorApplicableDocumentTypes = {
  'DOCTOR_TERMS',
  'PRIVACY_NOTICE',
  'PROFESSIONAL_VERIFICATION_DECLARATION',
  'TELEMEDICINE_PRACTITIONER_POLICY',
  'MARKETING_COMMUNICATIONS',
};

/// Pure and Flutter-independent so it stays directly unit-testable
/// (test/legal_consent_filter_test.dart).
bool isDoctorApplicableDocumentType(String documentType) =>
    _doctorApplicableDocumentTypes.contains(documentType);

/// Short names shown on the sign-up form; the accepted record is still the
/// server's versioned document. Unknown required types fall back to the
/// server's own title, so a newly added required document is never hidden.
const _documentLabels = {
  'DOCTOR_TERMS': 'Doctor Terms of Service',
  'PRIVACY_NOTICE': 'Privacy Notice',
  'PROFESSIONAL_VERIFICATION_DECLARATION':
      'Professional Verification Declaration',
  'TELEMEDICINE_PRACTITIONER_POLICY':
      'Telemedicine & Confidentiality Declaration',
};

class DoctorLegalDocument {
  const DoctorLegalDocument(
      {required this.type,
      required this.version,
      required this.title,
      required this.body});
  final String type, version, title, body;
  String get label => _documentLabels[type] ?? title;
}

/// The required Doctor documents from a `GET /legal/documents` payload, in
/// server order. Optional ones (product updates) are not part of sign-up.
List<DoctorLegalDocument> requiredDoctorDocuments(List<dynamic> data) => [
      for (final d in data.cast<Map<String, dynamic>>())
        if (isDoctorApplicableDocumentType(d['document_type'] as String) &&
            d['required'] == true)
          DoctorLegalDocument(
              type: d['document_type'] as String,
              version: d['version'] as String,
              title: d['title'] as String,
              body: d['body'] as String? ?? ''),
    ];

/// "Create Doctor Account": one screen built to
/// `AfyaMkononi Doctor Signup and Privacy Notice.png`, with the app's own
/// logo. The four extra required server fields (experience, qualifications,
/// residential address, current hospital) sit in the same field style, and
/// the required Doctor documents are accepted with a single tick; each
/// document opens its full version on afyamkononi.app.
class RegistrationPage extends StatefulWidget {
  const RegistrationPage({super.key, required this.auth, this.onOpenPage});
  final AuthCubit auth;

  /// Replaces the browser launch for a legal page (tests).
  final void Function(LegalWebPage page)? onOpenPage;
  @override
  State<RegistrationPage> createState() => _RegistrationState();
}

class _RegistrationState extends State<RegistrationPage> {
  final _name = TextEditingController(),
      _email = TextEditingController(),
      _phone = TextEditingController(),
      _birthDateShown = TextEditingController(),
      _password = TextEditingController(),
      _confirm = TextEditingController(),
      _license = TextEditingController(),
      _specialty = TextEditingController(),
      _experience = TextEditingController(),
      _qualifications = TextEditingController(),
      _address = TextEditingController(),
      _hospital = TextEditingController();
  String? _county, _error, _documentsError;

  /// As the server wants it (2001-06-15); [_birthDateShown] is for reading.
  String _birthDate = '';
  bool _hidePassword = true, _hideConfirm = true, _agreed = false;
  List<DoctorLegalDocument>? _documents;

  /// Three screens like the Patient sign-up (product owner, 2026-12-23 and
  /// 2027-01-02): 1 the profile picture, 2 the account, 3 the practice details
  /// and the legal terms. Nothing typed is lost between them, and one request
  /// is sent after step 3.
  int _step = 1;
  ReviewedPhoto? _photo;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // A finished registration (or another screen's error) left in the
    // shared sign-in state must not greet a new registration (bug audit
    // Care L8: the form opened on the last registration's "submitted").
    final state = widget.auth.state;
    if (state is RegistrationSubmitted || state is AuthFailure) {
      widget.auth.restartLogin();
    }
    _loadDocuments();
  }

  @override
  void dispose() {
    for (final c in [
      _name,
      _email,
      _phone,
      _birthDateShown,
      _password,
      _confirm,
      _license,
      _specialty,
      _experience,
      _qualifications,
      _address,
      _hospital
    ]) {
      c.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadDocuments() async {
    setState(() => _documentsError = null);
    try {
      final response = await widget.auth.api.get('/legal/documents');
      final documents = requiredDoctorDocuments(response.data['data'] as List);
      if (mounted) setState(() => _documents = documents);
    } on ApiException catch (e) {
      if (mounted) setState(() => _documentsError = e.userMessage);
    } catch (_) {
      if (mounted) {
        setState(() => _documentsError =
            'Unable to load the legal documents. Check your connection and retry.');
      }
    }
  }

  /// Same pop-up as the Peer Navigator form: the server's versioned text,
  /// with its full public version on afyamkononi.app linked right under it.
  void _openDocument(DoctorLegalDocument doc) => showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
              title: Text(doc.title),
              content: SingleChildScrollView(
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(doc.body),
                    const SizedBox(height: 14),
                    LegalWebLinks(
                        pages: legalWebPagesFor(doc.type),
                        color: DoctorTokens.primary,
                        onOpen: widget.onOpenPage),
                  ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('Close'))
              ]));

  /// Mirrors the backend's `validate_password_strength`; the server stays
  /// the authoritative check.
  static String? _passwordError(String p) {
    if (p.length < 8) return 'Password must be at least 8 characters.';
    final missing = <String>[
      if (!p.contains(RegExp(r'[A-Z]'))) 'an uppercase letter',
      if (!p.contains(RegExp(r'[a-z]'))) 'a lowercase letter',
      if (!p.contains(RegExp(r'[0-9]'))) 'a number',
      if (!p.contains(RegExp(r'''[!@#$%^&*()_+\-=\[\]{};:,.<>/?\\|~`"' ]''')))
        'a special character (e.g. @ ! # \$ %)',
    ];
    return missing.isEmpty
        ? null
        : 'Password must include ${missing.join(', ')}.';
  }

  List<String> get _qualificationList => _qualifications.text
      .split(',')
      .map((q) => q.trim())
      .where((q) => q.isNotEmpty)
      .toList();

  String? _required(TextEditingController c, String label) =>
      c.text.trim().isEmpty ? '$label is required.' : null;

  /// Step 2's fields in form order, checked before step 3 opens. Mirrors the
  /// backend's `doctor_register` checks so an incomplete form never reaches
  /// the server.
  String? _validateAccount() =>
      _required(_name, 'Full name') ??
      (isPersonName(_name.text) ? null : personNameProblem) ??
      _required(_email, 'Email address') ??
      (RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(_email.text.trim())
          ? null
          : 'Enter a valid email address.') ??
      _required(_phone, 'Phone number') ??
      (newAccountPhone(_phone.text, staff: true) == null
          ? 'Enter a Kenyan phone number, e.g. 0712 345 678 or +254 712 345 678.'
          : null) ??
      birthDateProblem(_birthDate) ??
      _required(_password, 'Password') ??
      _passwordError(_password.text) ??
      (_password.text != _confirm.text ? 'Passwords do not match.' : null);

  /// Step 3's fields, the legal documents and the agreement.
  String? _validatePractice() {
    final years = int.tryParse(_experience.text.trim());
    final qualifications = _qualificationList;
    return _required(_license, 'KMPDC registration number') ??
        (_license.text.trim().length < 3
            ? 'KMPDC registration number must be at least 3 characters.'
            : null) ??
        _required(_specialty, 'Medical specialty') ??
        _required(_experience, 'Years of experience') ??
        (years == null || years < 0 || years > 100
            ? 'Years of experience must be a whole number from 0 to 100.'
            : null) ??
        _required(_qualifications, 'Qualifications') ??
        (qualifications.isEmpty ||
                qualifications.length > 10 ||
                qualifications.any((q) => q.length > 150)
            ? 'List 1 to 10 qualifications, separated by commas.'
            : null) ??
        (_county == null ? 'Select your location.' : null) ??
        _required(_address, 'Residential address') ??
        _required(_hospital, 'Current hospital or facility') ??
        (_documents == null || _documents!.isEmpty
            ? 'The legal documents could not be loaded. Check your connection and try again.'
            : null) ??
        (!_agreed
            ? 'Read and accept the legal terms and notices to continue.'
            : null);
  }

  void _submit() {
    final problem = _validateAccount() ?? _validatePractice();
    setState(() => _error = problem);
    if (problem != null) return;
    unawaited(FirstPhoto.current?.belongsTo(_email.text));
    widget.auth.registerDoctor(
      fullName: _name.text,
      licenseNumber: _license.text,
      phoneNumber: newAccountPhone(_phone.text, staff: true)!,
      dateOfBirth: _birthDate,
      email: _email.text,
      password: _password.text,
      specialty: _specialty.text,
      experienceYears: _experience.text,
      hospital: _hospital.text,
      qualifications: _qualificationList.join(', '),
      // The server keeps one residential address; the county is part of it.
      address: '${_address.text.trim()}, $_county',
      acceptedDocuments: [
        for (final d in _documents!) {'type': d.type, 'version': d.version}
      ],
    );
  }

  Future<void> _pickBirthDate() async {
    // Or the keyboard of the field before comes back after the calendar.
    FocusManager.instance.primaryFocus?.unfocus();
    final picked = await pickBirthDate(context, chosen: _birthDate);
    if (picked == null || !mounted) return;
    setState(() {
      if (birthDateNotChosen(picked)) {
        _error = birthDateMissing;
      } else {
        _error = null;
        _birthDate = birthDateText(picked);
        _birthDateShown.text = birthDateWords(picked);
      }
    });
  }

  void _continue() {
    final problem = _validateAccount();
    setState(() {
      _error = problem;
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
        _error = null;
      });
      _toTop();
    } else {
      Navigator.pop(context);
    }
  }

  void _toTop() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });

  Widget _gap() => const SizedBox(height: 12);

  Widget _legalSection() {
    final documents = _documents;
    final children = <Widget>[
      const Padding(
          padding: EdgeInsets.only(top: 22, bottom: 6),
          child: Text('Legal terms and notices',
              style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: DoctorTokens.navy))),
    ];
    if (documents == null && _documentsError == null) {
      children.add(const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: LinearProgressIndicator(color: DoctorTokens.primary)));
    } else if (documents == null) {
      children.add(Row(children: [
        Expanded(
            child: Text(_documentsError!,
                style: const TextStyle(
                    fontSize: 13.5, color: DoctorTokens.danger))),
        TextButton(onPressed: _loadDocuments, child: const Text('Retry')),
      ]));
    } else {
      for (final doc in documents) {
        children.add(Semantics(
            link: true,
            label: doc.label,
            child: InkWell(
                onTap: () => _openDocument(doc),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(children: [
                      const Icon(Icons.description_outlined,
                          size: 22, color: DoctorTokens.primary),
                      const SizedBox(width: 16),
                      Expanded(
                          child: Text(doc.label,
                              style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  color: DoctorTokens.primary))),
                    ])))));
      }
    }
    final names = documents == null || documents.isEmpty
        ? 'Doctor legal terms and notices'
        : _readableList([for (final d in documents) d.label]);
    children.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: InkWell(
            onTap: () => setState(() => _agreed = !_agreed),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                  width: 32,
                  height: 32,
                  child: Checkbox(
                      value: _agreed,
                      activeColor: DoctorTokens.primary,
                      side: const BorderSide(
                          color: DoctorTokens.fieldText, width: 1.6),
                      onChanged: (v) => setState(() => _agreed = v ?? false))),
              const SizedBox(width: 12),
              Expanded(
                  child: Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text('I have read and agree to the $names.',
                          style: const TextStyle(
                              fontSize: 14.5,
                              height: 1.35,
                              color: DoctorTokens.fieldText)))),
            ]))));
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }

  static String _readableList(List<String> items) => items.length < 2
      ? items.join()
      : '${items.sublist(0, items.length - 1).join(', ')} and ${items.last}';

  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: DoctorTokens.screen,
      body: SafeArea(
          child: BlocBuilder<AuthCubit, AuthState>(
              bloc: widget.auth,
              builder: (_, state) {
                if (state is RegistrationSubmitted) {
                  return RegistrationSubmittedView(onDone: () {
                    widget.auth.restartLogin();
                    Navigator.pop(context);
                  });
                }
                final busy = state is AuthBusy;
                final account = _step == 2;
                // The phone's back goes back a step first, like the Patient
                // sign-up.
                return PopScope(
                    canPop: _step == 1,
                    onPopInvokedWithResult: (didPop, _) {
                      if (didPop) {
                        unawaited(FirstPhoto.current?.left());
                      } else if (!busy) {
                        _back();
                      }
                    },
                    child: Center(
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 460),
                            child: Appear(
                                child: ListView(
                                    controller: _scroll,
                                    padding: const EdgeInsets.fromLTRB(
                                        20, 4, 20, 24),
                                    children: [
                                  Row(children: [
                                    IconButton(
                                        onPressed: busy ? null : _back,
                                        tooltip: 'Back',
                                        icon: const Icon(Icons.arrow_back,
                                            color: DoctorTokens.navy)),
                                    const SizedBox(width: 8),
                                    const Text('Sign Up',
                                        style: TextStyle(
                                            fontSize: 20,
                                            fontWeight: FontWeight.w800,
                                            color: DoctorTokens.navy)),
                                  ]),
                                  const SizedBox(height: 6),
                                  const Center(child: AfyaLogoMark(size: 60)),
                                  const SizedBox(height: 2),
                                  const Text('AfyaMkononi',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          fontSize: 24,
                                          height: 1.1,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.4,
                                          color: Color(0xFF0E4A4A))),
                                  const SizedBox(height: 18),
                                  const Text('Create Doctor Account',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          fontSize: 26,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.4,
                                          color: DoctorTokens.navy)),
                                  const SizedBox(height: 6),
                                  const Padding(
                                      padding:
                                          EdgeInsets.symmetric(horizontal: 12),
                                      child: Text(
                                          'Join AfyaMkononi as a verified doctor to provide confidential, accessible care.',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                              fontSize: 15.5,
                                              height: 1.4,
                                              color: DoctorTokens.slate))),
                                  const SizedBox(height: 18),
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
                                              : 'Please tell us about your medical work so we can verify your registration.'),
                                  const SizedBox(height: 16),
                                  if (_step == 1)
                                    FirstPhotoStep(
                                        api: widget.auth.api,
                                        photo: _photo,
                                        onPhoto: (photo) =>
                                            setState(() => _photo = photo),
                                        onNext: () {
                                          setState(() => _step = 2);
                                          _toTop();
                                        })
                                  else if (account) ...[
                                    AfyaAuthField(
                                        controller: _name,
                                        hint: 'Full Name',
                                        icon: Icons.person_outline,
                                        requiredMark: true,
                                        maxLength: 120,
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _email,
                                        hint: 'Email Address',
                                        icon: Icons.mail_outline,
                                        requiredMark: true,
                                        keyboardType:
                                            TextInputType.emailAddress,
                                        maxLength: 255,
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _phone,
                                        hint: 'Phone Number',
                                        icon: Icons.phone_outlined,
                                        requiredMark: true,
                                        keyboardType: TextInputType.phone,
                                        maxLength: 20,
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _birthDateShown,
                                        hint: 'Select your date of birth',
                                        semanticLabel: 'Date of birth',
                                        icon: Icons.calendar_today_outlined,
                                        requiredMark: true,
                                        onTap: _pickBirthDate),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _password,
                                        hint: 'Password',
                                        icon: Icons.lock_outline,
                                        requiredMark: true,
                                        obscure: _hidePassword,
                                        onToggleObscure: () => setState(() =>
                                            _hidePassword = !_hidePassword),
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _confirm,
                                        hint: 'Confirm Password',
                                        icon: Icons.lock_outline,
                                        requiredMark: true,
                                        obscure: _hideConfirm,
                                        onToggleObscure: () => setState(
                                            () => _hideConfirm = !_hideConfirm),
                                        textInputAction: TextInputAction.next),
                                    // Above the button: under it, it was out
                                    // of sight on most phones.
                                    if (_error != null) AfyaFormError(_error!),
                                    const SizedBox(height: 20),
                                    AfyaPrimaryButton(
                                        label: 'Continue',
                                        onPressed: _continue),
                                  ] else ...[
                                    AfyaAuthField(
                                        controller: _license,
                                        hint: 'KMPDC Registration Number',
                                        icon: Icons.school_outlined,
                                        requiredMark: true,
                                        maxLength: 150,
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    // Free text by product-owner instruction: each
                                    // doctor names their own specialty.
                                    AfyaAuthField(
                                        controller: _specialty,
                                        hint: 'Medical Specialty',
                                        icon: Icons.medical_services_outlined,
                                        requiredMark: true,
                                        maxLength: 80,
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _experience,
                                        hint: 'Years of Experience',
                                        icon: Icons.work_history_outlined,
                                        requiredMark: true,
                                        keyboardType: TextInputType.number,
                                        maxLength: 3,
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _qualifications,
                                        hint:
                                            'Qualifications (e.g. MBChB, MMed)',
                                        icon: Icons.workspace_premium_outlined,
                                        requiredMark: true,
                                        maxLength: 300,
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    _CountyField(
                                        value: _county,
                                        onChanged: (v) =>
                                            setState(() => _county = v)),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _address,
                                        hint: 'Residential Address',
                                        icon: Icons.home_outlined,
                                        requiredMark: true,
                                        maxLength: 250,
                                        textInputAction: TextInputAction.next),
                                    _gap(),
                                    AfyaAuthField(
                                        controller: _hospital,
                                        hint: 'Current Hospital / Facility',
                                        icon: Icons.apartment_outlined,
                                        requiredMark: true,
                                        maxLength: 200),

                                    _legalSection(),
                                    if (_error != null)
                                      AfyaFormError(_error!)
                                    else if (state is AuthFailure)
                                      AfyaFormError(state.message),
                                    const SizedBox(height: 20),
                                    AfyaPrimaryButton(
                                        label: 'Create Doctor Account',
                                        busy: busy,
                                        onPressed: _submit),
                                  ],
                                  const SizedBox(height: 8),
                                  Wrap(
                                      alignment: WrapAlignment.center,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        const Text('Already have an account?',
                                            style: TextStyle(
                                                fontSize: 15,
                                                color: DoctorTokens.fieldText)),
                                        TextButton(
                                            onPressed: busy
                                                ? null
                                                : () => Navigator.pop(context),
                                            child: const Text('Sign In',
                                                style: TextStyle(
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.w800,
                                                    color:
                                                        DoctorTokens.primary))),
                                      ]),
                                ])))));
              })));
}

/// "Location *" county picker in the same shape as [AfyaAuthField].
class _CountyField extends StatelessWidget {
  const _CountyField({required this.value, required this.onChanged});
  final String? value;
  final ValueChanged<String?> onChanged;
  @override
  Widget build(BuildContext context) {
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: color, width: width));
    // Based on the theme's text style so the app font is kept; a bare
    // TextStyle here would replace it inside the dropdown.
    final base = (Theme.of(context).textTheme.bodyLarge ?? const TextStyle())
        .copyWith(fontSize: 15, fontWeight: FontWeight.w500);
    return DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        icon: const Icon(Icons.keyboard_arrow_down, color: DoctorTokens.navy),
        hint: Text.rich(
            const TextSpan(text: 'Location', children: [
              TextSpan(text: ' *', style: TextStyle(color: DoctorTokens.danger))
            ]),
            style: base.copyWith(color: DoctorTokens.slate)),
        style: base.copyWith(color: DoctorTokens.fieldText),
        decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: Colors.white,
            contentPadding: const EdgeInsets.fromLTRB(0, 15, 12, 15),
            prefixIcon: const Padding(
                padding: EdgeInsets.only(left: 16, right: 12),
                child: Icon(Icons.location_on_outlined,
                    size: 22, color: DoctorTokens.fieldText)),
            prefixIconConstraints: const BoxConstraints(minWidth: 0),
            border: border(DoctorTokens.fieldBorder),
            enabledBorder: border(DoctorTokens.fieldBorder),
            focusedBorder: border(DoctorTokens.primary, 1.5)),
        items: [
          for (final county in kenyaCounties)
            DropdownMenuItem(value: county, child: Text(county))
        ],
        onChanged: onChanged);
  }
}
