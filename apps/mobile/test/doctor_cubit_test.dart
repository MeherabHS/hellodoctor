import 'package:dio/dio.dart';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';

class StubDoctorRepository extends DoctorRepository {
  StubDoctorRepository() : super(ApiClient(dio: Dio()));
  String slotStatus = 'AVAILABLE';
  String verificationStatus = 'VERIFIED';
  int clinicalReads = 0;
  Completer<List<SlotDto>>? slotResponse;
  bool dutyValue = false;
  bool failDuty = false;
  bool offlineFlag = false;
  CachedDoctorSnapshot? cachedSnapshotValue;
  Completer<List<AppointmentDto>>? queueResponse;
  @override
  bool get isOffline => offlineFlag;
  @override
  Future<CachedDoctorSnapshot> cachedSnapshot() async =>
      cachedSnapshotValue ?? const CachedDoctorSnapshot();

  @override
  Future<List<AppointmentDto>> queue({int limit = 25, int offset = 0}) async {
    clinicalReads++;
    return queueResponse == null
        ? [
            const AppointmentDto(
                id: 'a1', status: 'UPCOMING', lifecycle: 'UPCOMING')
          ]
        : await queueResponse!.future;
  }

  @override
  Future<List<SlotDto>> slots(
          {int limit = 25, int offset = 0, DateTime? day}) async =>
      slotResponse == null
          ? [SlotDto(id: 's1', status: slotStatus)]
          : await slotResponse!.future;
  @override
  Future<List<ChatDto>> chats({int limit = 25, int offset = 0}) async =>
      [const ChatDto(id: 'c1')];
  @override
  Future<List<QnaDto>> questions({int limit = 25, int offset = 0}) async =>
      [const QnaDto(id: 'q1', question: 'Question', status: 'OPEN')];
  Completer<void>? profileGate;
  @override
  Future<ProfileDto> profile() async {
    await profileGate?.future;
    return ProfileDto(
        name: 'Dr. Test Doctor',
        license: '12345',
        hospital: 'Test Hospital',
        specialty: 'General',
        verificationStatus: verificationStatus,
        qualifications: [],
        userId: 'u1');
  }

  @override
  Future<Json> duty() async => {'is_on_duty': dutyValue};
  @override
  Future<Json> setDuty(bool value) async {
    if (failDuty) throw const ApiException(409, 'Duty conflict');
    dutyValue = value;
    return {'is_on_duty': value};
  }
}

void main() {
  test(
      'pending and rejected review states load without requesting clinical data',
      () async {
    for (final status in ['PENDING', 'REJECTED']) {
      final repo = StubDoctorRepository()..verificationStatus = status;
      final cubit = DoctorCubit(repo);
      await cubit.loadAll();
      expect(cubit.state.profile?.verificationStatus, status);
      expect(cubit.state.error, isNull);
      expect(cubit.state.queue, isEmpty);
      expect(repo.clinicalReads, 0);
      await cubit.close();
    }
  });
  test('an approved doctor\'s day is asked for together with the profile',
      () async {
    final repo = StubDoctorRepository();
    final cubit = DoctorCubit(repo);
    // Not known yet: the profile first.
    repo.profileGate = Completer();
    final first = cubit.loadAll();
    await Future<void>.delayed(Duration.zero);
    expect(repo.clinicalReads, 0);
    repo.profileGate!.complete();
    await first;
    final reads = repo.clinicalReads;
    expect(reads, greaterThan(0));
    // Known: nothing waits for it.
    repo.profileGate = Completer();
    final again = cubit.loadAll();
    await Future<void>.delayed(Duration.zero);
    expect(repo.clinicalReads, greaterThan(reads));
    repo.profileGate!.complete();
    await again;
    expect(cubit.state.queue, hasLength(1));
    expect(cubit.state.error, isNull);
    await cubit.close();
  });
  test('approval taken away meanwhile: nothing clinical stays on screen',
      () async {
    final repo = StubDoctorRepository();
    final cubit = DoctorCubit(repo);
    await cubit.loadAll();
    expect(cubit.state.queue, isNotEmpty);
    // The server refuses the early requests, before and after the profile.
    for (final late in [false, true]) {
      repo
        ..verificationStatus = 'VERIFIED'
        ..profileGate = null
        ..queueResponse = null;
      await cubit.loadAll();
      repo
        ..verificationStatus = 'REJECTED'
        ..queueResponse = Completer()
        ..profileGate = Completer();
      final loading = cubit.loadAll();
      await Future<void>.delayed(Duration.zero);
      void refuse() => repo.queueResponse!
          .completeError(const ApiException(403, 'Not approved'));
      if (!late) refuse();
      await Future<void>.delayed(Duration.zero);
      repo.profileGate!.complete();
      await loading;
      if (late) refuse();
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.profile?.verificationStatus, 'REJECTED');
      expect(cubit.state.queue, isEmpty);
      expect(cubit.state.error, isNull);
    }
    await cubit.close();
  });
  test('logout disposes account state and discards a late queue response',
      () async {
    final repo = StubDoctorRepository()
      ..queueResponse = Completer<List<AppointmentDto>>();
    final cubit = DoctorCubit(repo);
    final loading = cubit.loadQueue();
    await Future<void>.delayed(Duration.zero);
    await cubit.close();
    repo.queueResponse!.complete([
      const AppointmentDto(
          id: 'private-old-account', status: 'CONFIRMED', lifecycle: 'UPCOMING')
    ]);
    await loading;
    expect(cubit.state.queue, isEmpty);
    final newAccount = DoctorCubit(StubDoctorRepository());
    expect(newAccount.state.queue, isEmpty);
    await newAccount.close();
  });
  test(
      'schedule refresh observes server admin block and unblock without reloading other data',
      () async {
    final repo = StubDoctorRepository();
    final cubit = DoctorCubit(repo);
    await cubit.loadAll();
    repo.slotStatus = 'BLOCKED';
    await cubit.refreshSlots();
    expect((cubit.state.slots.single as SlotDto).status, 'BLOCKED');
    expect(cubit.state.queue.single.id, 'a1');
    repo.slotStatus = 'AVAILABLE';
    await cubit.refreshSlots();
    expect((cubit.state.slots.single as SlotDto).status, 'AVAILABLE');
    await cubit.close();
  });
  test('late schedule poll after logout is discarded', () async {
    final repo = StubDoctorRepository()
      ..slotResponse = Completer<List<SlotDto>>();
    final cubit = DoctorCubit(repo);
    final pending = cubit.refreshSlots();
    await Future<void>.delayed(Duration.zero);
    await cubit.close();
    repo.slotResponse!
        .complete([const SlotDto(id: 'old-account', status: 'BLOCKED')]);
    await pending;
    expect(cubit.state.slots, isEmpty);
  });
  test('loadAll populates every backend-driven collection', () async {
    final repo = StubDoctorRepository();
    final cubit = DoctorCubit(repo);
    await cubit.loadAll();
    expect(cubit.state.error, isNull);
    expect(cubit.state.queue.single.id, 'a1');
    expect(cubit.state.slots.single.id, 's1');
    expect(cubit.state.chats.single.id, 'c1');
    expect(cubit.state.questions.single.id, 'q1');
    expect(cubit.state.profile?.name, 'Dr. Test Doctor');
    await cubit.close();
  });

  test('duty remains server-confirmed and rolls back on conflict', () async {
    final repo = StubDoctorRepository();
    final cubit = DoctorCubit(repo);
    await cubit.loadQueue();
    expect(cubit.state.duty, isFalse);
    await cubit.toggleDuty();
    expect(cubit.state.duty, isTrue);
    repo.failDuty = true;
    await cubit.toggleDuty();
    expect(cubit.state.duty, isTrue);
    expect(cubit.state.dutyUpdating, isFalse);
    expect(cubit.state.error, contains('Duty conflict'));
    await cubit.close();
  });

  test('cached data is emitted before the fresh backend result', () async {
    final repo = StubDoctorRepository();
    repo.cachedSnapshotValue = const CachedDoctorSnapshot(queue: [
      AppointmentDto(id: 'cached', status: 'UPCOMING', lifecycle: 'UPCOMING')
    ]);
    final cubit = DoctorCubit(repo);
    final states = <DoctorState>[];
    final subscription = cubit.stream.listen(states.add);
    await cubit.loadAll();
    expect(states.first.refreshing, isTrue);
    expect(states.first.queue.single.id, 'cached');
    await Future<void>.delayed(Duration.zero);
    expect(states.last.refreshing, isFalse);
    expect(states.last.queue.single.id, 'a1');
    await subscription.cancel();
    await cubit.close();
  });

  test('known offline duty mutation is rejected without a local success',
      () async {
    final repo = StubDoctorRepository()..offlineFlag = true;
    final cubit = DoctorCubit(repo);
    await cubit.toggleDuty();
    expect(cubit.state.duty, isFalse);
    expect(cubit.state.offline, isTrue);
    expect(cubit.state.error, contains('Internet connection'));
    await cubit.close();
  });

  // Bug audit Care M2 (2026-12-22): every refresh first showed the cached
  // copy, whose consultations are never actionable, so Start/Join switched
  // off at each 30 s refresh and stayed off when a refresh failed.
  test('a refresh keeps the live, actionable queue on screen', () async {
    const live = AppointmentDto(
        id: 'a1',
        status: 'CONFIRMED',
        lifecycle: 'UPCOMING',
        queueActionable: true);
    final repo = StubDoctorRepository()
      ..cachedSnapshotValue = const CachedDoctorSnapshot(queue: [
        AppointmentDto(
            id: 'a1',
            status: 'CONFIRMED',
            lifecycle: 'UPCOMING',
            queueActionable: false)
      ])
      ..queueResponse = (Completer<List<AppointmentDto>>()..complete([live]));
    final cubit = DoctorCubit(repo);
    addTearDown(cubit.close);
    await cubit.loadQueue();
    bool actionable() =>
        (cubit.state.queue.single as AppointmentDto).queueActionable;
    expect(actionable(), isTrue);

    repo.queueResponse = Completer<List<AppointmentDto>>();
    final refreshing = cubit.loadQueue();
    await Future<void>.delayed(Duration.zero);
    expect(actionable(), isTrue, reason: 'not replaced by the cached copy');

    repo.queueResponse!.completeError(Exception('offline'));
    await refreshing;
    expect(actionable(), isTrue, reason: 'a failed refresh keeps it');
  });

  // Bug audit Care L10 (2026-12-22): after the regular refresh put the list
  // back to its first 100, "Load more" continued after the deepest page
  // loaded before, so conversations in between never showed.
  test('Load more after a refresh continues from the second page', () async {
    final cubit = DoctorCubit(_ManyChatsRepository());
    addTearDown(cubit.close);
    await cubit.loadAll();
    await cubit.refreshChats(older: true);
    await cubit.refreshChats(older: true);
    expect(cubit.state.chats, hasLength(300));
    await cubit.loadAll(); // the regular refresh: first page only
    expect(cubit.state.chats, hasLength(100));
    await cubit.refreshChats(older: true);
    final ids = cubit.state.chats.cast<ChatDto>().map((c) => c.id).toList();
    expect(ids, hasLength(200));
    expect(ids, contains('chat-150'), reason: 'nothing skipped');
  });
}

class _ManyChatsRepository extends StubDoctorRepository {
  @override
  Future<List<ChatDto>> chats({int limit = 25, int offset = 0}) async => [
        for (var i = offset; i < offset + limit && i < 400; i++)
          ChatDto(id: 'chat-$i')
      ];
}
