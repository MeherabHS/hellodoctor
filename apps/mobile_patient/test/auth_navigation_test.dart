import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/app.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/patient_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/email_otp_verify_page.dart';

import 'about_you.dart';
import 'birth_date_picker_test.dart' show chooseBirthDate;

import 'skip_photo.dart';

const profile = {
  'id': 'patient-y-profile',
  'user_id': 'patient-y',
  'full_name': 'Patient Y',
  'date_of_birth': '1996-01-01',
  'gender': 'OTHER',
};
const documentTypes = [
  'PATIENT_DATA_SHARING_CONSENT',
  'PATIENT_TERMS',
  'PATIENT_PRIVACY_NOTICE',
];

Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is PatientField && w.label == label),
    matching: find.byType(TextField));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    // Onboarding was already seen on this phone.
    FlutterSecureStorage.setMockInitialValues({onboardingSeenKey: '1'});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        (_) async => ['wifi']);
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
        (_) async => null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('hellodoctor/build_metadata'),
        (_) async => {'app_version': 'test', 'build_number': 'test'});
  });

  for (final registration in [true, false]) {
    for (final acceptedOtp in [true, false]) {
      testWidgets(
          '${registration ? 'registration' : 'login'} OTP '
          '${acceptedOtp ? 'opens main menu immediately and logout clears protected routes' : 'rejection stays on verification without granting access'}',
          (tester) async {
        tester.view.physicalSize = const Size(412, 1200);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(bottom: 24);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPadding);
        final requests = <RequestOptions>[];
        late ApiClient api;
        final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
        dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
          requests.add(r);
          dynamic data;
          switch (r.path) {
            case '/auth/patient/register':
            case '/auth/patient/login':
              data = {'challenge_token': 'challenge-y', 'expires_in': 600};
            case '/legal/documents':
              data = [
                for (final type in documentTypes)
                  {
                    'document_type': type,
                    'version': '1',
                    'title': type,
                    'body': 'Current test notice',
                  }
              ];
            case '/auth/patient/verify-otp':
              if (!acceptedOtp) {
                h.reject(
                    DioException(
                        requestOptions: r,
                        type: DioExceptionType.badResponse,
                        response: Response(
                            requestOptions: r,
                            statusCode: 401,
                            data: {'message': 'Invalid code'})),
                    true);
                return;
              }
              data = {
                'access_token': 'patient-y-access',
                'refresh_token': 'patient-y-refresh',
                'user': {
                  'id': 'patient-y',
                  'role': 'PATIENT',
                  'phone_number': '+254712345678'
                }
              };
            case '/patients/me':
              data = profile;
            case '/patients/me/profiles':
              data = [profile];
            case '/patients/me/appointments':
            case '/notifications':
            case '/articles':
              data = [];
            case '/notifications/unread-count':
              data = {'unread_count': 0};
            case '/auth/logout':
              data = null;
            default:
              throw StateError('Unexpected request: ${r.method} ${r.path}');
          }
          h.resolve(Response(
              requestOptions: r,
              statusCode: 200,
              data: {'success': true, 'data': data}));
        }));
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 6));
        });
        await tester.pumpWidget(HelloDoctorPatientApp(
            apiClientFactory: (store) =>
                api = ApiClient(dio: dio, tokenStore: store)));
        await tester.pumpAndSettle();
        expect(find.byType(AuthEntryPage), findsOneWidget);
        if (registration) {
          await tester.tap(find.text('Create an account'));
          await tester.pumpAndSettle();
          // Step 1 is the profile picture; step 2: about you.
          await skipPhoto(tester);
          await tester.enterText(field('Full name'), 'Patient Y');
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
          // Step 3: the account, and the documents ticked beside it.
          await tester.enterText(field('Phone number'), '0712345678');
          for (final type in documentTypes) {
            final tick = find.byKey(ValueKey('patient-legal-$type'));
            await tester.ensureVisible(tick);
            await tester.pumpAndSettle();
            await tester.tap(tick);
            await tester.pump();
          }
        }
        await tester.enterText(field('Email address'), 'patient.y@example.com');
        await tester.enterText(
            field(registration ? 'Create password' : 'Password'),
            'PatientPassword!2026');
        if (registration) {
          await tester.enterText(
              field('Confirm password'), 'PatientPassword!2026');
        }
        // Close the keyboard first: the focused field would otherwise scroll
        // itself back into view after the button was scrolled to.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        final submit = find.widgetWithText(
            FilledButton, registration ? 'Create account' : 'Log in');
        await tester.ensureVisible(submit);
        await tester.pumpAndSettle();
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(find.byType(EmailOtpVerifyPage), findsOneWidget);
        expect(find.byType(PatientShell), findsNothing);
        expect(requests.where((r) => r.path.startsWith('/patients/')), isEmpty);
        // Nothing to tick on the code screen.
        expect(find.byType(Checkbox), findsNothing);
        // The sixth digit sends the code by itself.
        await tester.enterText(
            find.byKey(const ValueKey('otp-input')), '123456');
        await tester.pumpAndSettle();
        // The right code's green moment (or a wrong code's pour) plays first.
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        final verification =
            requests.singleWhere((r) => r.path == '/auth/patient/verify-otp');
        expect(verification.data['challenge_token'], 'challenge-y');
        expect(verification.data['otp_code'], '123456');
        if (registration) {
          expect(verification.data['accepted_documents'], [
            for (final type in documentTypes) {'type': type, 'version': '1'}
          ]);
        }
        if (!acceptedOtp) {
          expect(find.byType(EmailOtpVerifyPage), findsOneWidget);
          expect(
              find.text("That code didn't match. Try again."), findsOneWidget);
          // The boxes cleared for another try.
          expect(
              tester
                  .widget<TextField>(find.byKey(const ValueKey('otp-input')))
                  .controller!
                  .text,
              isEmpty);
          expect(find.byType(PatientShell), findsNothing);
          expect(await api.read('access_token'), isNull);
          expect(
              requests.where((r) => r.path.startsWith('/patients/')), isEmpty);
        } else {
          // No app restart, manual back navigation or local success
          // substitute: Home opens by itself once the green moment ends.
          expect(await api.read('access_token'), 'patient-y-access');
          expect(find.byType(PatientShell), findsOneWidget);
          expect(find.byType(PatientBottomNav), findsOneWidget);
          expect(tester.getRect(find.byType(PatientBottomNav)).bottom,
              lessThanOrEqualTo(1176));
          expect(find.byType(EmailOtpVerifyPage, skipOffstage: false),
              findsNothing);
          expect(find.byType(AuthEntryPage, skipOffstage: false), findsNothing);
          final context = tester.element(find.byType(PatientShell));
          expect(Navigator.of(context).canPop(), isFalse);
          // D-08c: Android Back on another tab returns to Home instead of
          // leaving the app; on Home it is not intercepted.
          int shellTab() =>
              (tester.state(find.byType(PatientShell)) as dynamic).tab as int;
          await tester.tap(find.descendant(
              of: find.byType(PatientBottomNav),
              matching: find.byTooltip('Services')));
          await tester.pumpAndSettle();
          expect(shellTab(), 1);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(shellTab(), 0);
          expect(find.byType(PatientShell), findsOneWidget);
          final shellRoute = ModalRoute.of(context)!;
          expect(shellRoute.popDisposition, RoutePopDisposition.bubble);
          final auth = context.read<AuthCubit>();
          Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) =>
                  const Scaffold(body: Text('Private consultation detail'))));
          await tester.pumpAndSettle();
          expect(find.text('Private consultation detail'), findsOneWidget);
          final logout = auth.logout();
          await tester.pumpAndSettle();
          await logout;
          expect(find.byType(AuthEntryPage), findsOneWidget);
          expect(find.byType(PatientShell, skipOffstage: false), findsNothing);
          expect(find.text('Private consultation detail', skipOffstage: false),
              findsNothing);
          expect(await api.read('access_token'), isNull);
          expect(
              Navigator.of(tester.element(find.byType(AuthEntryPage))).canPop(),
              isFalse);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
