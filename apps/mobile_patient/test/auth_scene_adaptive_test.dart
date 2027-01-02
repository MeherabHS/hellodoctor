import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/patient_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/auth/forgot_password_page.dart';

import 'about_you.dart';
import 'birth_date_picker_test.dart' show chooseBirthDate;

import 'skip_photo.dart';

/// The illustrated auth screens must work on any screen: small and large
/// phones, a tablet, landscape, enlarged text and with the keyboard open.
/// "Work" here means no layout overflow, and the primary action can be
/// brought on screen and tapped.
void main() {
  // (width, height) in logical pixels.
  const sizes = <String, Size>{
    'small phone 320x568': Size(320, 568),
    'compact phone 360x640': Size(360, 640),
    'tall phone 411x923': Size(411, 923),
    'tablet 800x1280': Size(800, 1280),
    'landscape phone 740x360': Size(740, 360),
  };

  Future<void> pump(WidgetTester tester, Size size, double textScale,
      Widget Function(AuthCubit) page,
      {double keyboard = 0}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    final auth = AuthCubit(ApiClient(dio: _legalOnlyDio()));
    addTearDown(auth.close);
    await tester.pumpWidget(MaterialApp(
        theme: PatientTokens.theme(),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: page(auth)));
    await tester.pumpAndSettle();
  }

  Future<void> openSignUp(WidgetTester tester) async {
    final link = find.text('Create an account');
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    await tester.tap(link);
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.descendant(
      of: find.byWidgetPredicate((w) => w is PatientField && w.label == label),
      matching: find.byType(TextField));

  /// Sign-up step 2, then Continue to step 3.
  Future<void> fillAboutYou(WidgetTester tester) async {
    await tester.enterText(field('Full name'), 'Patient Q');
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

  Future<void> expectReachable(WidgetTester tester, String label) async {
    final button = find.widgetWithText(FilledButton, label);
    expect(button, findsOneWidget);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    // On screen and not covered by anything. It is not pressed here, because
    // pressing it would start a real sign-in request.
    expect(button.hitTestable(), findsOneWidget);
    final rect = tester.getRect(button);
    final screen = tester.view.physicalSize;
    final keyboard = tester.view.viewInsets.bottom;
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(screen.height - keyboard));
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(screen.width));
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
  }

  for (final entry in sizes.entries) {
    for (final scale in [1.0, 1.3]) {
      final where = '${entry.key}, text x$scale';

      testWidgets('log in fits: $where', (tester) async {
        await pump(tester, entry.value, scale, (a) => AuthEntryPage(auth: a));
        expect(tester.takeException(), isNull);
        expect(find.text('Welcome back'), findsOneWidget);
        await expectReachable(tester, 'Log in');
      });

      testWidgets('create account, all three steps fit: $where',
          (tester) async {
        await pump(tester, entry.value, scale, (a) => AuthEntryPage(auth: a));
        await openSignUp(tester);
        expect(tester.takeException(), isNull);
        expect(
            find.text("Let's start with your profile picture"), findsOneWidget);
        await expectReachable(tester, 'Add photo');
        await skipPhoto(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Tell us about you'), findsOneWidget);
        await expectReachable(tester, 'Continue');
        await fillAboutYou(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Almost there!'), findsOneWidget);
        await expectReachable(tester, 'Create account');
      });

      testWidgets('forgot password fits: $where', (tester) async {
        await pump(
            tester, entry.value, scale, (a) => ForgotPasswordPage(auth: a));
        expect(tester.takeException(), isNull);
        // Exactly one primary action and one way back: no duplicates.
        expect(find.byType(FilledButton), findsOneWidget);
        expect(find.text('Back to log in'), findsOneWidget);
        await expectReachable(tester, 'Reset password');
      });
    }
  }

  testWidgets('log in still scrolls to its button with the keyboard open',
      (tester) async {
    await pump(tester, const Size(360, 640), 1.0, (a) => AuthEntryPage(auth: a),
        keyboard: 290);
    expect(tester.takeException(), isNull);
    await expectReachable(tester, 'Log in');
  });

  // Reported by the product owner (2026-12-22): sign-up had no way back at
  // the top, and the phone's back closed the app (sign-up is a scene of the
  // log-in screen, not a route).
  testWidgets('sign-up has a way back: its button and the phone back',
      (tester) async {
    await pump(
        tester, const Size(411, 923), 1.0, (a) => AuthEntryPage(auth: a));
    await openSignUp(tester);
    final first = find.text("Let's start with your profile picture");
    expect(first, findsOneWidget);
    final back = find.byKey(const ValueKey('register-back-to-login'));
    expect(back.hitTestable(), findsOneWidget);
    expect(tester.getSize(back).height, greaterThanOrEqualTo(40));
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('Welcome back'), findsOneWidget);

    // On step 3, the phone's back returns to step 2 with what was typed.
    await openSignUp(tester);
    await skipPhoto(tester);
    await fillAboutYou(tester);
    expect(find.text('Almost there!'), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Tell us about you'), findsOneWidget);
    expect(tester.widget<TextField>(field('Full name')).controller!.text,
        'Patient Q');
    // Then to the picture, and from there to log in; handled, so the app
    // stays open.
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(first, findsOneWidget);
    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(handled, isTrue);
    expect(find.text('Welcome back'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// The Create account form loads the sign-up documents; this answers that
/// request (with realistic titles, so the rows are part of the layout check).
/// Nothing else is requested, because no primary action is pressed.
Dio _legalOnlyDio() {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (r, h) {
        if (r.path != '/legal/documents') {
          throw StateError('Unexpected request: ${r.path}');
        }
        h.resolve(
          Response(
            requestOptions: r,
            statusCode: 200,
            data: {'success': true, 'data': _documents},
          ),
        );
      },
    ),
  );
  return dio;
}

const _documents = [
  {
    'document_type': 'PATIENT_DATA_SHARING_CONSENT',
    'version': '2.1',
    'title': 'Patient Telemedicine and Health Data Consent',
    'body': 'Consent',
  },
  {
    'document_type': 'PATIENT_TERMS',
    'version': '2.1',
    'title': 'AfyaMkononi Terms of Service',
    'body': 'Terms',
  },
  {
    'document_type': 'PATIENT_PRIVACY_NOTICE',
    'version': '2.1',
    'title': 'AfyaMkononi Privacy Policy',
    'body': 'Privacy',
  },
];
