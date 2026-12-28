// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter_bloc/flutter_bloc.dart';

import 'booking_repository.dart';
import 'join_eligibility.dart';

/// Appointment statuses a Waiting Room session can no longer act on — no
/// further polling or joining makes sense once here.
const kWaitingRoomTerminalStatuses = {
  'CANCELLED',
  'COMPLETED',
  'EXPIRED',
  'PREMATURE_TERMINATION',
  'DISPUTED',
};

class WaitingRoomState {
  const WaitingRoomState({
    required this.status,
    this.terminal = false,
    this.clinicalOutcome,
    this.completedAt,
    this.join,
    this.doctorInCall = false,
  });
  final String status;
  final bool terminal;
  final String? clinicalOutcome, completedAt;

  /// Server-derived join eligibility for a video appointment; `null` when not
  /// yet known (older backend / not fetched), in which case nothing is locked
  /// client-side and the server decides at token time.
  final JoinEligibility? join;

  /// The doctor is in the call, waiting for the patient.
  final bool doctorInCall;

  /// The moment to say "join now": the doctor is in and the room is open.
  bool get doctorIsWaiting => doctorInCall && !terminal && joinIsOpen(join);

  WaitingRoomState copyWith({
    String? status,
    bool? terminal,
    String? clinicalOutcome,
    String? completedAt,
    JoinEligibility? join,
    bool? doctorInCall,
  }) =>
      WaitingRoomState(
        status: status ?? this.status,
        terminal: terminal ?? this.terminal,
        clinicalOutcome: clinicalOutcome ?? this.clinicalOutcome,
        completedAt: completedAt ?? this.completedAt,
        join: join ?? this.join,
        doctorInCall: doctorInCall ?? this.doctorInCall,
      );
}

/// Owns one Waiting Room session's polled status (M5). Constructed fresh per
/// push of [WaitingRoomPage] — this is a one-screen concern, not cross-tab
/// state. There is no patient-initiated cancellation: the product explicitly
/// does not allow cancelling a booked consultation, so this cubit is
/// read-only by design, not a scoped-down version of one that writes.
class WaitingRoomCubit extends Cubit<WaitingRoomState> {
  WaitingRoomCubit(
    this.repo, {
    required this.appointmentId,
    required String initialStatus,
    JoinEligibility? initialJoin,
    this.trackJoin = false,
  }) : super(WaitingRoomState(
          status: initialStatus,
          terminal: kWaitingRoomTerminalStatuses.contains(initialStatus),
          join: initialJoin,
        ));
  final BookingRepository repo;
  final String appointmentId;

  /// Video rooms only: also refresh the server's join eligibility on every poll
  /// (so a server-side state change, or the window opening, is picked up).
  final bool trackJoin;

  /// The last [poll] got no answer: the next ones wait longer.
  bool pollFailed = false;

  /// Best-effort background refresh — a transient failure must not surface
  /// as an error the patient didn't act on, and must not flip `terminal`
  /// based on stale/absent data.
  Future<void> poll() async {
    if (state.terminal) return;
    try {
      final detail = await repo.appointment(appointmentId);
      pollFailed = false;
      if (isClosed) return;
      JoinEligibility? join;
      final terminal = kWaitingRoomTerminalStatuses.contains(detail.status);
      if (trackJoin && !terminal) {
        try {
          // Comes with the appointment; asked for only when it did not.
          join = detail.join ?? await repo.joinEligibility(appointmentId);
        } catch (_) {
          // Keep the last known eligibility; the server still decides at token time.
        }
      }
      if (isClosed) return;
      emit(state.copyWith(
        status: detail.status,
        terminal: terminal,
        clinicalOutcome: detail.clinicalOutcome,
        completedAt: detail.completedAt,
        join: join,
        doctorInCall: detail.doctorInCall,
      ));
    } catch (_) {
      // Intentionally silent — see doc comment above.
      pollFailed = true;
    }
  }
}
