import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';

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
  int uploadCallCount = 0;
  int? uploadResult;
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
      String appointmentId, List<Map<String, String>> files) async {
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
