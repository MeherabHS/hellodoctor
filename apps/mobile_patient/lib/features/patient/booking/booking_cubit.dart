// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/l10n/app_words.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/network/api_client.dart';
import 'booking_models.dart';
import 'booking_repository.dart';

const _unset = Object();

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
      final slots = await repo.slots(doctorId);
      if (isClosed || generation != _slotsGeneration) return;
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
      emit(state.copyWith(
        loadingSlots: false,
        slots: slots,
        selectedDate: selectedDate,
        selectedSlotId:
            slots.any((s) => s.id == previousId) ? previousId : null,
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
    emit(state.copyWith(selectedDate: date, selectedSlotId: null));
  }

  void selectSlot(String slotId) {
    if (state.submitting) return;
    emit(state.copyWith(selectedSlotId: slotId));
  }

  void setChiefComplaint(String value) =>
      emit(state.copyWith(chiefComplaint: value));

  /// [profileId]: the id to book for (`null` = self) — resolved by the
  /// caller from the active Family Profiles selection (§5b), threaded
  /// through rather than owned here, since this cubit has no visibility into
  /// `FamilyProfilesCubit`.
  Future<bool> submit({String? profileId}) async {
    if (!state.canProceed) return false;
    emit(state.copyWith(submitting: true, submitError: null));
    try {
      final result = await repo.book(
        doctorId: doctorId,
        slotId: state.selectedSlotId!,
        modality: modality,
        chiefComplaint: state.chiefComplaint,
        profileId: profileId,
      );
      if (isClosed) return true;
      emit(state.copyWith(submitting: false, result: result));
      return true;
    } catch (e) {
      if (isClosed) return false;
      emit(state.copyWith(
        submitting: false,
        submitError: e is ApiException
            ? e.userMessage
            : say((t) => t.errBookingComplete,
                'Unable to complete this booking.'),
      ));
      return false;
    }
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
