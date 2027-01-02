import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';

import 'doctor_widgets_test.dart' show harness;

/// Edge cases 2027-01-01, EC-05: a visit whose slot had passed said
/// "Completed" and could not be started, although its room stays open for
/// another hour.
void main() {
  // The slot has just ended; its room [open] or closed. Never yesterday's, also
  // right after midnight: the page opens on today in Kenya.
  (SlotDto, AppointmentDto) visit(
      {required bool open,
      required bool listed,
      String status = 'CONFIRMED',
      bool missed = false}) {
    final now = DateTime.now().toUtc();
    final kenya = now.add(const Duration(hours: 3));
    final midnight = DateTime.utc(kenya.year, kenya.month, kenya.day)
        .subtract(const Duration(hours: 3));
    final early = now.subtract(const Duration(minutes: 10));
    final end = now, start = early.isBefore(midnight) ? midnight : early;
    final closes = open
        ? end.add(const Duration(hours: 1))
        : now.subtract(const Duration(seconds: 1));
    return (
      SlotDto(
          id: 's1',
          status: 'BOOKED',
          start: start,
          end: end,
          appointmentId: 'a1',
          patientName: 'Late Patient'),
      AppointmentDto.fromJson({
        'id': 'a1',
        'patient_display_name': 'Late Patient',
        'status': status,
        'modality': 'VIDEO',
        'start_time': start.toIso8601String(),
        'end_time': end.toIso8601String(),
        'queue_actionable': listed,
        'missed_at': missed ? closes.toIso8601String() : null,
        'join': {
          'eligible': open,
          'reason': open ? 'OK' : 'WINDOW_CLOSED',
          'join_open_at':
              start.subtract(const Duration(minutes: 15)).toIso8601String(),
          'join_close_at': closes.toIso8601String(),
          'server_time': now.toIso8601String(),
        },
      })
    );
  }

  for (final (name, open, listed, status, missed, label, canStart) in [
    (
      'late: it can still be started',
      true,
      true,
      'CONFIRMED',
      false,
      'Not started',
      true
    ),
    (
      'the room has closed',
      false,
      false,
      'CONFIRMED',
      false,
      'Not held',
      false
    ),
    ('recorded as missed', false, false, 'CONFIRMED', true, 'Missed', false),
    ('completed', true, false, 'COMPLETED', false, 'Completed', false),
  ]) {
    testWidgets(name, (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final (slot, a) =
          visit(open: open, listed: listed, status: status, missed: missed);
      await tester.pumpWidget(harness(
          const SchedulePage(), DoctorState(slots: [slot], queue: [a])));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final said = {
        for (final l in ['Not started', 'Not held', 'Missed', 'Completed'])
          if (find.text(l).evaluate().isNotEmpty) l
      };
      expect(said, {label});
      final start =
          find.widgetWithText(FilledButton, 'Start video consultation');
      expect(
          start.evaluate().isNotEmpty &&
              tester.widget<FilledButton>(start).enabled,
          canStart);
    });
  }
}
