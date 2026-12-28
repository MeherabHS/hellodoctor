// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/cache/saved_content.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/client_error_reporter.dart';
import '../../../core/network/connectivity_service.dart';
import '../../../core/validation/upload_validation.dart';
import '../../../core/video/call_reports.dart';
import '../home/home_models.dart';
import 'booking_models.dart';
import 'join_eligibility.dart';

/// Backs `GET /doctors/:id/slots`, `POST /appointments/book`, and
/// `POST /appointments/:id/prescriptions` (patient intake upload) — all
/// three fully real today (plan §5/§5b). Deliberately has no cache reads:
/// slot availability and booking are both write-adjacent, time-sensitive
/// operations where a stale offline read would actively mislead a patient
/// into thinking a slot is still open.
class BookingRepository {
  BookingRepository(this.api, {this.connectivity});
  final ApiClient api;
  final ConnectivityService? connectivity;

  bool get isOffline => connectivity?.isOffline == true;

  void requireOnline() {
    if (isOffline) {
      throw const ApiException(
          null, 'Internet connection is required for this action.',
          clientKind: 'NEEDS_INTERNET');
    }
  }

  dynamic _data(dynamic r) {
    final body = r.data;
    if (body is Map && body.containsKey('data')) return body['data'];
    return body;
  }

  List<dynamic> _listData(dynamic value) {
    if (value is List) return value;
    throw const FormatException('Unexpected response shape.');
  }

  Future<List<DoctorSlotDto>> slots(String doctorId) async {
    try {
      requireOnline();
      final raw = _listData(_data(await api.get('/doctors/$doctorId/slots')));
      return raw
          .map((e) =>
              DoctorSlotDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList()
        ..sort((a, b) => a.startTime.compareTo(b.startTime));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Booking', operation: 'load_slots');
      rethrow;
    }
  }

  /// Keeps a time for this patient while they confirm, two minutes at most.
  /// Null when the server could not be asked (or is older than this app):
  /// booking works without it.
  Future<SlotHold?> holdSlot(String doctorId, String slotId) async {
    try {
      final raw = _data(await api.post('/doctors/$doctorId/slots/$slotId/hold'))
          as Map<dynamic, dynamic>;
      final status = switch (raw['status']) {
        'HELD' => SlotHoldStatus.held,
        'BUSY' => SlotHoldStatus.busy,
        'TAKEN' => SlotHoldStatus.taken,
        _ => null,
      };
      if (status == null) return null;
      return (
        status: status,
        left: Duration(seconds: (raw['seconds_left'] as num?)?.toInt() ?? 0)
      );
    } catch (_) {
      return null;
    }
  }

  /// Opens the time to everyone again at once. If this fails it opens by
  /// itself when the two minutes are over.
  Future<void> releaseSlot(String doctorId, String slotId) async {
    try {
      await api.delete('/doctors/$doctorId/slots/$slotId/hold');
    } catch (_) {/* it ends by itself */}
  }

  /// [modality]: `'VIDEO'` or `'CHAT'`. [profileId]: `null` books for the
  /// caller's own self profile; a dependent's id scopes the appointment to
  /// that dependent instead (§5b — `AuthContext::acting_patient_profile_id`).
  Future<BookingResultDto> book({
    required String doctorId,
    required String slotId,
    required String modality,
    String? chiefComplaint,
    String? profileId,
  }) async {
    try {
      requireOnline();
      final raw =
          _data(await api.post('/appointments/book', idempotent: true, data: {
        'doctor_id': doctorId,
        'slot_id': slotId,
        'modality': modality,
        if (chiefComplaint != null && chiefComplaint.trim().isNotEmpty)
          'chief_complaint': chiefComplaint.trim(),
        if (profileId != null) 'profile_id': profileId,
      }));
      return BookingResultDto.fromJson(Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Booking', operation: 'book_appointment');
      rethrow;
    }
  }

  /// `POST /appointments/:id/prescriptions` — `idempotent: true` since a
  /// retried double-submit of the same file batch must not create duplicate
  /// documents. [files] must already satisfy [isValidIntakeImageCount] and
  /// use only [kAllowedIntakeMimeTypes]; their sizes are up to the caller
  /// (see `core/validation/upload_validation.dart`).
  Future<int> uploadIntake(
      String appointmentId, List<Map<String, String>> files,
      {void Function(int sent, int total)? onSendProgress}) async {
    try {
      requireOnline();
      final raw = _data(await api.post(
          '/appointments/$appointmentId/prescriptions',
          idempotent: true,
          upload: true,
          onSendProgress: onSendProgress,
          data: {'files': files}));
      final map = Map<String, dynamic>.from(raw as Map);
      return int.tryParse(map['uploaded_count']?.toString() ?? '') ??
          files.length;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Booking', operation: 'upload_intake');
      rethrow;
    }
  }

  /// `GET /appointments/:id/prescriptions` — this consultation's uploaded
  /// pages (metadata only) and whether they can still be changed. Never
  /// cached: a stale list could offer to remove a page that is already gone.
  Future<IntakeUploads> intakeUploads(String appointmentId) async {
    try {
      requireOnline();
      final raw =
          _data(await api.get('/appointments/$appointmentId/prescriptions'));
      return IntakeUploads.fromJson(Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Booking', operation: 'list_intake');
      rethrow;
    }
  }

  /// `DELETE /appointments/:id/prescriptions/:documentId` — removes one of
  /// the patient's own uploaded pages while the consultation still accepts
  /// uploads, so the right page can be uploaded instead.
  Future<void> removeIntake(String appointmentId, String documentId) async {
    try {
      requireOnline();
      _data(await api
          .delete('/appointments/$appointmentId/prescriptions/$documentId'));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Booking', operation: 'remove_intake');
      rethrow;
    }
  }

  /// `GET /appointments/:id` — used by the Waiting Room to poll for a status
  /// change while a patient waits (e.g. cancelled elsewhere). No caching:
  /// a stale read here could mislead a patient into waiting for a
  /// consultation that no longer exists.
  Future<AppointmentDetailDto> appointment(String appointmentId) async {
    try {
      requireOnline();
      final raw = _data(await api.get('/appointments/$appointmentId'));
      return AppointmentDetailDto.fromJson(
          Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'WaitingRoom', operation: 'poll_appointment');
      rethrow;
    }
  }

  /// `GET /appointments/:id` as a full summary (doctor, times, modality,
  /// status, outcome and server join eligibility), so a notification or
  /// history entry is always resolved from the latest server state rather
  /// than from what the notification said when it was sent. No caching.
  Future<AppointmentSummaryDto> appointmentSummary(String appointmentId) async {
    try {
      requireOnline();
      final raw = _data(await api.get('/appointments/$appointmentId'));
      return AppointmentSummaryDto.fromJson(
          Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Appointment', operation: 'resolve');
      rethrow;
    }
  }

  /// `GET /patients/me/appointments?status=…` — consultation history.
  /// One page of consultation history; a full page means there may be more.
  static const historyPageSize = 100;

  /// [status] is `upcoming` or `past`.
  /// The first page as last loaded, to show while it loads again. Opening an
  /// entry asks the server for its present state.
  List<AppointmentSummaryDto>? savedAppointments(String status,
          {String? profileId}) =>
      SavedContent.list(
          SavedContent.keyOf('/patients/me/appointments', {
            'status': status,
            'limit': historyPageSize,
            if (profileId != null) 'profile_id': profileId,
          }),
          AppointmentSummaryDto.fromJson);

  Future<List<AppointmentSummaryDto>> myAppointments(String status,
      {String? profileId, int offset = 0}) async {
    try {
      requireOnline();
      final query = {
        'status': status,
        'limit': historyPageSize,
        if (offset > 0) 'offset': offset,
        if (profileId != null) 'profile_id': profileId,
      };
      final raw =
          _data(await api.get('/patients/me/appointments', query: query));
      if (offset == 0) {
        SavedContent.write(
            SavedContent.keyOf('/patients/me/appointments', query), raw);
      }
      return (raw as List)
          .map((e) => AppointmentSummaryDto.fromJson(
              Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'ConsultationHistory', operation: 'load');
      rethrow;
    }
  }

  /// `POST /consultations/:id/telemetry/events` — real call-lifecycle
  /// telemetry (plan: "patient joined / disconnection / consultation start /
  /// finished"), the same event vocabulary and endpoint
  /// `ConsultationService::record_telemetry_events` already defines
  /// (`PATIENT_JOINED`, `PATIENT_DISCONNECTED`, `CALL_ENDED`, …) — this feeds
  /// the grievance system's own telemetry-based adjudication
  /// (`docs/STATE_MACHINES.md`'s `GrievanceState`: "Telemetry proves
  /// failure"). Requires a `consultation_sessions` row to already exist for
  /// this appointment, which only [mintRtcToken] creates — callers must mint
  /// before submitting events. Best-effort by design: a telemetry failure
  /// must never interrupt or fail the call experience itself, so every call
  /// site treats this as fire-and-forget, never awaited into a user-visible
  /// error path.
  Future<void> submitTelemetryEvents(
          String appointmentId, List<Map<String, dynamic>> events) =>
      _callReports.send(() async {
        requireOnline();
        await api.post('/consultations/$appointmentId/telemetry/events',
            data: {'events': events});
      },
          // Intentionally swallowed, not rethrown: see the comment above.
          (error, stack) => ClientErrorReporter.observe(error, stack,
              screen: 'Telehealth', operation: 'call_telemetry'));
  final _callReports = CallReports();

  /// `GET /consultations/:id/join-eligibility` — the server's authoritative,
  /// read-only answer to "may I enter this room now?" (same policy and
  /// authorization as the token mint; issues no token, creates no session).
  Future<JoinEligibility> joinEligibility(String appointmentId) async {
    try {
      requireOnline();
      final raw = _data(
          await api.get('/consultations/$appointmentId/join-eligibility'));
      final parsed = JoinEligibility.tryParse(raw);
      if (parsed == null) {
        throw const FormatException('Unexpected response shape.');
      }
      return parsed;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'WaitingRoom', operation: 'join_eligibility');
      rethrow;
    }
  }

  /// `POST /consultations/:id/rtc-token` — mirrors `apps/mobile`'s
  /// `DoctorRepository.rtcToken` exactly (same endpoint, same response
  /// shape). Only mints a session; never renders fake media (plan §8, real
  /// Agora join deferred).
  Future<RtcSessionDto> mintRtcToken(String appointmentId) async {
    try {
      requireOnline();
      final raw =
          _data(await api.post('/consultations/$appointmentId/rtc-token'));
      return RtcSessionDto.fromJson(Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Telehealth', operation: 'mint_rtc_token');
      rethrow;
    }
  }
}
