// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/time/server_clock.dart';
import '../../core/video/join_eligibility.dart';

typedef Json = Map<String, dynamic>;

String textOf(dynamic value, [String fallback = '']) =>
    value == null ? fallback : value.toString();
String? optionalText(dynamic value) => value?.toString();

class AppointmentDto {
  const AppointmentDto(
      {required this.id,
      required this.status,
      required this.lifecycle,
      this.number,
      this.patientId,
      this.patientName,
      this.modality,
      this.start,
      this.end,
      this.historyFrom,
      this.historyUntil,
      this.historyActive,
      this.complaint,
      this.completedAt,
      this.conversationId,
      this.chatExpiresAt,
      this.chatLocked,
      this.consultationSessionStatus,
      this.consultationRecoveryState,
      this.emptyRoomDeadline,
      this.patientPresent,
      this.doctorPresent,
      this.join,
      this.clinicalOutcome,
      this.rx,
      this.missedAt,
      this.queueActionable = true});
  final bool queueActionable;

  /// Recorded by the server once the joining window closed and the
  /// consultation never took place (`missed_at`); the status stays CONFIRMED.
  final DateTime? missedAt;
  bool get isMissed =>
      missedAt != null && const ['CONFIRMED', 'WAITING'].contains(status);

  /// The server's prescription decision for this consultation (`rx` on the
  /// doctor queue); `null` from an older backend.
  final RxEligibility? rx;

  /// Server-recorded outcome once completed (COMPLETED_WITH_RX,
  /// COMPLETED_NO_RX, REFERRED, ESCALATED).
  final String? clinicalOutcome;

  /// The prescription decision is final: an Rx was dispatched or "no Rx
  /// needed" was recorded. The server refuses further pages either way.
  bool get rxDecided =>
      status == 'COMPLETED' &&
      const ['COMPLETED_WITH_RX', 'COMPLETED_NO_RX'].contains(clinicalOutcome);

  /// Server-derived join eligibility (authoritative policy); `null` from an
  /// older backend, in which case nothing is locked client-side.
  final JoinEligibility? join;

  /// A video room that is outside the server-authorized join window.
  bool get joinBlocked => modality == 'VIDEO' && !joinIsOpen(join);

  /// "Room opens at 11:24 PM EAT" / "Joining window closed" — `null` when open.
  String? get joinLockedLabel {
    final j = join;
    if (!joinBlocked || j == null) return null;
    switch (j.gate()) {
      case JoinGateState.locked:
        return 'Room opens at ${formatEatDateTime(j.joinOpenAt)}';
      case JoinGateState.closed:
        return 'Joining window closed';
      default:
        return 'Consultation cannot be joined';
    }
  }

  bool get isQueueActionable =>
      queueActionable &&
      const ['CONFIRMED', 'WAITING', 'IN_CONSULTATION'].contains(status);
  final String? conversationId;
  final DateTime? chatExpiresAt;
  final bool? chatLocked;
  final String? consultationSessionStatus, consultationRecoveryState;
  final DateTime? emptyRoomDeadline;
  final bool? patientPresent, doctorPresent;
  bool get hasActiveConsultation =>
      modality == 'VIDEO' &&
      status == 'IN_CONSULTATION' &&
      consultationRecoveryState != 'NEEDS_REVIEW' &&
      const ['INITIALIZED', 'ACTIVE'].contains(consultationSessionStatus);
  bool get isWaitingForReconnect =>
      hasActiveConsultation && consultationRecoveryState == 'GRACE_PERIOD';
  bool get chatClosed =>
      chatLocked == true ||
      (chatExpiresAt?.isBefore(ServerClock.now()) ?? false);
  bool get isChat => modality == 'CHAT';
  bool get canStart =>
      const ['CONFIRMED', 'WAITING', 'IN_CONSULTATION'].contains(status) &&
      !(modality == 'VIDEO' && status == 'WAITING') &&
      const ['CHAT', 'VIDEO'].contains(modality) &&
      !(isChat && chatClosed);
  String get startLabel =>
      isChat ? 'Start chat consultation' : 'Start video consultation';
  final String id, status, lifecycle;
  final String? number,
      patientId,
      patientName,
      modality,
      complaint,
      completedAt;
  final DateTime? start, end, historyFrom, historyUntil;
  final bool? historyActive;
  factory AppointmentDto.fromJson(Json j) => AppointmentDto(
      id: textOf(j['id'] ?? j['appointment_id']),
      number: optionalText(j['appointment_number']),
      patientId: optionalText(j['patient_id']),
      patientName: optionalText(j['patient_display_name'] ?? j['patient_name']),
      modality: optionalText(j['modality']),
      status: textOf(j['status']),
      lifecycle: textOf(j['doctor_lifecycle'] ?? j['status']),
      start: DateTime.tryParse(textOf(j['start_time'])),
      end: DateTime.tryParse(textOf(j['end_time'])),
      historyFrom: DateTime.tryParse(textOf(j['history_access_from'])),
      historyUntil: DateTime.tryParse(textOf(j['history_access_until'])),
      historyActive: j['history_access_active'] as bool?,
      complaint: optionalText(j['chief_complaint'] ?? j['clinical_outcome']),
      completedAt: optionalText(j['completed_at']),
      conversationId: optionalText(j['conversation_id']),
      chatExpiresAt: DateTime.tryParse(textOf(j['chat_expires_at'])),
      chatLocked: j['chat_locked'] as bool?,
      consultationSessionStatus: optionalText(j['consultation_session_status']),
      consultationRecoveryState: optionalText(j['consultation_recovery_state']),
      emptyRoomDeadline: DateTime.tryParse(textOf(j['empty_room_deadline'])),
      patientPresent: j['patient_present'] as bool?,
      doctorPresent: j['doctor_present'] as bool?,
      join: JoinEligibility.tryParse(j['join']),
      clinicalOutcome: optionalText(j['clinical_outcome']),
      rx: RxEligibility.tryParse(j['rx']),
      missedAt: DateTime.tryParse(textOf(j['missed_at'])),
      queueActionable: j['queue_actionable'] == true);
}

/// Whether the doctor can send a prescription for a consultation, as the
/// server decides it (`prescription_service::doctor_rx_decision`): the apps
/// display this instead of re-deriving the rule.
class RxEligibility {
  const RxEligibility(
      {required this.allowed,
      required this.reason,
      this.message = '',
      this.closesAt});

  /// `OK`, `NOT_STARTED`, `WINDOW_CLOSED`, `DECIDED` or `UNAVAILABLE`.
  final String reason;
  final bool allowed;

  /// Why not, in words, when [allowed] is false.
  final String message;

  /// The deadline of a completed consultation's 24-hour window.
  final DateTime? closesAt;

  static RxEligibility? tryParse(dynamic value) {
    if (value is! Map) return null;
    return RxEligibility(
        allowed: value['allowed'] == true,
        reason: textOf(value['reason']),
        message: textOf(value['message']),
        closesAt: DateTime.tryParse(textOf(value['closes_at']))?.toUtc());
  }
}

class SlotDto {
  const SlotDto(
      {required this.id,
      required this.status,
      this.start,
      this.end,
      this.appointmentId,
      this.patientId,
      this.patientName,
      this.bookable = true});
  final String id, status;
  final bool bookable;
  final DateTime? start, end;
  final String? appointmentId, patientId, patientName;
  factory SlotDto.fromJson(Json j) => SlotDto(
      id: textOf(j['id']),
      status: textOf(j['status']),
      bookable: j['bookable'] == true,
      start: DateTime.tryParse(textOf(j['start_time'])),
      end: DateTime.tryParse(textOf(j['end_time'])),
      appointmentId: optionalText(j['appointment_id']),
      patientId: optionalText(j['patient_id']),
      patientName: optionalText(j['patient_display_name']));
}

class ChatDto {
  const ChatDto(
      {required this.id,
      this.appointmentId,
      this.patientId,
      this.patientName,
      this.lastMessageAt,
      this.expiresAt,
      this.locked,
      this.modality,
      this.appointmentStatus});
  final String id;
  final String? appointmentId, patientId, patientName, lastMessageAt, expiresAt;
  final String? modality, appointmentStatus;
  bool get isClosed =>
      locked == true ||
      (DateTime.tryParse(expiresAt ?? '')?.isBefore(ServerClock.now()) ??
          false) ||
      const [
        'CANCELLED',
        'EXPIRED',
        'PREMATURE_TERMINATION',
        'DISPUTED',
      ].contains(appointmentStatus);
  String get actionLabel => isClosed
      ? 'View consultation history'
      : modality == 'CHAT' && lastMessageAt == null
          ? 'Start chat consultation'
          : 'Open chat';
  final bool? locked;
  factory ChatDto.fromJson(Json j) => ChatDto(
      id: textOf(j['id']),
      appointmentId: optionalText(j['appointment_id']),
      patientId: optionalText(j['patient_id']),
      patientName: optionalText(j['patient_display_name']),
      lastMessageAt: optionalText(j['last_message_at']),
      expiresAt: optionalText(j['expires_at']),
      locked: j['is_locked'] as bool?,
      modality: optionalText(j['modality']),
      appointmentStatus: optionalText(j['appointment_status']));
}

class MessageDto {
  const MessageDto(
      {required this.id,
      required this.content,
      required this.sentAt,
      this.senderId,
      this.attachmentId,
      this.attachmentSize});
  final String id, content, sentAt;
  final String? senderId, attachmentId;
  final int? attachmentSize;
  factory MessageDto.fromJson(Json j) => MessageDto(
      id: textOf(j['id']),
      content: textOf(j['content']),
      sentAt: textOf(j['sent_at']),
      senderId: optionalText(j['sender_id']),
      attachmentId: optionalText(j['attachment_id']),
      attachmentSize: (j['attachment'] as Map?)?['size_bytes'] as int?);
}

class QnaDto {
  const QnaDto(
      {required this.id,
      required this.question,
      required this.status,
      this.category,
      this.createdAt,
      this.answer,
      this.answeringDoctor,
      this.answeredAt});
  final String id, question, status;

  /// [answeringDoctor]: who answered, on the Peer Navigators' list a peer.
  final String? category, createdAt, answer, answeringDoctor, answeredAt;
  factory QnaDto.fromJson(Json j) => QnaDto(
      id: textOf(j['id']),
      question: textOf(j['question_text']),
      status: textOf(j['status'], 'OPEN'),
      category: optionalText(j['category']),
      createdAt: optionalText(j['created_at']),
      answer: optionalText(j['answer_text']),
      answeringDoctor:
          optionalText(j['answering_doctor'] ?? j['answering_peer']),
      answeredAt: optionalText(j['answered_at']));
}

class ProfileDto {
  const ProfileDto(
      {required this.name,
      required this.license,
      required this.hospital,
      required this.specialty,
      required this.verificationStatus,
      required this.qualifications,
      this.licenseAuthority = 'KMPDC',
      this.licenseCountry = 'KE',
      this.reviewNote,
      this.pendingName,
      this.userId});
  final String name, license, hospital, specialty;
  final String verificationStatus, licenseAuthority, licenseCountry;
  final String? reviewNote;

  /// The new name of a verified doctor, while an Admin compares it with the
  /// KMPDC register. Patients go on seeing [name].
  final String? pendingName;
  bool get verified => verificationStatus == 'VERIFIED';
  String get verificationLabel => switch (verificationStatus) {
        'VERIFIED' => 'Verified',
        'REJECTED' => 'Rejected',
        'PENDING' => 'Pending review',
        _ => 'Verification unavailable',
      };
  final List<String> qualifications;
  // The doctor's own `users.id` — distinct from the doctor_profile id used
  // elsewhere. Lets the UI tell apart a doctor-authored vs. patient-authored
  // chat message, since chat_messages.sender_id is FK'd to users(id).
  final String? userId;
  factory ProfileDto.fromJson(Json j) => ProfileDto(
      name: textOf(j['full_name']),
      license: textOf(j['license_number']),
      hospital: textOf(j['current_hospital']),
      specialty: textOf(j['primary_specialty']),
      verificationStatus: textOf(j['professional_verification_status']),
      licenseAuthority: textOf(j['license_authority']),
      licenseCountry: textOf(j['license_country']),
      reviewNote: optionalText(j['professional_verification_note']),
      pendingName: optionalText(j['pending_name']),
      qualifications: (j['qualifications'] as List? ?? const [])
          .map((e) => e.toString())
          .toList(),
      userId: optionalText(j['user_id']));
}

int compareMessageInstants(String left, String right) {
  final a = DateTime.tryParse(left), b = DateTime.tryParse(right);
  return a != null && b != null ? a.compareTo(b) : left.compareTo(right);
}
