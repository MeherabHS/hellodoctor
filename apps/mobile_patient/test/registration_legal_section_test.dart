import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/legal/legal_links.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/patient_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/email_otp_verify_page.dart';

import 'about_you.dart';
import 'birth_date_picker_test.dart' show chooseBirthDate;

import 'skip_photo.dart';

/// The Patient documents are ticked on the Create account form, one tick per
/// document, each with a Read pop-up of the server's text. The
/// afyamkononi.app link(s) appear only inside that pop-up, not in the row.
const documents = [
  {
    'document_type': 'PATIENT_DATA_SHARING_CONSENT',
    'version': '2.1',
    'title': 'Patient Telemedicine and Health Data Consent',
    'body': 'Consent text v2.1',
  },
  {
    'document_type': 'PATIENT_TERMS',
    'version': '2.1',
    'title': 'AfyaMkononi Terms of Service',
    'body': 'Terms text v2.1',
  },
  {
    'document_type': 'PATIENT_PRIVACY_NOTICE',
    'version': '2.1',
    'title': 'AfyaMkononi Privacy Policy',
    'body': 'Privacy text v2.1',
  },
  // Shared registry: Doctor documents never reach the Patient form.
  {
    'document_type': 'DOCTOR_TERMS',
    'version': '1.0-afyamkononi',
    'title': 'Doctor Terms',
    'body': 'Doctor text',
  },
];

const patientTypes = [
  'PATIENT_DATA_SHARING_CONSENT',
  'PATIENT_TERMS',
  'PATIENT_PRIVACY_NOTICE',
];

class _MemoryTokenStore implements TokenStore {
  final _values = <String, String>{};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async => _values[key] = value;
  @override
  Future<void> delete(String key) async => _values.remove(key);
  @override
  Future<void> clear() async => _values.clear();
}

const titles = [
  'Patient Telemedicine and Health Data Consent',
  'AfyaMkononi Terms of Service',
  'AfyaMkononi Privacy Policy',
];

/// Website links of the Patient documents (Privacy also links retention).
const webLinks = [
  'afyamkononi.app/patient-consent',
  'afyamkononi.app/terms',
  'afyamkononi.app/privacy',
  'afyamkononi.app/data-retention',
];

Finder field(String label) {
  return find.descendant(
    of: find.byWidgetPredicate((w) => w is PatientField && w.label == label),
    matching: find.byType(TextField),
  );
}

Finder tick(String type) => find.byKey(ValueKey('patient-legal-$type'));

void main() {
  late List<RequestOptions> requests;
  late List<String> opened;
  late AuthCubit auth;
  var legalFailures = 0;

  Future<void> openForm(
    WidgetTester tester, {
    Size size = const Size(412, 1400),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (r, h) {
          requests.add(r);
          Object? data;
          switch (r.path) {
            case '/legal/documents':
              if (legalFailures > 0) {
                legalFailures--;
                final offline = DioException(
                  requestOptions: r,
                  type: DioExceptionType.connectionError,
                );
                h.reject(offline, true);
                return;
              }
              data = documents;
            case '/auth/patient/register':
              data = {'challenge_token': 'challenge-z', 'expires_in': 600};
            default:
              throw StateError('Unexpected request: ${r.method} ${r.path}');
          }
          h.resolve(
            Response(
              requestOptions: r,
              statusCode: 200,
              data: {'success': true, 'data': data},
            ),
          );
        },
      ),
    );
    auth = AuthCubit(ApiClient(dio: dio, tokenStore: _MemoryTokenStore()));
    addTearDown(auth.close);
    // Unmount first: the code screen runs a countdown timer.
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      MaterialApp(
        theme: PatientTokens.theme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
          ),
          child: child!,
        ),
        home: AuthEntryPage(
          auth: auth,
          onOpenPage: (page) => opened.add(page.path),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final link = find.text('Create an account');
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    await tester.tap(link);
    await tester.pumpAndSettle();
    // Step 1 is the picture, step 2 about you: the documents are on step 3.
    await skipPhoto(tester);
    await tester.enterText(field('Full name'), 'Patient Z');
    await tester.ensureVisible(field('Date of birth'));
    await tester.pumpAndSettle();
    await tester.tap(field('Date of birth'));
    await tester.pumpAndSettle();
    await chooseBirthDate(tester);
    await chooseGenderAndCounty(tester);
    await tester.ensureVisible(field('Address'));
    await tester.enterText(field('Address'), 'Kilimani, Nairobi');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final next = find.byKey(const ValueKey('register-continue'));
    await tester.ensureVisible(next);
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
  }

  /// Step 3's fields (step 2 was filled when the form opened).
  Future<void> fillValidFields(WidgetTester tester) async {
    await tester.enterText(field('Phone number'), '0712345678');
    await tester.enterText(field('Email address'), 'patient.z@example.com');
    await tester.enterText(field('Create password'), 'PatientPassword!2026');
    await tester.enterText(field('Confirm password'), 'PatientPassword!2026');
  }

  Future<void> tapCreateAccount(WidgetTester tester) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final submit = find.widgetWithText(FilledButton, 'Create account');
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    await tester.tap(submit);
    await tester.pumpAndSettle();
  }

  Future<void> tickAll(WidgetTester tester) async {
    for (final type in patientTypes) {
      await tester.ensureVisible(tick(type));
      await tester.pumpAndSettle();
      await tester.tap(tick(type));
      await tester.pump();
    }
  }

  setUp(() {
    requests = [];
    opened = [];
    legalFailures = 0;
  });

  testWidgets('one tick per Patient document, website links only in Read',
      (tester) async {
    await openForm(tester);
    expect(find.text('Terms and consent *'), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(3));
    for (final type in patientTypes) {
      expect(tick(type), findsOneWidget);
    }
    expect(find.text('Doctor Terms'), findsNothing);
    for (final title in titles) {
      final sentence = 'I have read and agree to the $title.';
      expect(find.textContaining(sentence), findsOneWidget);
    }
    for (final url in webLinks) {
      expect(find.text(url), findsNothing);
    }
    for (final type in patientTypes) {
      expect(find.byKey(ValueKey('patient-legal-read-$type')), findsOneWidget);
    }
    // The old "By creating an account you agree..." line is gone.
    expect(find.textContaining('By creating an account'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Read on the Privacy Policy holds both of its website links',
      (tester) async {
    await openForm(tester);
    final read = find.byKey(
      const ValueKey('patient-legal-read-PATIENT_PRIVACY_NOTICE'),
    );
    await tester.ensureVisible(read);
    await tester.pumpAndSettle();
    await tester.tap(read);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    Finder inDialog(String text) =>
        find.descendant(of: dialog, matching: find.text(text));
    expect(inDialog('afyamkononi.app/privacy'), findsOneWidget);
    expect(inDialog('afyamkononi.app/data-retention'), findsOneWidget);
    await tester.tap(inDialog('afyamkononi.app/data-retention'));
    expect(opened, ['/data-retention']);
  });

  testWidgets('Read opens the text with its website link under it',
      (tester) async {
    await openForm(tester);
    final read = find.byKey(const ValueKey('patient-legal-read-PATIENT_TERMS'));
    await tester.ensureVisible(read);
    await tester.pumpAndSettle();
    await tester.tap(read);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    Finder inDialog(String text) =>
        find.descendant(of: dialog, matching: find.text(text));
    expect(inDialog('AfyaMkononi Terms of Service'), findsOneWidget);
    expect(inDialog('Terms text v2.1'), findsOneWidget);
    expect(inDialog('afyamkononi.app/terms'), findsOneWidget);
    await tester.tap(inDialog('afyamkononi.app/terms'));
    expect(opened, ['/terms']);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    // Reading does not tick.
    expect(tester.widget<Checkbox>(tick('PATIENT_TERMS')).value, isFalse);
  });

  testWidgets('tapping the sentence ticks and unticks its document',
      (tester) async {
    await openForm(tester);
    final sentence = find.textContaining(
      'I have read and agree to the AfyaMkononi Privacy Policy.',
    );
    await tester.ensureVisible(sentence);
    await tester.pumpAndSettle();
    // The start of the sentence, away from the inline Read.
    final start = tester.getTopLeft(sentence) + const Offset(12, 8);
    await tester.tapAt(start);
    await tester.pump();
    final box = tick('PATIENT_PRIVACY_NOTICE');
    expect(tester.widget<Checkbox>(box).value, isTrue);
    await tester.tapAt(start);
    await tester.pump();
    expect(tester.widget<Checkbox>(box).value, isFalse);
  });

  testWidgets('sign-up is not started until every document is ticked',
      (tester) async {
    await openForm(tester);
    await fillValidFields(tester);
    await tester.ensureVisible(tick('PATIENT_TERMS'));
    await tester.pumpAndSettle();
    await tester.tap(tick('PATIENT_TERMS'));
    await tester.pump();
    await tapCreateAccount(tester);
    expect(
      find.text('Tick each document under Terms and consent to continue.'),
      findsOneWidget,
    );
    expect(requests.where((r) => r.path == '/auth/patient/register'), isEmpty);
    expect(find.byType(EmailOtpVerifyPage), findsNothing);
  });

  testWidgets(
      'all ticked: sign-up starts and the code screen has no checkboxes',
      (tester) async {
    await openForm(tester);
    await fillValidFields(tester);
    await tickAll(tester);
    // Back to step 1: gender is one tap on its option; nothing typed on
    // step 2 is lost going back and forth.
    final back = find.byKey(const ValueKey('register-back-to-about'));
    await tester.ensureVisible(back);
    await tester.pumpAndSettle();
    await tester.tap(back);
    await tester.pumpAndSettle();
    final male = find.byKey(const ValueKey('gender-MALE'));
    await tester.ensureVisible(male);
    await tester.pumpAndSettle();
    await tester.tap(male);
    await tester.pump();
    final next = find.byKey(const ValueKey('register-continue'));
    await tester.ensureVisible(next);
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field('Phone number')).controller!.text,
        '0712345678');
    await tapCreateAccount(tester);
    final register =
        requests.where((r) => r.path == '/auth/patient/register').toList();
    expect(register, hasLength(1));
    expect(register.single.data['gender'], 'MALE');
    expect(register.single.data['county'], 'Nairobi');
    expect(find.byType(EmailOtpVerifyPage), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    final challenge = auth.state as EmailChallengeSent;
    expect(challenge.acceptedDocuments, [
      for (final type in patientTypes) {'type': type, 'version': '2.1'},
    ]);
  });

  testWidgets('the password must be typed twice, the same both times',
      (tester) async {
    await openForm(tester);
    await fillValidFields(tester);
    await tickAll(tester);
    const wrong = [
      ('', 'Confirm your password.'),
      ('PatientPassword!2025', 'Passwords do not match.'),
    ];
    for (final (typed, message) in wrong) {
      await tester.enterText(field('Confirm password'), typed);
      await tapCreateAccount(tester);
      expect(find.text(message), findsOneWidget);
      expect(find.byType(EmailOtpVerifyPage), findsNothing);
    }
    expect(requests.where((r) => r.path == '/auth/patient/register'), isEmpty);
    await tester.enterText(field('Confirm password'), 'PatientPassword!2026');
    await tapCreateAccount(tester);
    expect(find.byType(EmailOtpVerifyPage), findsOneWidget);
  });

  testWidgets('a failed load can be retried and blocks sign-up meanwhile',
      (tester) async {
    legalFailures = 2; // when the form opens, and again on step 3
    await openForm(tester);
    expect(find.byType(Checkbox), findsNothing);
    final retry = find.widgetWithText(TextButton, 'Retry');
    expect(retry, findsOneWidget);
    await fillValidFields(tester);
    await tapCreateAccount(tester);
    expect(find.textContaining('could not be loaded'), findsOneWidget);
    expect(requests.where((r) => r.path == '/auth/patient/register'), isEmpty);
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNWidgets(3));
  });

  testWidgets('a load that failed is asked again when step 3 opens',
      (tester) async {
    legalFailures = 1;
    await openForm(tester);
    expect(find.widgetWithText(TextButton, 'Retry'), findsNothing);
    expect(find.byType(Checkbox), findsNWidgets(3));
    expect(requests.where((r) => r.path == '/legal/documents'), hasLength(2));
  });

  testWidgets('fits a small phone with enlarged text', (tester) async {
    await openForm(tester, size: const Size(320, 568), scale: 1.3);
    expect(tester.takeException(), isNull);
    for (final type in patientTypes) {
      await tester.ensureVisible(tick(type));
      await tester.pumpAndSettle();
      expect(tick(type).hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  test('legal links: Privacy Policy also links the retention schedule', () {
    expect(
      legalWebPagesFor('PATIENT_PRIVACY_NOTICE').map((p) => p.path),
      ['/privacy', '/data-retention'],
    );
  });
}
