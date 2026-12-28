// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/l10n/patient_display.dart';
import '../booking/join_eligibility.dart';

typedef Json = Map<String, dynamic>;

String _textOf(dynamic value, [String fallback = '']) =>
    value == null ? fallback : value.toString();
String? _optionalText(dynamic value) => value?.toString();

/// Mirrors one row of `GET /patients/me/appointments`
/// (`services/backend/src/api/v1/patient_handlers.rs::list_own_appointments`).
class AppointmentSummaryDto {
  const AppointmentSummaryDto({
    required this.id,
    required this.appointmentNumber,
    required this.doctorId,
    required this.doctorDisplayName,
    required this.primarySpecialty,
    required this.modality,
    required this.status,
    required this.startTime,
    required this.endTime,
    this.hasPhoto = false,
    this.photoUpdatedAt,
    this.clinicalOutcome,
    this.completedAt,
    this.chatExpiresAt,
    this.chatLocked,
    this.chatHasMessages = false,
    this.consultationSessionStatus,
    this.consultationRecoveryState,
    this.emptyRoomDeadline,
    this.patientPresent,
    this.doctorPresent,
    this.join,
    this.lapsed = false,
    this.missedAt,
  });

  final String id,
      appointmentNumber,
      doctorId,
      doctorDisplayName,
      primarySpecialty,
      modality,
      status;
  final DateTime startTime, endTime;
  final DateTime? chatExpiresAt;
  final bool? chatLocked;

  /// Somebody wrote in this consultation's chat.
  final bool chatHasMessages;
  final String? consultationSessionStatus, consultationRecoveryState;
  final DateTime? emptyRoomDeadline;
  final bool? patientPresent, doctorPresent;

  /// Server-derived join eligibility (authoritative policy); `null` from an
  /// older backend.
  final JoinEligibility? join;

  /// Server-decided: the booking's time passed and nobody started it. It
  /// still says CONFIRMED, but it is over: never upcoming, never a waiting
  /// room.
  final bool lapsed;

  /// Recorded by the server once the joining window closed and the
  /// consultation never took place; the status stays CONFIRMED.
  final DateTime? missedAt;
  bool get missed =>
      missedAt != null && const ['CONFIRMED', 'WAITING'].contains(status);
  final bool hasPhoto;
  final DateTime? photoUpdatedAt;

  /// Mirrors `PublicDoctorDto.initials` (`directory_models.dart`) — kept as
  /// its own copy rather than a shared mixin since the two DTOs otherwise
  /// have no relationship and this is the only field they'd share.
  String get doctorInitials {
    final words = doctorDisplayName
        .replaceAll('Dr.', '')
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) return words.first.substring(0, 1).toUpperCase();
    return (words.first.substring(0, 1) + words.last.substring(0, 1))
        .toUpperCase();
  }

  /// When the chat of a chat consultation booked for later unlocks; null once
  /// it may be written in. It opens with the server's window, as a video room
  /// does. [saved]: a copy kept on the phone, whose server clock has stopped,
  /// so the phone's own is used.
  DateTime? chatOpensAt({bool saved = false, DateTime? now}) {
    final window = join;
    if (modality != 'CHAT' ||
        lapsed ||
        window == null ||
        !const ['CONFIRMED', 'WAITING'].contains(status)) {
      return null;
    }
    return _clock(saved, now).isBefore(window.joinOpenAt)
        ? window.joinOpenAt
        : null;
  }

  Duration untilChatOpens({bool saved = false, DateTime? now}) =>
      chatOpensAt(saved: saved, now: now)?.difference(_clock(saved, now)) ??
      Duration.zero;

  DateTime _clock(bool saved, DateTime? now) =>
      saved ? (now ?? DateTime.now()).toUtc() : join!.serverNow(now);

  bool get hasActiveConsultation =>
      modality == 'VIDEO' &&
      status == 'IN_CONSULTATION' &&
      consultationRecoveryState != 'NEEDS_REVIEW' &&
      const ['INITIALIZED', 'ACTIVE'].contains(consultationSessionStatus);
  bool get isWaitingForReconnect =>
      hasActiveConsultation && consultationRecoveryState == 'GRACE_PERIOD';
  final String? clinicalOutcome, completedAt;

  factory AppointmentSummaryDto.fromJson(Json j) => AppointmentSummaryDto(
        id: _textOf(j['id']),
        appointmentNumber: _textOf(j['appointment_number']),
        doctorId: _textOf(j['doctor_id']),
        doctorDisplayName: patientDoctorName(_textOf(j['doctor_display_name'])),
        primarySpecialty: _textOf(j['primary_specialty']),
        hasPhoto: j['profile_picture_size_bytes'] != null,
        photoUpdatedAt:
            DateTime.tryParse(_textOf(j['profile_picture_updated_at'], '')),
        modality: _textOf(j['modality']),
        status: _textOf(j['status']),
        chatExpiresAt: DateTime.tryParse(_textOf(j['chat_expires_at'])),
        chatLocked: j['chat_locked'] as bool?,
        chatHasMessages: j['chat_has_messages'] == true,
        consultationSessionStatus:
            _optionalText(j['consultation_session_status']),
        consultationRecoveryState:
            _optionalText(j['consultation_recovery_state']),
        emptyRoomDeadline:
            DateTime.tryParse(_textOf(j['empty_room_deadline']))?.toLocal(),
        patientPresent: j['patient_present'] as bool?,
        doctorPresent: j['doctor_present'] as bool?,
        join: JoinEligibility.tryParse(j['join']),
        lapsed: j['lapsed'] == true,
        missedAt: DateTime.tryParse(_textOf(j['missed_at'])),
        startTime: DateTime.tryParse(_textOf(j['start_time']))?.toLocal() ??
            DateTime.fromMillisecondsSinceEpoch(0),
        endTime: DateTime.tryParse(_textOf(j['end_time']))?.toLocal() ??
            DateTime.fromMillisecondsSinceEpoch(0),
        clinicalOutcome: _optionalText(j['clinical_outcome']),
        completedAt: _optionalText(j['completed_at']),
      );
}
