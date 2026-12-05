import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/home/home_pages.dart';

/// GHI programme (product owner, 2026-12-04): the server records a missed
/// consultation (`missed_at`) without changing its CONFIRMED status. The
/// doctor must see "Missed", never "Upcoming".
void main() {
  AppointmentDto appt(String status, {String? missedAt}) =>
      AppointmentDto.fromJson({
        'id': 'a1',
        'status': status,
        'start_time': '2026-12-01T09:00:00Z',
        'end_time': '2026-12-01T09:15:00Z',
        if (missedAt != null) 'missed_at': missedAt,
      });

  test('a recorded missed consultation reads Missed', () {
    final missed = appt('CONFIRMED', missedAt: '2026-12-01T10:16:00Z');
    expect(missed.isMissed, isTrue);
    expect(appointmentPill(missed).$1, 'Missed');
  });

  test('without the marker, or once held, it reads as before', () {
    expect(appointmentPill(appt('CONFIRMED')).$1, 'Upcoming');
    final held = appt('COMPLETED', missedAt: '2026-12-01T10:16:00Z');
    expect(held.isMissed, isFalse);
    expect(appointmentPill(held).$1, 'Completed');
  });
}
