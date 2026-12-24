import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/consultation_status_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'booking_cubit_test.dart' show FakeBookingRepository;

class ControlledBooking extends FakeBookingRepository {
  int calls = 0;
  final pending = Completer<BookingResultDto>();
  @override
  Future<BookingResultDto> book(
      {required String doctorId,
      required String slotId,
      required String modality,
      String? chiefComplaint,
      String? profileId}) {
    calls++;
    return pending.future;
  }
}

class StatusRepository extends FakeBookingRepository {
  StatusRepository(this.detail);
  AppointmentDetailDto detail;
  @override
  Future<AppointmentDetailDto> appointment(String id) async => detail;
}

class SlowStatusRepository extends FakeBookingRepository {
  final answer = Completer<AppointmentDetailDto>();
  @override
  Future<AppointmentDetailDto> appointment(String id) => answer.future;
}

void main() {
  test('double tap and repeat after success cannot create another booking',
      () async {
    final repo = ControlledBooking();
    final cubit = BookingCubit(repo, doctorId: 'doctor', modality: 'CHAT');
    cubit.emit(BookingState(
        selectedDate: DateTime(2026, 11, 1), selectedSlotId: 'slot'));
    final first = cubit.submit();
    expect(await cubit.submit(), isFalse);
    expect(repo.calls, 1);
    repo.pending.complete(const BookingResultDto(
        appointmentId: 'a', appointmentNumber: 'HD1', status: 'CONFIRMED'));
    expect(await first, isTrue);
    expect(cubit.state.canProceed, isFalse);
    expect(await cubit.submit(), isFalse);
    expect(repo.calls, 1);
    await cubit.close();
  });
  test('only confirmed backend appointment states unlock consultation', () {
    for (final status in [
      'CANCELLED',
      'EXPIRED',
      'PREMATURE_TERMINATION',
      'DISPUTED',
    ]) {
      expect(
          AppointmentDetailDto.fromJson({'id': 'a', 'status': status}).isReady,
          isFalse);
    }
    final ready =
        AppointmentDetailDto.fromJson({'id': 'a', 'status': 'CONFIRMED'});
    expect(ready.isReady, isTrue);
  });
  // Every state is shown from the server's appointment status, with no
  // price, payment status or checkout.
  final cases = <(String, String, String, String)>[
    ('CONFIRMED', 'CHAT', 'Consultation confirmed', 'Open chat waiting room'),
    ('CONFIRMED', 'VIDEO', 'Consultation confirmed', 'Open waiting room'),
    (
      'IN_CONSULTATION',
      'VIDEO',
      'Consultation in progress',
      'Open waiting room'
    ),
    ('COMPLETED', 'CHAT', 'Consultation completed', 'View outcome'),
    ('CANCELLED', 'CHAT', 'This consultation is closed', 'View messages'),
  ];
  for (final (status, modality, title, action) in cases) {
    testWidgets('$status $modality shows its real state and no payment text',
        (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final family =
          FamilyProfilesCubit(FamilyProfilesRepository(ApiClient(dio: Dio())));
      final repo =
          StatusRepository(AppointmentDetailDto(id: 'a', status: status));
      await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConsultationStatusPage(
              appointment: AppointmentSummaryDto(
                  id: 'a',
                  appointmentNumber: 'HD1',
                  doctorId: 'd',
                  doctorDisplayName: 'Dr. Wanjiku',
                  primarySpecialty: 'General Medicine',
                  modality: modality,
                  status: status,
                  startTime: DateTime(2026, 11, 1),
                  endTime: DateTime(2026, 11, 1, 1)),
              repo: repo,
              familyProfilesCubit: family)));
      await tester.pump();
      expect(find.text(title), findsOneWidget);
      await tester.scrollUntilVisible(find.text(action), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text(action), findsOneWidget);
      for (final text in const ['KES', 'Payment', 'payment', 'Paid', '750']) {
        expect(find.textContaining(text), findsNothing, reason: text);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await family.close();
    });
  }

  // Opened from a list or a booking of this moment, the page must not say
  // "Checking" first; opened from a saved copy, it must.
  for (final current in [true, false]) {
    testWidgets(
        current
            ? 'a status the server gave just now shows at once'
            : 'a saved status is never shown as the present one',
        (tester) async {
      final family =
          FamilyProfilesCubit(FamilyProfilesRepository(ApiClient(dio: Dio())));
      final repo = SlowStatusRepository();
      await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConsultationStatusPage(
              statusIsCurrent: current,
              appointment: AppointmentSummaryDto(
                  id: 'a',
                  appointmentNumber: 'HD1',
                  doctorId: 'd',
                  doctorDisplayName: 'Dr. Wanjiku',
                  primarySpecialty: 'General Medicine',
                  modality: 'CHAT',
                  status: 'CONFIRMED',
                  startTime: DateTime(2026, 11, 1),
                  endTime: DateTime(2026, 11, 1, 1)),
              repo: repo,
              familyProfilesCubit: family)));
      await tester.pump();
      expect(find.text('Consultation confirmed'),
          current ? findsOneWidget : findsNothing);
      expect(find.text('Checking your consultation'),
          current ? findsNothing : findsOneWidget);
      expect(find.text('Open chat waiting room'),
          current ? findsOneWidget : findsNothing);
      // It is asked again in both cases, and the answer wins.
      repo.answer
          .complete(const AppointmentDetailDto(id: 'a', status: 'CANCELLED'));
      await tester.pump();
      await tester.pump();
      expect(find.text('This consultation is closed'), findsOneWidget);
      expect(find.text('Open chat waiting room'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await family.close();
    });
  }
}
