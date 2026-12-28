// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import '../../../core/l10n/app_words.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/network/api_client.dart';
import 'booking_models.dart';
import 'booking_repository.dart';

const _unset = Object();

/// Why a chosen time was unchosen: someone else is confirming it ([busy]), it
/// was booked or closed ([taken]), or the patient's two minutes ended ([over]).
enum SlotNote { busy, taken, over }

class BookingState {
  const BookingState({
    this.loadingSlots = false,
    this.slotsError,
    this.slots = const [],
    this.selectedDate,
    this.selectedSlotId,
    this.chiefComplaint = '',
    this.submitting = false,
    this.submitError,
    this.holdUntil,
    this.slotNote,
    this.result,
    this.uploading = false,
    this.uploadError,
    this.uploadedCount,
  });
  final bool loadingSlots, submitting, uploading;
  final String? slotsError, submitError, uploadError, selectedSlotId;
  final List<DoctorSlotDto> slots;
  final DateTime? selectedDate;
  final String chiefComplaint;
  final BookingResultDto? result;
  final int? uploadedCount;

  /// The chosen time is kept for this patient until then.
  final DateTime? holdUntil;

  /// Why the time they chose is no longer chosen.
  final SlotNote? slotNote;

  /// Slots grouped by calendar day — the prototype's date-slider cards
  /// (`view-4`'s `.date-slider`), but built from real distinct dates present
  /// in the actual slot list rather than six hardcoded placeholder days.
  List<DateTime> get availableDates {
    final seen = <DateTime>{};
    for (final s in slots) {
      seen.add(DateTime(s.startTime.year, s.startTime.month, s.startTime.day));
    }
    final list = seen.toList()..sort();
    return list;
  }

  List<DoctorSlotDto> get slotsForSelectedDate {
    final date = selectedDate;
    if (date == null) return const [];
    return slots
        .where((s) =>
            s.startTime.year == date.year &&
            s.startTime.month == date.month &&
            s.startTime.day == date.day)
        .toList();
  }

  /// "Proceed" stays disabled until both a date and a slot on that date are
  /// actually selected, not merely pre-highlighted by default.
  bool get canProceed =>
      selectedDate != null &&
      selectedSlotId != null &&
      !loadingSlots &&
      slotsError == null &&
      !submitting &&
      result == null;

  BookingState copyWith({
    bool? loadingSlots,
    Object? slotsError = _unset,
    List<DoctorSlotDto>? slots,
    Object? selectedDate = _unset,
    Object? selectedSlotId = _unset,
    String? chiefComplaint,
    bool? submitting,
    Object? submitError = _unset,
    Object? holdUntil = _unset,
    Object? slotNote = _unset,
    Object? result = _unset,
    bool? uploading,
    Object? uploadError = _unset,
    Object? uploadedCount = _unset,
  }) =>
      BookingState(
        loadingSlots: loadingSlots ?? this.loadingSlots,
        slotsError: identical(slotsError, _unset)
            ? this.slotsError
            : slotsError as String?,
        slots: slots ?? this.slots,
        selectedDate: identical(selectedDate, _unset)
            ? this.selectedDate
            : selectedDate as DateTime?,
        selectedSlotId: identical(selectedSlotId, _unset)
            ? this.selectedSlotId
            : selectedSlotId as String?,
        chiefComplaint: chiefComplaint ?? this.chiefComplaint,
        submitting: submitting ?? this.submitting,
        submitError: identical(submitError, _unset)
            ? this.submitError
            : submitError as String?,
        holdUntil: identical(holdUntil, _unset)
            ? this.holdUntil
            : holdUntil as DateTime?,
        slotNote:
            identical(slotNote, _unset) ? this.slotNote : slotNote as SlotNote?,
        result: identical(result, _unset)
            ? this.result
            : result as BookingResultDto?,
        uploading: uploading ?? this.uploading,
        uploadError: identical(uploadError, _unset)
            ? this.uploadError
            : uploadError as String?,
        uploadedCount: identical(uploadedCount, _unset)
            ? this.uploadedCount
            : uploadedCount as int?,
      );
}

/// Owns one booking attempt for one (doctor, modality) pair — constructed
/// fresh per push of [PatientBookingPage], not a root-level cubit, since a
/// booking-in-progress has no reason to survive leaving that screen.
class BookingCubit extends Cubit<BookingState> {
  BookingCubit(this.repo, {required this.doctorId, required this.modality})
      : super(const BookingState());
  final BookingRepository repo;
  final String doctorId;
  final String modality;

  int _slotsGeneration = 0;

  /// The time last asked for, while it is not known whether it was booked. It
  /// stays on offer although the server may no longer list it (it may be this
  /// patient's own by now): choosing it again finds out.
  DoctorSlotDto? _unanswered;

  /// The time the server was last asked to keep, until that is over.
  String? _asked;
  bool _asking = false;
  Timer? _holdTimer;

  /// Asks the server to keep the chosen time. One request at a time, ending
  /// with the time chosen last: overtaking answers would keep the wrong one.
  Future<void> _hold() async {
    if (_asking) return;
    _asking = true;
    try {
      while (!isClosed && !state.submitting && state.result == null) {
        final slotId = state.selectedSlotId;
        // A time that may already be booked by them can't be kept.
        if (slotId == null || slotId == _asked || slotId == _unanswered?.id) {
          return;
        }
        _asked = slotId;
        final hold = await repo.holdSlot(doctorId, slotId);
        final chosen = state.selectedSlotId == slotId;
        final booking = state.submitting || state.result != null;
        if (chosen && !isClosed) {
          _show(hold);
        } else if (hold?.status == SlotHoldStatus.held &&
            !(chosen && booking)) {
          // They left or chose otherwise before the answer came.
          await repo.releaseSlot(doctorId, slotId);
        }
      }
    } finally {
      _asking = false;
    }
  }

  void _show(SlotHold? hold) {
    // Confirmed already: the server's answer to that decides.
    if (hold == null || state.submitting || state.result != null) return;
    if (hold.status == SlotHoldStatus.held) {
      _holdTimer?.cancel();
      _holdTimer = Timer(hold.left, _holdOver);
      emit(state.copyWith(holdUntil: DateTime.now().add(hold.left)));
      return;
    }
    _loseChoice(
        hold.status == SlotHoldStatus.busy ? SlotNote.busy : SlotNote.taken);
  }

  void _holdOver() {
    if (isClosed || state.result != null) return;
    if (state.submitting || state.selectedSlotId == null) {
      _forgetHold();
      emit(state.copyWith(holdUntil: null));
    } else {
      _loseChoice(SlotNote.over);
    }
  }

  void _loseChoice(SlotNote note) {
    _forgetHold();
    emit(state.copyWith(selectedSlotId: null, holdUntil: null, slotNote: note));
    unawaited(loadSlots(quiet: true));
  }

  void _forgetHold() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _asked = null;
  }

  /// Gives a time that is not going to be booked back to everyone.
  void _letGo() {
    final slotId = _asked;
    final held = state.holdUntil != null;
    _forgetHold();
    if (slotId != null && held && !state.submitting && state.result == null) {
      unawaited(repo.releaseSlot(doctorId, slotId));
    }
  }

  @override
  Future<void> close() {
    // Still being asked for: [_hold] gives it back when the answer comes.
    if (!_asking) _letGo();
    _holdTimer?.cancel();
    return super.close();
  }

  /// [quiet]: the times on the page are brought up to date where they are.
  /// Taken ones leave, new ones appear, and the chosen day and time stay. (The
  /// page went back to a loading box and the first day every 30 seconds.)
  Future<void> loadSlots({bool quiet = false}) async {
    if (quiet && (state.loadingSlots || state.slotsError != null)) return;
    final generation = ++_slotsGeneration;
    final chosen = quiet ? null : state.selectedSlotId;
    if (!quiet) {
      emit(state.copyWith(
          loadingSlots: true,
          slotsError: null,
          slots: const [],
          selectedSlotId: null));
    }
    try {
      final listed = await repo.slots(doctorId);
      if (isClosed || generation != _slotsGeneration) return;
      final unanswered = _unanswered;
      final slots =
          unanswered == null || listed.any((slot) => slot.id == unanswered.id)
              ? listed
              : ([...listed, unanswered]
                ..sort((a, b) => a.startTime.compareTo(b.startTime)));
      final dates = <DateTime>{};
      for (final s in slots) {
        dates.add(
            DateTime(s.startTime.year, s.startTime.month, s.startTime.day));
      }
      final firstDate = dates.isEmpty ? null : (dates.toList()..sort()).first;
      // Read now: a time chosen while this was loading counts.
      final previousId = state.selectedSlotId ?? chosen;
      DoctorSlotDto? preserved;
      for (final slot in slots) {
        if (slot.id == previousId) {
          preserved = slot;
          break;
        }
      }
      final selectedDate = preserved == null
          ? (dates.contains(state.selectedDate)
              ? state.selectedDate
              : firstDate)
          : DateTime(preserved.startTime.year, preserved.startTime.month,
              preserved.startTime.day);
      // The chosen time left the list: say so instead of just unchoosing it.
      final gone = previousId != null && preserved == null;
      if (gone) _forgetHold();
      emit(state.copyWith(
        loadingSlots: false,
        slots: slots,
        selectedDate: selectedDate,
        selectedSlotId: preserved?.id,
        holdUntil: gone ? null : state.holdUntil,
        slotNote:
            gone && state.submitError == null ? SlotNote.taken : state.slotNote,
      ));
    } catch (e) {
      if (isClosed || generation != _slotsGeneration || quiet) return;
      emit(state.copyWith(
        loadingSlots: false,
        slotsError: e is ApiException
            ? e.userMessage
            : say((t) => t.errSlotsLoad, 'Unable to load available slots.'),
      ));
    }
  }

  // While a booking is being confirmed the choice is fixed (bug audit F3:
  // a tap mid-confirm changed or cleared the slot being booked).
  void selectDate(DateTime date) {
    if (state.submitting || state.selectedDate == date) return;
    _letGo();
    emit(state.copyWith(
        selectedDate: date,
        selectedSlotId: null,
        holdUntil: null,
        slotNote: null));
  }

  void selectSlot(String slotId) {
    if (state.submitting || slotId == state.selectedSlotId) return;
    // The server lets go of the time kept before when it is asked for this.
    _holdTimer?.cancel();
    if (!_asking) _asked = null;
    emit(state.copyWith(
        selectedSlotId: slotId,
        holdUntil: null,
        slotNote: null,
        submitError: null));
    unawaited(_hold());
  }

  void setChiefComplaint(String value) =>
      emit(state.copyWith(chiefComplaint: value));

  /// [profileId]: the id to book for (`null` = self) — resolved by the
  /// caller from the active Family Profiles selection (§5b), threaded
  /// through rather than owned here, since this cubit has no visibility into
  /// `FamilyProfilesCubit`.
  Future<bool> submit({String? profileId}) async {
    if (!state.canProceed) return false;
    final slotId = state.selectedSlotId!;
    final slot = state.slots.where((slot) => slot.id == slotId).firstOrNull;
    emit(state.copyWith(submitting: true, submitError: null, slotNote: null));
    bool booked(BookingResultDto result) {
      _unanswered = null;
      _forgetHold();
      if (!isClosed) emit(state.copyWith(submitting: false, result: result));
      return true;
    }

    try {
      return booked(await repo.book(
        doctorId: doctorId,
        slotId: slotId,
        modality: modality,
        chiefComplaint: state.chiefComplaint,
        profileId: profileId,
      ));
    } catch (e) {
      final unknown = e is ApiException && e.outcomeUnknown;
      final refused = e is ApiException && e.status == 409 && !unknown;
      if (slot != null && (unknown || refused)) {
        final own = await _ownBooking(slot, profileId);
        if (own != null) return booked(own);
      }
      _unanswered = unknown ? slot : null;
      // Taken, or perhaps booked: either way no longer a time that is kept.
      if (refused || _unanswered != null) _forgetHold();
      if (isClosed) return false;
      emit(state.copyWith(
        submitting: false,
        holdUntil: _asked == null ? null : state.holdUntil,
        submitError: e is ApiException
            ? e.userMessage
            : say((t) => t.errBookingComplete,
                'Unable to complete this booking.'),
      ));
      // A time that was just taken leaves the page at once.
      if (refused) unawaited(loadSlots(quiet: true));
      return false;
    }
  }

  /// This patient's own booking of [slot], if there is one: made although its
  /// answer never came, or by an earlier try with other words.
  Future<BookingResultDto?> _ownBooking(
      DoctorSlotDto slot, String? profileId) async {
    try {
      final upcoming = await repo
          .myAppointments('upcoming', profileId: profileId)
          .timeout(const Duration(seconds: 10));
      for (final a in upcoming) {
        if (a.doctorId == doctorId &&
            a.startTime.isAtSameMomentAs(slot.startTime)) {
          return BookingResultDto(
              appointmentId: a.id,
              appointmentNumber: a.appointmentNumber,
              status: a.status);
        }
      }
    } catch (_) {/* Not known: the message about the booking stays. */}
    return null;
  }

  Future<bool> uploadIntake(List<Map<String, String>> files) async {
    final appointmentId = state.result?.appointmentId;
    if (appointmentId == null || state.uploading) return false;
    emit(state.copyWith(uploading: true, uploadError: null));
    try {
      final count = await repo.uploadIntake(appointmentId, files);
      if (isClosed) return true;
      emit(state.copyWith(uploading: false, uploadedCount: count));
      return true;
    } catch (e) {
      if (isClosed) return false;
      emit(state.copyWith(
        uploading: false,
        uploadError: e is ApiException
            ? e.userMessage
            : say((t) => t.intakeUploadError, 'Unable to upload these files.'),
      ));
      return false;
    }
  }
}
