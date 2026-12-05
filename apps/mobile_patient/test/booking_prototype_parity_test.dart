import 'dart:io';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/connectivity_service.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/patient_booking_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/directory_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'patient_discovery_qna_correction_test.dart'
    show MemoryTokens, host, doctorJson;

/// Set `--dart-define=OUT_DIR=<dir>` to also save PNG screenshots.
const _out = String.fromEnvironment('OUT_DIR');
const _width = int.fromEnvironment('WIDTH', defaultValue: 360);

/// Prototype `view-4` (index.html "Scheduled Video Consultation") parity: the
/// same booking steps must show whether payment is required or deferred; only
/// the payment itself (method picker / charge) is switched off by policy.
void main() {
  setUpAll(() async {
    await (FontLoader('Plus Jakarta Sans')
          ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  Future<void> pump(WidgetTester tester, {double? width}) async {
    width ??= _width.toDouble();
    tester.view.physicalSize = Size(width, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dio = Dio();
    final api = ApiClient(dio: dio, tokenStore: MemoryTokens());
    addTearDown(api.dispose);
    final connectivity = ConnectivityService();
    addTearDown(connectivity.dispose);
    final now = DateTime.now().toUtc().add(const Duration(days: 1));
    final base = DateTime.utc(now.year, now.month, now.day, 7, 0);
    dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
      dynamic data;
      if (o.path.endsWith('/slots')) {
        data = [
          for (var i = 0; i < 6; i++)
            {
              'id': 's$i',
              'doctor_id': 'doctor-test',
              'start_time':
                  base.add(Duration(minutes: 10 * i)).toIso8601String(),
              'end_time':
                  base.add(Duration(minutes: 10 * i + 10)).toIso8601String(),
            }
        ];
      } else {
        data = [];
      }
      h.resolve(Response(
          requestOptions: o,
          statusCode: 200,
          data: {'success': true, 'data': data}));
    }));
    final family = FamilyProfilesCubit(FamilyProfilesRepository(api));
    addTearDown(family.close);
    final doctor = PublicDoctorDto.fromJson(doctorJson);
    await tester.pumpWidget(host(RepaintBoundary(
        key: const Key('cap'),
        child: PatientBookingPage(
            doctor: doctor,
            modality: 'VIDEO',
            repo: BookingRepository(api, connectivity: connectivity),
            familyProfilesCubit: family))));
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (_out.isEmpty) return;
    final b = tester
        .renderObject<RenderRepaintBoundary>(find.byKey(const Key('cap')));
    await tester.runAsync(() async {
      final img = await b.toImage(pixelRatio: 2);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('$_out/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  /// Any patient-facing payment element (product rule: no payments anywhere).
  void expectNoPaymentUi() {
    for (final text in const [
      'KES',
      'Payable',
      'Payment',
      'payment',
      'Fee',
      'M-Pesa',
      'Paid',
      'Free'
    ]) {
      expect(find.textContaining(text), findsNothing, reason: text);
    }
  }

  testWidgets('booking shows every step and no payment element',
      (tester) async {
    await pump(tester);
    expect(find.text('Scheduled Video Consultation'), findsOneWidget);
    expect(find.text('Select Date'), findsOneWidget);
    expect(find.text('Available Slots'), findsOneWidget);
    expect(find.text('Times shown in EAT (UTC+3)'), findsOneWidget);
    expect(find.textContaining('Chat Included:'), findsOneWidget);
    expect(find.textContaining('Doctor calls you'), findsNothing);
    expectNoPaymentUi();
    await tester.tap(find.text('10:00 AM').first);
    await tester.pumpAndSettle();
    expect(
        find.widgetWithText(FilledButton, 'Confirm Booking →'), findsOneWidget);
    final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Confirm Booking →'));
    expect(button.onPressed, isNotNull);
    await shot(tester, 'booking_$_width');
  });
}
