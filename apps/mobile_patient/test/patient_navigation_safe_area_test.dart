import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/app.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_entry_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/patient_chat_list_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/patient_home_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/patient_profile_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/services/patient_services_page.dart';

/// Long enough for any entrance; a page may still wait for the server.
Future<void> _pass(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The whole app, signed in, over a server that answers what the tabs ask.
Future<void> _signedIn(WidgetTester tester) async {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
  dio.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
    final profile = {
      'id': 'layout-profile',
      'user_id': 'layout-patient',
      'full_name': 'Layout Patient',
      'date_of_birth': '1996-01-01',
      'gender': 'OTHER'
    };
    final Object data = switch (request.path) {
      '/patients/me' => profile,
      '/patients/me/profiles' => [profile],
      '/notifications/unread-count' => {'unread_count': 0},
      '/patients/me/appointments' || '/notifications' || '/articles' => [],
      _ => throw StateError('Unexpected layout request: ${request.path}'),
    };
    handler.resolve(Response(
        requestOptions: request,
        statusCode: 200,
        data: {'success': true, 'data': data}));
  }));
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  });
  await tester.pumpWidget(HelloDoctorPatientApp(
      apiClientFactory: (store) => ApiClient(dio: dio, tokenStore: store)));
  await tester.pumpAndSettle();
  // Layout-only setup; authentication is covered separately by OTP integration widgets.
  tester
      .element(find.byType(AuthEntryPage))
      .read<AuthCubit>()
      .emit(const SignedIn());
  await tester.pumpAndSettle();
}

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
  });
  for (final width in [320.0, 390.0]) {
    for (final inset in [0.0, 24.0, 34.0, 48.0]) {
      testWidgets('Patient shell geometry at $width dp / $inset system inset',
          (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = FakeViewPadding(bottom: inset);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPadding);
        await _signedIn(tester);
        final nav = find.byType(PatientBottomNav);
        expect(nav, findsOneWidget);
        expect(tester.getRect(nav).bottom, 900 - inset);
        // Inactive tabs are icon-only (label in the tooltip); the active tab
        // shows its label inside the capsule.
        Finder name(String label) =>
            find.descendant(of: nav, matching: find.text(label));
        Finder tab(String label) =>
            find.descendant(of: nav, matching: find.byTooltip(label));
        expect(name('Home'), findsOneWidget);
        for (final label in ['Services', 'Messages', 'Profile']) {
          expect(name(label), findsNothing);
          expect(tester.getSize(tab('Home')).width,
              greaterThan(tester.getSize(tab(label)).width * 2));
        }
        for (final label in ['Home', 'Services', 'Messages', 'Profile']) {
          final item =
              find.descendant(of: nav, matching: find.byTooltip(label));
          expect(item, findsOneWidget);
          expect(tester.getRect(item).bottom, lessThanOrEqualTo(900 - inset));
        }
        for (final target in find
            .descendant(of: nav, matching: find.byType(InkWell))
            .evaluate()) {
          expect(tester.getSize(find.byWidget(target.widget)).height,
              greaterThanOrEqualTo(48));
        }
        await tester.tap(
            find.descendant(of: nav, matching: find.byTooltip('Services')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        // Half way: Services grows while Home shrinks; the bar stays put.
        expect(tester.getSize(tab('Services')).width,
            greaterThan(tester.getSize(tab('Messages')).width));
        expect(tester.getRect(nav).bottom, 900 - inset);
        await tester.pumpAndSettle();
        expect(name('Services'), findsOneWidget);
        expect(name('Home'), findsNothing);
        expect(tester.getSize(tab('Services')).width,
            greaterThan(tester.getSize(tab('Home')).width * 2));
        expect(tester.getRect(nav).bottom, 900 - inset);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('every tab slides behind the bar and ends above it',
      (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
    addTearDown(tester.view.reset);
    await _signedIn(tester);
    final nav = find.byType(PatientBottomNav);
    final barTop = tester.getRect(nav).top;
    for (final (name, page) in const [
      ('Home', PatientHomePage),
      ('Services', PatientServicesPage),
      ('Messages', PatientChatListPage),
      ('Profile', PatientProfilePage),
    ]) {
      await tester
          .tap(find.descendant(of: nav, matching: find.byTooltip(name)));
      await _pass(tester);
      final list = find
          .descendant(
              of: find.byType(page),
              matching: find.byWidgetPredicate((w) =>
                  w is Scrollable && w.axisDirection == AxisDirection.down))
          .first;
      // Down to the edge of the screen, not cut off above the bar.
      expect(tester.getRect(list).bottom, 520, reason: name);
      final position = tester.state<ScrollableState>(list).position;
      for (var i = 0; i < 5; i++) {
        position.jumpTo(position.maxScrollExtent);
        await _pass(tester);
      }
      final end = [
        for (final e in find
            .descendant(
                of: list,
                matching: find.byWidgetPredicate((w) =>
                    w is RichText ||
                    w is ButtonStyleButton ||
                    w is Icon ||
                    w is DecoratedBox))
            .evaluate())
          if (e.renderObject case final RenderBox box when box.hasSize)
            box.localToGlobal(Offset(0, box.size.height)).dy
      ].reduce((a, b) => a > b ? a : b);
      expect(end, lessThanOrEqualTo(barTop), reason: name);
    }
    expect(tester.takeException(), isNull);
  });
}
