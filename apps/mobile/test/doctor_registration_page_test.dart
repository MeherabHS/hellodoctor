import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/legal/legal_links.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/widgets/afya_auth_widgets.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/auth/doctor_registration_page.dart'
    show requiredDoctorDocuments;
import 'birth_date_picker_test.dart' show birthDateField, chooseBirthDate;

import 'skip_photo.dart';

class _MemoryTokenStore implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

/// The real shared registry shape: four required Doctor documents, the
/// optional product-updates one, and Patient/Peer-only documents.
const _registry = [
  {
    'document_type': 'DOCTOR_TERMS',
    'version': '1.0-afyamkononi',
    'title': 'AfyaMkononi Doctor Terms of Service',
    'body': 'Terms',
    'required': true
  },
  {
    'document_type': 'PRIVACY_NOTICE',
    'version': '1.0-afyamkononi',
    'title': 'AfyaMkononi Privacy & Data Processing Notice',
    'body': 'Privacy',
    'required': true
  },
  {
    'document_type': 'PROFESSIONAL_VERIFICATION_DECLARATION',
    'version': '1.0-afyamkononi',
    'title': 'Professional Verification Declaration',
    'body': 'Declaration',
    'required': true
  },
  {
    'document_type': 'TELEMEDICINE_PRACTITIONER_POLICY',
    'version': '1.0-afyamkononi',
    'title': 'Telemedicine & Confidentiality Declaration',
    'body': 'Telemedicine',
    'required': true
  },
  {
    'document_type': 'MARKETING_COMMUNICATIONS',
    'version': '1.0-afyamkononi',
    'title': 'Product Updates & Communications',
    'body': 'Updates',
    'required': false
  },
  {
    'document_type': 'PATIENT_TERMS',
    'version': '1.0-afyamkononi',
    'title': 'Patient Terms',
    'body': 'Patient',
    'required': true
  },
  {
    'document_type': 'PEER_TERMS',
    'version': '1.0',
    'title': 'Peer Navigator Terms',
    'body': 'Peer',
    'required': false
  },
];

/// Serves `/legal/documents` and records every `/auth/doctor/register` body.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({this.failDocuments = false});
  final bool failDocuments;
  final registrations = <Map<String, dynamic>>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    ResponseBody json(Object body, [int status = 200]) =>
        ResponseBody.fromBytes(utf8.encode(jsonEncode(body)), status, headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
    if (options.path.endsWith('/legal/documents')) {
      if (failDocuments) {
        return json({
          'success': false,
          'error': {'code': 'SERVICE_UNAVAILABLE', 'message': 'Down'}
        }, 503);
      }
      return json({'success': true, 'data': _registry});
    }
    if (options.path.endsWith('/auth/doctor/register')) {
      registrations.add(Map<String, dynamic>.from(options.data as Map));
      return json({
        'success': true,
        'data': {'doctor_id': 'doc-1'}
      }, 201);
    }
    return json({'success': true, 'data': {}});
  }

  @override
  void close({bool force = false}) {}
}

Future<(AuthCubit, _FakeAdapter, List<LegalWebPage>)> _pump(WidgetTester tester,
    {bool failDocuments = false}) async {
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.binding.setSurfaceSize(const Size(800, 3000));
  final adapter = _FakeAdapter(failDocuments: failDocuments);
  final auth = AuthCubit(ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      tokenStore: _MemoryTokenStore()));
  addTearDown(auth.close);
  final opened = <LegalWebPage>[];
  await tester.pumpWidget(
      MaterialApp(home: RegistrationPage(auth: auth, onOpenPage: opened.add)));
  await tester.pumpAndSettle();
  return (auth, adapter, opened);
}

/// Field order on step 1 (the account) and step 2 (the practice).
const _accountHints = [
  'Full Name',
  'Email Address',
  'Phone Number',
  _birthHint,
  'Password',
  'Confirm Password',
];

/// Chosen in the calendar, not typed.
const _birthHint = 'Select your date of birth';
const _practiceHints = [
  'KMPDC Registration Number',
  'Medical Specialty',
  'Years of Experience',
  'Qualifications (e.g. MBChB, MMed)',
  'Residential Address',
  'Current Hospital / Facility',
];

Finder _field(String hint) => find.ancestor(
    of: find.textContaining(hint, findRichText: true),
    matching: find.byType(TextField));

Future<void> _fill(WidgetTester tester,
    {String name = 'Dr Jane Doe',
    String phone = '0712345678',
    String experience = '7',
    String confirm = 'Abcdefg1!',
    bool county = true,
    bool agree = true,
    Set<String> skip = const {}}) async {
  final values = {
    'Full Name': name,
    'Email Address': 'Jane.Doe@Example.com',
    'Phone Number': phone,
    'Password': 'Abcdefg1!',
    'Confirm Password': confirm,
    'KMPDC Registration Number': 'A12345',
    'Medical Specialty': 'Adolescent HIV Care',
    'Years of Experience': experience,
    'Qualifications (e.g. MBChB, MMed)': 'MBChB, MMed',
    'Residential Address': 'Kilimani Road',
    'Current Hospital / Facility': 'Kenyatta National Hospital',
  };
  await skipPhoto(tester);
  for (final hint in _accountHints) {
    if (skip.contains(hint)) continue;
    if (hint == _birthHint) {
      await chooseBirthDate(tester);
      continue;
    }
    await tester.enterText(_field(hint).first, values[hint]!);
  }
  await tester.tap(find.text('Continue'));
  await tester.pumpAndSettle();
  // A problem on the account step keeps the form there.
  if (find.text('Step 3 of 3').evaluate().isEmpty) return;
  for (final hint in _practiceHints) {
    if (skip.contains(hint)) continue;
    await tester.enterText(_field(hint).first, values[hint]!);
  }
  if (county) {
    await tester.tap(find.textContaining('Location', findRichText: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nairobi').last);
    await tester.pumpAndSettle();
  }
  if (agree) {
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
  }
}

/// Fills step 2 with valid values and opens step 3.
Future<void> _toPractice(WidgetTester tester) async {
  const values = {
    'Full Name': 'Dr Jane Doe',
    'Email Address': 'Jane.Doe@Example.com',
    'Phone Number': '0712345678',
    'Password': 'Abcdefg1!',
    'Confirm Password': 'Abcdefg1!',
  };
  await skipPhoto(tester);
  for (final hint in _accountHints) {
    if (hint == _birthHint) {
      await chooseBirthDate(tester);
      continue;
    }
    await tester.enterText(_field(hint).first, values[hint]!);
  }
  await tester.tap(find.text('Continue'));
  await tester.pumpAndSettle();
}

Future<void> _submit(WidgetTester tester) async {
  await tester.tap(find.text('Create Doctor Account').last);
  await tester.pumpAndSettle();
}

void main() {
  test('requiredDoctorDocuments keeps only the four required Doctor documents',
      () {
    final docs = requiredDoctorDocuments(_registry);
    expect(docs.map((d) => d.type), [
      'DOCTOR_TERMS',
      'PRIVACY_NOTICE',
      'PROFESSIONAL_VERIFICATION_DECLARATION',
      'TELEMEDICINE_PRACTITIONER_POLICY',
    ]);
    expect(docs.map((d) => d.label), [
      'Doctor Terms of Service',
      'Privacy Notice',
      'Professional Verification Declaration',
      'Telemedicine & Confidentiality Declaration',
    ]);
  });

  // Product owner (2026-12-23 and 2027-01-02): three screens like the Patient
  // sign-up, the profile picture, the account, then the practice details,
  // legal terms and the button.
  testWidgets(
      'three screens: the picture, the account, the practice and legal terms',
      (tester) async {
    await _pump(tester);
    expect(find.text('Sign Up'), findsOneWidget);
    expect(find.image(const AssetImage('assets/brand/afya_logo.webp')),
        findsOneWidget);
    expect(find.text('Step 1 of 3'), findsOneWidget);
    expect(find.text("Let's start with your profile picture"), findsOneWidget);
    for (final hint in _accountHints) {
      expect(_field(hint), findsNothing, reason: hint);
    }
    await skipPhoto(tester);
    expect(find.text('Step 2 of 3'), findsOneWidget);
    expect(find.text("Let's get started"), findsOneWidget);
    expect(find.text('Create Doctor Account'), findsOneWidget);
    final accountTops = [
      for (final hint in _accountHints) tester.getTopLeft(_field(hint).first).dy
    ];
    expect(accountTops, [...accountTops]..sort());
    for (final hint in _practiceHints) {
      expect(_field(hint), findsNothing, reason: hint);
    }
    expect(find.text('Legal terms and notices'), findsNothing);

    await _toPractice(tester);
    expect(find.text('Step 3 of 3'), findsOneWidget);
    expect(find.text('Almost there!'), findsOneWidget);
    final practiceTops = [
      for (final hint in _practiceHints)
        tester.getTopLeft(_field(hint).first).dy
    ];
    expect(practiceTops, [...practiceTops]..sort());
    expect(_field('Full Name'), findsNothing);
    expect(find.text('Legal terms and notices'), findsOneWidget);
    expect(find.byType(Checkbox), findsOneWidget);
    expect(find.text('Create Doctor Account'), findsNWidgets(2));

    // Back returns to step 2 with what was typed.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Step 2 of 3'), findsOneWidget);
    expect(find.text('Dr Jane Doe'), findsOneWidget);
    expect(
        find.descendant(
            of: birthDateField, matching: find.textContaining(' 2001')),
        findsOneWidget);
  });

  testWidgets('specialty is free text, not a picker', (tester) async {
    await _pump(tester);
    await _toPractice(tester);
    await tester.enterText(
        _field('Medical Specialty').first, 'Sexual & Reproductive Health');
    await tester.pump();
    expect(find.text('Sexual & Reproductive Health'), findsOneWidget);
    expect(
        find.ancestor(
            of: find.textContaining('Medical Specialty', findRichText: true),
            matching: find.byType(DropdownButtonFormField<String>)),
        findsNothing);
  });

  testWidgets(
      'each notice pops up its text with the website link under it, like the '
      'Peer Navigator form', (tester) async {
    final (_, _, opened) = await _pump(tester);
    await _toPractice(tester);
    const cases = [
      (
        'Doctor Terms of Service',
        'AfyaMkononi Doctor Terms of Service',
        'Terms',
        'afyamkononi.app/doctor-terms'
      ),
      (
        'Privacy Notice',
        'AfyaMkononi Privacy & Data Processing Notice',
        'Privacy',
        'afyamkononi.app/doctor-privacy'
      ),
      (
        'Professional Verification Declaration',
        'Professional Verification Declaration',
        'Declaration',
        'afyamkononi.app/doctor-terms#professional-declaration'
      ),
      (
        'Telemedicine & Confidentiality Declaration',
        'Telemedicine & Confidentiality Declaration',
        'Telemedicine',
        'afyamkononi.app/doctor-terms#confidentiality'
      ),
    ];
    for (final (label, title, body, url) in cases) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text(title)),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text(body)),
          findsOneWidget);
      final link = find.descendant(of: dialog, matching: find.text(url));
      expect(link, findsOneWidget);
      // The link sits under the notice text.
      expect(
          tester.getTopLeft(link).dy,
          greaterThan(tester
              .getTopLeft(
                  find.descendant(of: dialog, matching: find.text(body)))
              .dy));
      await tester.tap(link);
      await tester.pump();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
    }
    expect(opened.map((p) => p.path), [
      '/doctor-terms',
      '/doctor-privacy',
      '/doctor-terms#professional-declaration',
      '/doctor-terms#confidentiality',
    ]);
  });

  testWidgets('a complete form submits the full server contract once',
      (tester) async {
    final (_, adapter, _) = await _pump(tester);
    await _fill(tester);
    await _submit(tester);
    expect(adapter.registrations, hasLength(1));
    final body = adapter.registrations.single;
    expect(body['full_name'], 'Dr Jane Doe');
    expect(body['email'], 'jane.doe@example.com');
    expect(body['phone_number'], '+254712345678');
    // 15 of this month, 2001: what chooseBirthDate chose.
    expect(body['date_of_birth'],
        '2001-${'${DateTime.now().month}'.padLeft(2, '0')}-15');
    expect(body['license_number'], 'A12345');
    expect(body['primary_specialty'], 'Adolescent HIV Care');
    expect(body['experience_years'], 7);
    expect(body['qualifications'], ['MBChB', 'MMed']);
    expect(body['current_hospital'], 'Kenyatta National Hospital');
    expect(body['residential_address'], 'Kilimani Road, Nairobi');
    expect(body['accepted_documents'], [
      {'type': 'DOCTOR_TERMS', 'version': '1.0-afyamkononi'},
      {'type': 'PRIVACY_NOTICE', 'version': '1.0-afyamkononi'},
      {
        'type': 'PROFESSIONAL_VERIFICATION_DECLARATION',
        'version': '1.0-afyamkononi'
      },
      {
        'type': 'TELEMEDICINE_PRACTITIONER_POLICY',
        'version': '1.0-afyamkononi'
      },
    ]);
    expect(find.text('Account Under Review'), findsOneWidget);
  });

  group('blocked before reaching the server', () {
    Future<void> expectBlocked(WidgetTester tester,
        Future<void> Function() fill, String message) async {
      final (_, adapter, _) = await _pump(tester);
      await fill();
      await _submit(tester);
      // Above the button that was tapped; under it, it was out of sight on a
      // phone (2027-01-02).
      expect(tester.getBottomLeft(find.textContaining(message)).dy,
          lessThan(tester.getTopLeft(find.byType(AfyaPrimaryButton)).dy));
      expect(adapter.registrations, isEmpty);
    }

    testWidgets('8-digit phone number', (tester) async {
      await expectBlocked(tester, () => _fill(tester, phone: '+25420341371'),
          'Enter a Kenyan phone number');
    });

    testWidgets('a 9-digit number with any prefix is accepted', (tester) async {
      final (_, adapter, _) = await _pump(tester);
      await _fill(tester, phone: '0203413710');
      await _submit(tester);
      expect(adapter.registrations.single['phone_number'], '+254203413710');
    });

    testWidgets('a name with a number', (tester) async {
      await expectBlocked(tester, () => _fill(tester, name: 'coolboy76'),
          'Use letters for the name');
    });

    testWidgets('missing name', (tester) async {
      await expectBlocked(tester, () => _fill(tester, skip: {'Full Name'}),
          'Full name is required.');
    });

    testWidgets('no date of birth', (tester) async {
      await expectBlocked(tester, () => _fill(tester, skip: {_birthHint}),
          'Select your date of birth.');
    });

    testWidgets('passwords that do not match', (tester) async {
      await expectBlocked(tester, () => _fill(tester, confirm: 'Abcdefg1?'),
          'Passwords do not match.');
    });

    testWidgets('empty KMPDC number', (tester) async {
      await expectBlocked(
          tester,
          () => _fill(tester, skip: {'KMPDC Registration Number'}),
          'KMPDC registration number is required.');
    });

    testWidgets('empty specialty', (tester) async {
      await expectBlocked(
          tester,
          () => _fill(tester, skip: {'Medical Specialty'}),
          'Medical specialty is required.');
    });

    testWidgets('experience above 100', (tester) async {
      await expectBlocked(tester, () => _fill(tester, experience: '150'),
          'whole number from 0 to 100');
    });

    testWidgets('no location', (tester) async {
      await expectBlocked(
          tester, () => _fill(tester, county: false), 'Select your location.');
    });

    testWidgets('agreements not ticked', (tester) async {
      await expectBlocked(tester, () => _fill(tester, agree: false),
          'Read and accept the legal terms and notices');
    });
  });

  testWidgets('documents that fail to load block sign-up and offer a retry',
      (tester) async {
    final (_, adapter, _) = await _pump(tester, failDocuments: true);
    await _fill(tester);
    expect(find.text('Retry'), findsOneWidget);
    await _submit(tester);
    expect(find.textContaining('legal documents could not be loaded'),
        findsOneWidget);
    expect(adapter.registrations, isEmpty);
  });

  // Bug audit Care L8 (2026-12-22): opening registration again showed the
  // last registration's "submitted" screen instead of a new form.
  testWidgets('a new registration starts from the form', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.binding.setSurfaceSize(const Size(800, 3000));
    final auth = AuthCubit(ApiClient(
        dio: Dio()..httpClientAdapter = _FakeAdapter(),
        tokenStore: _MemoryTokenStore()));
    addTearDown(auth.close);
    auth.emit(const RegistrationSubmitted('doctor-earlier'));
    await tester.pumpWidget(
        MaterialApp(home: RegistrationPage(auth: auth, onOpenPage: (_) {})));
    await tester.pumpAndSettle();
    // The form (its title and its button), not the "submitted" screen.
    expect(find.text('Create Doctor Account'), findsWidgets);
    expect(find.byType(RegistrationSubmittedView), findsNothing);
  });
}
