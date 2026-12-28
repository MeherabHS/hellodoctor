import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_models.dart';

const _slotJsonDay1Morning = {
  'id': 'slot-1',
  'doctor_id': 'doc-1',
  'start_time': '2026-11-02T07:00:00Z',
  'end_time': '2026-11-02T07:10:00Z',
};
const _slotJsonDay1Afternoon = {
  'id': 'slot-2',
  'doctor_id': 'doc-1',
  'start_time': '2026-11-02T11:00:00Z',
  'end_time': '2026-11-02T11:10:00Z',
};
const _slotJsonDay2 = {
  'id': 'slot-3',
  'doctor_id': 'doc-1',
  'start_time': '2026-11-03T07:00:00Z',
  'end_time': '2026-11-03T07:10:00Z',
};

AppointmentSummaryDto _booking(String id,
        {String doctor = 'doc-1', String start = '2026-11-02T07:00:00Z'}) =>
    AppointmentSummaryDto.fromJson({
      'id': id,
      'appointment_number': 'APT-$id',
      'doctor_id': doctor,
      'doctor_display_name': 'Dr. Sample',
      'primary_specialty': 'General',
      'modality': 'VIDEO',
      'status': 'CONFIRMED',
      'start_time': start,
      'end_time': '2026-11-02T07:10:00Z',
    });

/// Stubs only the methods each test needs, per this project's established
/// no-mockito convention (see `family_profiles_cubit_test.dart`'s harness).
class FakeBookingRepository extends BookingRepository {
  FakeBookingRepository()
      : super(ApiClient(dio: Dio(), tokenStore: _NoopStore()));

  List<DoctorSlotDto>? slotsResult;
  Object? slotsError;
  BookingResultDto? bookResult;
  Object? bookError;
  Map<String, dynamic>? lastBookArgs;

  /// This patient's bookings, as the server lists them.
  List<AppointmentSummaryDto> own = const [];
  Object? ownError;
  String? ownAskedFor;

  @override
  Future<List<AppointmentSummaryDto>> myAppointments(String status,
      {String? profileId, int offset = 0}) async {
    ownAskedFor = '$status ${profileId ?? 'self'}';
    if (ownError != null) throw ownError!;
    return own;
  }

  int uploadCallCount = 0;
  int? uploadResult;

  /// Answers to holding a time, by slot; null as from a server without holds.
  final holds = <String, SlotHold?>{};
  final asked = <String>[], released = <String>[];

  @override
  Future<SlotHold?> holdSlot(String doctorId, String slotId) async {
    asked.add(slotId);
    return holds[slotId];
  }

  @override
  Future<void> releaseSlot(String doctorId, String slotId) async =>
      released.add(slotId);
  Object? uploadError;

  @override
  Future<List<DoctorSlotDto>> slots(String doctorId) async {
    if (slotsError != null) throw slotsError!;
    return slotsResult ?? const [];
  }

  @override
  Future<BookingResultDto> book({
    required String doctorId,
    required String slotId,
    required String modality,
    String? chiefComplaint,
    String? profileId,
  }) async {
    lastBookArgs = {
      'doctorId': doctorId,
      'slotId': slotId,
      'modality': modality,
      'chiefComplaint': chiefComplaint,
      'profileId': profileId,
    };
    if (bookError != null) throw bookError!;
    return bookResult!;
  }

  @override
  Future<int> uploadIntake(
      String appointmentId, List<Map<String, String>> files,
      {void Function(int sent, int total)? onSendProgress}) async {
    uploadCallCount++;
    if (uploadError != null) throw uploadError!;
    return uploadResult ?? files.length;
  }
}

class _NoopStore implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

void main() {
  late FakeBookingRepository repo;
  late BookingCubit cubit;

  setUp(() {
    repo = FakeBookingRepository();
    cubit = BookingCubit(repo, doctorId: 'doc-1', modality: 'VIDEO');
  });

  tearDown(() => cubit.close());

  group('loadSlots', () {
    test('groups slots by date and defaults the earliest date selected',
        () async {
      repo.slotsResult = [
        DoctorSlotDto.fromJson(_slotJsonDay2),
        DoctorSlotDto.fromJson(_slotJsonDay1Morning),
        DoctorSlotDto.fromJson(_slotJsonDay1Afternoon),
      ];
      await cubit.loadSlots();
      expect(cubit.state.availableDates, hasLength(2));
      expect(cubit.state.selectedDate, cubit.state.availableDates.first);
      expect(cubit.state.slotsForSelectedDate, hasLength(2));
      expect(cubit.state.selectedSlotId, isNull);
    });

    test('surfaces a repository failure as state.slotsError', () async {
      repo.slotsError = const ApiException(500, 'Server error.');
      await cubit.loadSlots();
      expect(cubit.state.slotsError, isNotNull);
      expect(cubit.state.slots, isEmpty);
    });
  });

  group('a booking whose answer was lost', () {
    Future<void> bookFirstSlot(ApiException error) async {
      repo.slotsResult = [
        DoctorSlotDto.fromJson(_slotJsonDay1Morning),
        DoctorSlotDto.fromJson(_slotJsonDay1Afternoon),
      ];
      await cubit.loadSlots();
      cubit.selectSlot('slot-1');
      repo.bookError = error;
      expect(await cubit.submit(), isFalse);
      // The server no longer lists the time: it may be this patient's own.
      repo.slotsResult = [DoctorSlotDto.fromJson(_slotJsonDay1Afternoon)];
      await cubit.loadSlots(quiet: true);
    }

    test('keeps the time chosen, so trying again finds out', () async {
      await bookFirstSlot(
          const ApiException(null, 'Timed out.', clientKind: 'TIMEOUT'));
      expect(cubit.state.slots.map((s) => s.id), ['slot-1', 'slot-2']);
      expect(cubit.state.selectedSlotId, 'slot-1');
      expect(cubit.state.canProceed, isTrue);
    });

    for (final (what, error) in [
      (
        'the answer was lost',
        const ApiException(null, 'Timed out.', clientKind: 'TIMEOUT')
      ),
      (
        'an earlier try had booked it',
        const ApiException(409, 'Selected time slot is already booked.')
      ),
    ]) {
      test('shows the booking that was made: $what', () async {
        repo.slotsResult = [DoctorSlotDto.fromJson(_slotJsonDay1Morning)];
        await cubit.loadSlots();
        cubit.selectSlot('slot-1');
        repo.bookError = error;
        repo.own = [
          _booking('apt-0', start: '2026-11-02T06:50:00Z'),
          _booking('apt-9', doctor: 'doc-2'),
          _booking('apt-1'),
        ];
        expect(await cubit.submit(profileId: 'dep-1'), isTrue);
        expect(cubit.state.result?.appointmentId, 'apt-1');
        expect(cubit.state.result?.appointmentNumber, 'APT-apt-1');
        expect(cubit.state.submitError, isNull);
        expect(cubit.state.submitting, isFalse);
        expect(repo.ownAskedFor, 'upcoming dep-1');
      });
    }

    test('keeps the message when their bookings cannot be read', () async {
      repo.ownError = const ApiException(null, 'Offline.');
      await bookFirstSlot(
          const ApiException(null, 'Timed out.', clientKind: 'TIMEOUT'));
      expect(cubit.state.submitError, isNotNull);
      expect(cubit.state.result, isNull);
      expect(cubit.state.selectedSlotId, 'slot-1');
    });

    test('a refusal for another reason does not ask', () async {
      await bookFirstSlot(const ApiException(422, 'Check the reason.'));
      expect(repo.ownAskedFor, isNull);
    });

    test('lets the time go once the server says it is taken', () async {
      await bookFirstSlot(const ApiException(409, 'Taken.'));
      expect(cubit.state.slots.map((s) => s.id), ['slot-2']);
      expect(cubit.state.selectedSlotId, isNull);
    });
  });

  group('canProceed — date/slot validation', () {
    test('false until a date and slot are selected', () async {
      expect(cubit.state.canProceed, isFalse);
      repo.slotsResult = [DoctorSlotDto.fromJson(_slotJsonDay1Morning)];
      await cubit.loadSlots();
      cubit.selectSlot('slot-1');
      expect(cubit.state.canProceed, isTrue);
    });

    test('a date auto-selected without a slot cannot proceed', () async {
      repo.slotsResult = [DoctorSlotDto.fromJson(_slotJsonDay1Morning)];
      await cubit.loadSlots();
      expect(cubit.state.selectedDate, isNotNull);
      expect(cubit.state.canProceed, isFalse);
    });

    test('selecting a new date clears the previously selected slot', () async {
      repo.slotsResult = [
        DoctorSlotDto.fromJson(_slotJsonDay1Morning),
        DoctorSlotDto.fromJson(_slotJsonDay2),
      ];
      await cubit.loadSlots();
      cubit.selectSlot('slot-1');
      expect(cubit.state.canProceed, isTrue);
      cubit.selectDate(cubit.state.availableDates.last);
      expect(cubit.state.selectedSlotId, isNull);
      expect(cubit.state.canProceed, isFalse);
    });
  });

  group('submit', () {
    test('does nothing and returns false when canProceed is false', () async {
      final ok = await cubit.submit();
      expect(ok, isFalse);
      expect(repo.lastBookArgs, isNull);
    });

    test('books with the selected slot, modality and profile id', () async {
      repo.slotsResult = [DoctorSlotDto.fromJson(_slotJsonDay1Morning)];
      await cubit.loadSlots();
      cubit.selectSlot('slot-1');
      repo.bookResult = const BookingResultDto(
        appointmentId: 'apt-1',
        appointmentNumber: 'APT-20261102-ABC12345',
        status: 'CONFIRMED',
      );
      final ok = await cubit.submit(profileId: 'dep-1');
      expect(ok, isTrue);
      expect(cubit.state.result?.appointmentId, 'apt-1');
      expect(repo.lastBookArgs?['slotId'], 'slot-1');
      expect(repo.lastBookArgs?['modality'], 'VIDEO');
      expect(repo.lastBookArgs?['profileId'], 'dep-1');
    });

    test('a slot-conflict failure surfaces as state.submitError, not thrown',
        () async {
      repo.slotsResult = [DoctorSlotDto.fromJson(_slotJsonDay1Morning)];
      await cubit.loadSlots();
      cubit.selectSlot('slot-1');
      repo.bookError = const ApiException(
          409, 'Selected time slot is already locked or booked.');
      final ok = await cubit.submit();
      expect(ok, isFalse);
      expect(cubit.state.submitError, isNotNull);
      expect(cubit.state.result, isNull);
    });
  });

  group('uploadIntake', () {
    test('is a no-op before a booking result exists', () async {
      final ok = await cubit.uploadIntake(const [
        {'mime_type': 'image/jpeg', 'base64_content': 'abc'}
      ]);
      expect(ok, isFalse);
      expect(repo.uploadCallCount, 0);
    });

    test('uploads against the booked appointment id on success', () async {
      repo.slotsResult = [DoctorSlotDto.fromJson(_slotJsonDay1Morning)];
      await cubit.loadSlots();
      cubit.selectSlot('slot-1');
      repo.bookResult = const BookingResultDto(
        appointmentId: 'apt-1',
        appointmentNumber: 'APT-20261102-ABC12345',
        status: 'CONFIRMED',
      );
      await cubit.submit();
      final ok = await cubit.uploadIntake(const [
        {'mime_type': 'image/jpeg', 'base64_content': 'abc'}
      ]);
      expect(ok, isTrue);
      expect(repo.uploadCallCount, 1);
      expect(cubit.state.uploadedCount, 1);
    });
  });

  // F3 (bug audit 2026-12-22): a date or slot tap while Confirm was in
  // flight changed or cleared the slot being booked.
  test('the choice is fixed while a booking is being confirmed', () async {
    final slow = _SlowBookingRepository()
      ..slotsResult = [
        DoctorSlotDto.fromJson(_slotJsonDay1Morning),
        DoctorSlotDto.fromJson(_slotJsonDay1Afternoon),
        DoctorSlotDto.fromJson(_slotJsonDay2),
      ]
      ..bookResult = const BookingResultDto(
        appointmentId: 'apt-1',
        appointmentNumber: 'APT-20261102-ABC12345',
        status: 'CONFIRMED',
      );
    final booking = BookingCubit(slow, doctorId: 'doc-1', modality: 'VIDEO');
    addTearDown(booking.close);
    await booking.loadSlots();
    booking.selectSlot('slot-1');
    final confirming = booking.submit();
    await Future<void>.delayed(Duration.zero);
    expect(booking.state.submitting, isTrue);
    booking.selectSlot('slot-2');
    booking.selectDate(booking.state.availableDates.last);
    expect(booking.state.selectedSlotId, 'slot-1');
    slow.release.complete();
    expect(await confirming, isTrue);
    expect(booking.state.selectedSlotId, 'slot-1');
    expect(slow.lastBookArgs?['slotId'], 'slot-1');
  });

  group('a chosen time is kept while they confirm', () {
    const kept = (status: SlotHoldStatus.held, left: Duration(minutes: 2));
    const busy = (status: SlotHoldStatus.busy, left: Duration(seconds: 50));
    const taken = (status: SlotHoldStatus.taken, left: Duration.zero);
    final all = [
      DoctorSlotDto.fromJson(_slotJsonDay1Morning),
      DoctorSlotDto.fromJson(_slotJsonDay1Afternoon),
      DoctorSlotDto.fromJson(_slotJsonDay2),
    ];
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    Future<BookingCubit> opened(FakeBookingRepository repo) async {
      repo.slotsResult = all;
      final cubit = BookingCubit(repo, doctorId: 'doc-1', modality: 'VIDEO');
      addTearDown(cubit.close);
      await cubit.loadSlots();
      return cubit;
    }

    test('tapping keeps it; tapping it again does not ask again', () async {
      final repo = FakeBookingRepository()..holds['slot-1'] = kept;
      final cubit = await opened(repo);
      cubit.selectSlot('slot-1');
      expect(cubit.state.canProceed, isTrue, reason: 'no waiting');
      await settle();
      final left = cubit.state.holdUntil!.difference(DateTime.now());
      expect(left.inSeconds, inInclusiveRange(115, 120));
      cubit.selectSlot('slot-1');
      await settle();
      expect(repo.asked, ['slot-1']);
      // The page brings its times up to date; the countdown goes on.
      final until = cubit.state.holdUntil;
      await cubit.loadSlots(quiet: true);
      expect(cubit.state.holdUntil, until);
    });

    test('someone else is confirming it, or it is gone: say so', () async {
      final repo = FakeBookingRepository()
        ..holds['slot-1'] = busy
        ..holds['slot-2'] = taken;
      final cubit = await opened(repo);
      cubit.selectSlot('slot-1');
      await settle();
      expect(cubit.state.selectedSlotId, isNull);
      expect(cubit.state.slotNote, SlotNote.busy);
      cubit.selectSlot('slot-2');
      expect(cubit.state.slotNote, isNull);
      await settle();
      expect(cubit.state.slotNote, SlotNote.taken);
      // Tried again a minute later.
      repo.holds['slot-1'] = kept;
      cubit.selectSlot('slot-1');
      await settle();
      expect(cubit.state.holdUntil, isNotNull);
      expect(cubit.state.slotNote, isNull);
    });

    test('when the time is over it is given up and can be tapped again',
        () async {
      final repo = FakeBookingRepository()
        ..holds['slot-1'] = (
          status: SlotHoldStatus.held,
          left: const Duration(milliseconds: 30)
        );
      final cubit = await opened(repo);
      cubit.selectSlot('slot-1');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(cubit.state.selectedSlotId, isNull);
      expect(cubit.state.holdUntil, isNull);
      expect(cubit.state.slotNote, SlotNote.over);
      cubit.selectSlot('slot-1');
      expect(cubit.state.slotNote, isNull);
      expect(repo.asked, ['slot-1', 'slot-1']);
    });

    test('the time running out does not disturb a booking being confirmed',
        () async {
      final repo = _SlowBookingRepository()
        ..holds['slot-1'] = (
          status: SlotHoldStatus.held,
          left: const Duration(milliseconds: 30)
        )
        ..bookResult = const BookingResultDto(
            appointmentId: 'a', appointmentNumber: 'n', status: 'CONFIRMED');
      final cubit = await opened(repo);
      cubit.selectSlot('slot-1');
      await settle();
      final confirming = cubit.submit();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(cubit.state.selectedSlotId, 'slot-1');
      expect(cubit.state.slotNote, isNull);
      repo.release.complete();
      expect(await confirming, isTrue);
    });

    test('a server that cannot keep times changes nothing', () async {
      final repo = FakeBookingRepository()
        ..bookResult = const BookingResultDto(
            appointmentId: 'a', appointmentNumber: 'n', status: 'CONFIRMED');
      final cubit = await opened(repo);
      cubit.selectSlot('slot-1');
      await settle();
      expect(cubit.state.selectedSlotId, 'slot-1');
      expect(cubit.state.holdUntil, isNull);
      expect(await cubit.submit(), isTrue);
    });

    test('quick taps end with the last time kept, asked one by one', () async {
      final repo = _SlowHoldRepository();
      final cubit = await opened(repo);
      cubit.selectSlot('slot-1');
      cubit.selectSlot('slot-2');
      expect(repo.asked, ['slot-1']);
      repo.answers['slot-1']!.complete(kept);
      await settle();
      expect(cubit.state.holdUntil, isNull);
      expect(repo.asked, ['slot-1', 'slot-2']);
      repo.answers['slot-2']!.complete(kept);
      await settle();
      expect(cubit.state.selectedSlotId, 'slot-2');
      expect(cubit.state.holdUntil, isNotNull);
      expect(repo.released, ['slot-1']);
    });

    test('leaving or changing the day gives it back; booking does not',
        () async {
      final left = FakeBookingRepository()..holds['slot-1'] = kept;
      final first = await opened(left);
      first.selectSlot('slot-1');
      await settle();
      await first.close();
      expect(left.released, ['slot-1']);

      final other = FakeBookingRepository()..holds['slot-1'] = kept;
      final second = await opened(other);
      second.selectSlot('slot-1');
      await settle();
      second.selectDate(second.state.availableDates.last);
      expect(other.released, ['slot-1']);
      expect(second.state.holdUntil, isNull);

      // Left before the answer came.
      final slow = _SlowHoldRepository();
      final third = await opened(slow);
      third.selectSlot('slot-1');
      await third.close();
      expect(slow.released, isEmpty);
      slow.answers['slot-1']!.complete(kept);
      await settle();
      expect(slow.released, ['slot-1']);

      final booked = FakeBookingRepository()
        ..holds['slot-1'] = kept
        ..bookResult = const BookingResultDto(
            appointmentId: 'a', appointmentNumber: 'n', status: 'CONFIRMED');
      final fourth = await opened(booked);
      fourth.selectSlot('slot-1');
      await settle();
      await fourth.submit();
      await fourth.close();
      expect(booked.released, isEmpty);
    });

    test('a chosen time that leaves the list is explained', () async {
      final repo = FakeBookingRepository()..holds['slot-1'] = kept;
      final cubit = await opened(repo);
      cubit.selectSlot('slot-1');
      await settle();
      repo.slotsResult = all.sublist(1);
      await cubit.loadSlots(quiet: true);
      expect(cubit.state.selectedSlotId, isNull);
      expect(cubit.state.holdUntil, isNull);
      expect(cubit.state.slotNote, SlotNote.taken);
    });
  });
}

class _SlowHoldRepository extends FakeBookingRepository {
  final answers = <String, Completer<SlotHold?>>{};
  @override
  Future<SlotHold?> holdSlot(String doctorId, String slotId) {
    asked.add(slotId);
    return (answers[slotId] = Completer()).future;
  }
}

class _SlowBookingRepository extends FakeBookingRepository {
  final release = Completer<void>();
  @override
  Future<BookingResultDto> book({
    required String doctorId,
    required String slotId,
    required String modality,
    String? chiefComplaint,
    String? profileId,
  }) async {
    await release.future;
    return super.book(
        doctorId: doctorId,
        slotId: slotId,
        modality: modality,
        chiefComplaint: chiefComplaint,
        profileId: profileId);
  }
}
