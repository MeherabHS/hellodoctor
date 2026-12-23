// Bug audit F26 (2026-12-22): the Home card took the day and month from the
// raw instant but the time in Kenyan time, so a consultation between 00:00
// and 02:59 EAT showed the day before.
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/upcoming_consultation_section.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

class _NoopStore implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

Future<void> _show(WidgetTester tester, Map<String, dynamic> changes,
    {VoidCallback? onManage}) async {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
  dio.interceptors.add(InterceptorsWrapper(
      onRequest: (o, h) => h.reject(DioException(
          requestOptions: o,
          response: Response(requestOptions: o, statusCode: 404)))));
  final home =
      HomeCubit(HomeRepository(ApiClient(dio: dio, tokenStore: _NoopStore())));
  addTearDown(home.close);
  // 22:30 UTC on 31 December is 01:30 on 1 January in Nairobi.
  final appointment = AppointmentSummaryDto.fromJson({
    'id': 'a1',
    'appointment_number': 'HD-1',
    'doctor_id': 'd1',
    'doctor_display_name': 'Dr. Test',
    'primary_specialty': 'General',
    'modality': 'VIDEO',
    'status': 'CONFIRMED',
    'start_time': '2026-12-31T22:30:00Z',
    'end_time': '2026-12-31T22:40:00Z',
    ...changes,
  });
  await tester.pumpWidget(BlocProvider.value(
      value: home,
      child: MaterialApp(
          theme: PatientTokens.theme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
              body: UpcomingConsultationSection(
                  state: HomeState(upcoming: [appointment]),
                  onManage: onManage ?? () {})))));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the card date is the Kenyan date', (tester) async {
    await _show(tester, const {});
    expect(find.textContaining('1/1 at 1:30 AM EAT'), findsOneWidget);
    expect(find.textContaining('31/12'), findsNothing);
  });

  testWidgets('a consultation in progress can be rejoined', (tester) async {
    var opened = 0;
    await _show(
        tester,
        const {
          'status': 'IN_CONSULTATION',
          'consultation_session_status': 'ACTIVE',
        },
        onManage: () => opened++);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Rejoin'));
    expect(opened, 1);
  });
}
