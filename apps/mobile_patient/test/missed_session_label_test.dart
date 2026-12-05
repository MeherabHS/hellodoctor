import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/consultation/consultation_history_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_pages.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// GHI programme (product owner, 2026-12-04): the server records missed
/// consultations and peer sessions (`missed_at`) without changing their
/// status. The patient sees "Missed" rather than "Time passed"/"Accepted".
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final sw = lookupAppLocalizations(const Locale('sw'));

  AppointmentSummaryDto appt(String status, {String? missedAt}) =>
      AppointmentSummaryDto.fromJson({
        'id': 'a1',
        'appointment_number': 'HD-1',
        'doctor_id': 'd1',
        'doctor_display_name': 'Dr. A',
        'primary_specialty': 'General',
        'modality': 'VIDEO',
        'status': status,
        'start_time': '2026-12-01T09:00:00Z',
        'end_time': '2026-12-01T09:15:00Z',
        'lapsed': true,
        if (missedAt != null) 'missed_at': missedAt,
      });

  test('a recorded missed consultation reads Missed, in both languages', () {
    final missed = appt('CONFIRMED', missedAt: '2026-12-01T10:16:00Z');
    expect(missed.missed, isTrue);
    expect(
        historyStatusLabel(en, missed.status,
            lapsed: missed.lapsed, missed: missed.missed),
        'Missed');
    expect(
        historyStatusLabel(sw, missed.status,
            lapsed: missed.lapsed, missed: missed.missed),
        'Imekosekana');
    // Not yet recorded: still "Time passed".
    final lapsed = appt('CONFIRMED');
    expect(
        historyStatusLabel(en, lapsed.status,
            lapsed: lapsed.lapsed, missed: lapsed.missed),
        'Time passed');
  });

  test('a missed peer session reads Missed; a completed one does not', () {
    PatientPeerRequestDto session(String status) =>
        PatientPeerRequestDto.fromJson({
          'id': 'r1',
          'peer_id': 'p1',
          'peer_name': 'Neema',
          'start_time': '2026-12-01T09:00:00Z',
          'end_time': '2026-12-01T09:30:00Z',
          'support_type': 'CHAT',
          'topic': 'Support',
          'status': status,
          'missed_at': '2026-12-01T10:31:00Z',
        });
    expect(peerStatusLabel(en, session('ACCEPTED').displayStatus), 'Missed');
    expect(
        peerStatusLabel(sw, session('ACCEPTED').displayStatus), 'Kimekosekana');
    expect(session('COMPLETED').displayStatus, 'COMPLETED');
  });
}
