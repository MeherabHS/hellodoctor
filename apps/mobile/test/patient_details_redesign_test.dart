import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/home/consultation_pages.dart';

import 'doctor_cubit_test.dart' show StubDoctorRepository;

// Patient Details and Waiting Room after the 2026-12-24 redesign: they fit
// small phones and very large text, and each action keeps its rule.

class _Repo extends StubDoctorRepository {
  final chat = Completer<ChatDto>();
  bool noSummary = false;
  String? reason = 'Refill (fixture)';
  @override
  Future<Json> summary(String id) async => noSummary
      ? throw const ApiException(null, 'No connection.')
      : {
          'chief_complaint': reason,
          'clinical_notes': 'Intake note (fixture)',
          'documents': [],
          'prescriptions': []
        };
  @override
  Future<List<Json>> history(String appointment,
          {int limit = 25, int offset = 0}) async =>
      [
        {'id': 'h1', 'date': '2026-10-02', 'summary': 'Routine check (fixture)'}
      ];
  @override
  Future<ChatDto> conversationForAppointment(AppointmentDto appointment) =>
      chat.future;
}

AppointmentDto _appointment(
        {String status = 'CONFIRMED',
        String modality = 'VIDEO',
        bool? patientPresent}) =>
    AppointmentDto(
        id: 'a1',
        number: 'APT-1042',
        status: status,
        lifecycle: status,
        patientName: 'Test Patient',
        modality: modality,
        start: DateTime.utc(2099, 1, 5, 9),
        end: DateTime.utc(2099, 1, 5, 9, 10),
        conversationId: 'c1',
        patientPresent: patientPresent);

Future<_Repo> _open(WidgetTester tester, Widget page, AppointmentDto a,
    {double width = 360,
    double textScale = 1,
    bool dark = false,
    bool noSummary = false,
    String? reason = 'Refill (fixture)'}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final repo = _Repo()
    ..noSummary = noSummary
    ..reason = reason;
  final cubit = DoctorCubit(repo);
  cubit.emit(DoctorState(queue: [a]));
  addTearDown(cubit.close);
  await tester.pumpWidget(BlocProvider<DoctorCubit>.value(
      value: cubit,
      child: MaterialApp(
          theme: dark
              ? DoctorTokens.doctorDarkTheme()
              : DoctorTokens.doctorTheme(),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!),
          home: page)));
  await tester.pumpAndSettle();
  return repo;
}

const _details = PatientDetailsPage(appointmentId: 'a1');

Future<void> _tab(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Finder _tile(String label) =>
    find.ancestor(of: find.text(label), matching: find.byType(InkWell));

/// Whether an action can be tapped; screen readers must be told the same.
bool _enabled(WidgetTester tester, String label) {
  final tappable = tester.widget<InkWell>(_tile(label)).onTap != null;
  final semantics = tester.widget<Semantics>(find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((w) =>
          w is Semantics &&
          w.properties.button == true &&
          w.properties.enabled != null)));
  expect(semantics.properties.enabled, tappable);
  return tappable;
}

void main() {
  // Edge cases 2027-01-01, EC-07: the list of visits never carries the
  // reason, so the page said "Not provided" although the patient had given
  // one, and a closed visit showed its outcome code as the reason.
  testWidgets('the reason comes with the visit, or says it is not loaded',
      (tester) async {
    await _open(tester, _details, _appointment());
    expect(find.text('Refill (fixture)'), findsOneWidget);
    expect(find.text('Not provided'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await _open(tester, _details, _appointment(), noSummary: true);
    expect(find.text('Not provided'), findsNothing);
    expect(find.textContaining('could not be loaded'), findsOneWidget);

    // Only the server's own "none" says that there is none.
    await tester.pumpWidget(const SizedBox());
    await _open(tester, _details, _appointment(), reason: null);
    expect(find.text('Not provided'), findsOneWidget);
  });

  test('an outcome is never taken for the reason', () {
    final a = AppointmentDto.fromJson(const {
      'id': 'a1',
      'status': 'COMPLETED',
      'clinical_outcome': 'COMPLETED_NO_RX'
    });
    expect(a.clinicalOutcome, 'COMPLETED_NO_RX');
    expect(a.complaint, isNull);
  });

  for (final width in [360.0, 412.0]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('all three tabs fit $width dp at text scale $scale',
          (tester) async {
        await _open(tester, _details, _appointment(),
            width: width, textScale: scale);
        for (final text in [
          'Test Patient',
          'Appointment APT-1042',
          'Video Consultation',
          'Upcoming',
          'Date',
          'Mon, 5 Jan 2099',
          'Time',
          'Reason for Visit',
          'Refill (fixture)',
          'Patient’s intake note',
          'Intake note (fixture)',
          'Open Consultation',
          'Messages',
          'Prescription',
          'Record outcome',
        ]) {
          expect(find.text(text), findsOneWidget, reason: text);
        }
        // Date and Time share a row, or stack when the text is large.
        final date = tester.getTopLeft(find.text('Date')).dy;
        final time = tester.getTopLeft(find.text('Time')).dy;
        expect(time, scale > 1.3 ? greaterThan(date) : date);
        for (final label in ['Messages', 'Prescription', 'Record outcome']) {
          expect(tester.getSize(_tile(label)).height, greaterThanOrEqualTo(48));
        }

        await _tab(tester, 'History');
        expect(find.text('Routine check (fixture)'), findsOneWidget);
        expect(find.text('Reason for Visit'), findsNothing);
        await _tab(tester, 'Files');
        expect(find.text('No files for this consultation.'), findsOneWidget);
        await _tab(tester, 'Overview');
        expect(find.text('Refill (fixture)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Prescription is disabled until the consultation has started',
      (tester) async {
    final a = _appointment();
    expect(rxDispatchAllowed(a), isFalse);
    await _open(tester, _details, a);
    expect(_enabled(tester, 'Prescription'), isFalse);
    expect(_enabled(tester, 'Messages'), isTrue);
    expect(_enabled(tester, 'Record outcome'), isTrue);
  });

  testWidgets('Prescription is enabled once dispatch is allowed',
      (tester) async {
    final a = _appointment(status: 'IN_CONSULTATION');
    expect(rxDispatchAllowed(a), isTrue);
    await _open(tester, _details, a, dark: true);
    expect(_enabled(tester, 'Prescription'), isTrue);
    expect(find.text('In Progress'), findsOneWidget);
  });

  testWidgets('a chat consultation has no separate Messages action',
      (tester) async {
    await _open(tester, _details, _appointment(modality: 'CHAT'));
    expect(find.text('Chat Consultation'), findsOneWidget);
    expect(find.text('Messages'), findsNothing);
  });

  testWidgets('a consultation that cannot start says why', (tester) async {
    await _open(tester, _details, _appointment(status: 'CANCELLED'));
    expect(find.text('Status: cancelled'), findsOneWidget);
    expect(
        tester
            .widget<BoardIconButton>(
                find.widgetWithText(BoardIconButton, 'Open Consultation'))
            .onPressed,
        isNull);
  });

  testWidgets('opening the messages is busy until it ends', (tester) async {
    final repo = await _open(tester, _details, _appointment());
    await tester.tap(find.text('Messages'));
    await tester.pump();
    expect(find.text('Opening…'), findsOneWidget);
    expect(_enabled(tester, 'Messages'), isFalse);
    repo.chat.completeError(Exception('offline'));
    await tester.pumpAndSettle();
    expect(find.text('Open Consultation'), findsOneWidget);
    expect(_enabled(tester, 'Messages'), isTrue);
    expect(find.text('The request could not be completed.'), findsOneWidget);
  });

  for (final dark in [false, true]) {
    testWidgets('Waiting Room fits a small phone with large text, dark: $dark',
        (tester) async {
      await _open(tester, const WaitingRoomPage(appointmentId: 'a1'),
          _appointment(status: 'IN_CONSULTATION', patientPresent: true),
          textScale: 2, dark: dark);
      expect(find.text('Patient is waiting'), findsOneWidget);
      expect(find.byType(PulseDot), findsOneWidget);
      expect(find.text('Start Consultation'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Waiting Room shows no presence dot before the patient joins',
      (tester) async {
    await _open(
        tester, const WaitingRoomPage(appointmentId: 'a1'), _appointment());
    expect(find.byType(PulseDot), findsNothing);
    expect(find.text('Patient is waiting'), findsNothing);
  });
}
