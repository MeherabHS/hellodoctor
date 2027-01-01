import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/time/kenya_time.dart';
import 'package:hellodoctor_mobile/core/time/server_clock.dart';
import 'package:hellodoctor_mobile/core/widgets/doctor_widgets.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/home/home_pages.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:intl/intl.dart' show DateFormat;

// QueuePage/SchedulePage/WalletPage/ChatListPage/ScannerPage all read a
// NotificationCubit for the shared header bell (see
// `doctor_pages.dart`'s `_notificationBellActions`), so every harness here
// must provide one alongside DoctorCubit. It is never `.load()`-ed in these
// tests — nothing here exercises the bell's own data, just the screens that
// now sit beside it — so it stays in its default, request-free state.
List<BlocProvider> _notificationProvider() => [
      BlocProvider<NotificationCubit>(
          create: (_) =>
              NotificationCubit(NotificationRepository(ApiClient(dio: Dio()))))
    ];

/// The header asks for the doctor's own photo; this doctor has none.
class _NoPhotoRepository extends DoctorRepository {
  _NoPhotoRepository() : super(ApiClient(dio: Dio()));
  @override
  Future<Uint8List?> fetchPhotoBytes() async => null;
}

Widget harness(Widget child, DoctorState state) =>
    MultiBlocProvider(providers: [
      BlocProvider<DoctorCubit>(create: (_) {
        final cubit = DoctorCubit(_NoPhotoRepository());
        cubit.emit(state);
        return cubit;
      }),
      ..._notificationProvider(),
    ], child: MaterialApp(home: child));

Widget repoHarness(Widget child, DoctorState state, DoctorRepository repo) =>
    MultiBlocProvider(providers: [
      BlocProvider<DoctorCubit>(create: (_) {
        final cubit = DoctorCubit(repo);
        cubit.emit(state);
        return cubit;
      }),
      ..._notificationProvider(),
    ], child: MaterialApp(home: child));

String _dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

/// Logs, in order, each slot created and each day loaded, and serves each
/// day's slots (bug audit Care L1).
class _DayLoadRepository extends _StubScheduleRepository {
  _DayLoadRepository() : super([]);
  final events = <String>[];
  final created = <SlotDto>[];
  @override
  Future<List<SlotDto>> allSlots({DateTime? day}) async {
    final key = _dayKey(day ?? kenyaTime(DateTime.now()));
    events.add('load $key');
    return created.where((s) => _dayKey(kenyaTime(s.start!)) == key).toList();
  }

  @override
  Future<Json> createSlot(DateTime start, DateTime end) async {
    events.add('create ${_dayKey(kenyaTime(start))}');
    created
        .add(SlotDto(id: 'new', status: 'AVAILABLE', start: start, end: end));
    return {'id': 'new'};
  }
}

/// A minimal live repository stub for Schedule block/unblock widget tests:
/// serves [loadAll]'s dependent reads from fixed, empty/neutral data and
/// records calls to [updateSlotStatus], mutating the served slot list so the
/// subsequent `loadAll()` reload (triggered the same way `cancelSlot()`
/// already does) reflects the new status.
class _StubScheduleRepository extends DoctorRepository {
  _StubScheduleRepository(this._slots) : super(ApiClient(dio: Dio()));
  List<SlotDto> _slots;
  final List<String> updateCalls = [];
  @override
  Future<CachedDoctorSnapshot> cachedSnapshot() async =>
      const CachedDoctorSnapshot();
  @override
  Future<ProfileDto> profile() async => const ProfileDto(
      name: 'Dr. Test Doctor',
      license: '1',
      hospital: 'Test Hospital',
      specialty: 'General',
      verificationStatus: 'VERIFIED',
      qualifications: []);
  @override
  Future<List<AppointmentDto>> queue({int limit = 25, int offset = 0}) async =>
      [];
  @override
  Future<List<SlotDto>> slots(
          {int limit = 25, int offset = 0, DateTime? day}) async =>
      offset == 0 ? _slots : [];
  @override
  Future<List<ChatDto>> chats({int limit = 25, int offset = 0}) async => [];
  @override
  Future<List<QnaDto>> questions({int limit = 25, int offset = 0}) async => [];
  @override
  Future<Json> duty() async => {'is_on_duty': false};
  @override
  Future<Uint8List?> fetchPhotoBytes() async => null;
  @override
  Future<Json> updateSlotStatus(String id, String status) async {
    updateCalls.add('$id:$status');
    _slots = _slots
        .map((s) => s.id == id
            ? SlotDto(
                id: s.id,
                status: status,
                start: s.start,
                end: s.end,
                appointmentId: s.appointmentId,
                patientId: s.patientId,
                patientName: s.patientName)
            : s)
        .toList();
    return {'slot_id': id, 'status': status};
  }
}

void main() {
  testWidgets('Doctor home compose shortcut opens the existing article editor',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(harness(const QueuePage(), const DoctorState()));
    expect(find.byTooltip('Write an article'), findsOneWidget);
    await tester.tap(find.byTooltip('Write an article'));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(AppBar), matching: find.text('Article')),
        findsOneWidget);
    expect(find.byType(TextFormField), findsAtLeastNWidgets(3));
  });
  testWidgets('status chip and card render prototype primitives',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
        const MaterialApp(home: DoctorCard(child: StatusChip('UPCOMING'))));
    expect(find.text('UPCOMING'), findsOneWidget);
  });

  testWidgets('queue renders empty state without fake patient data',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(harness(const QueuePage(), const DoctorState()));
    expect(find.text('No scheduled consultations'), findsOneWidget);
    // Regression guard: the profile header used to hardcode a demo name
    // ("Dr. Sabrina Akter") instead of the real signed-in doctor. With no
    // profile loaded yet it must show a neutral loading state, never a
    // fabricated identity.
    expect(find.text('Dr. Sabrina Akter'), findsNothing);
    expect(find.text('Loading profile…'), findsOneWidget);
  });

  testWidgets('queue profile header shows the real signed-in doctor',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    const profile = ProfileDto(
        name: 'Dr. Server Doctor',
        license: '99999',
        hospital: 'Test Hospital',
        specialty: 'General',
        verificationStatus: 'VERIFIED',
        qualifications: []);
    await tester.pumpWidget(
        harness(const QueuePage(), const DoctorState(profile: profile)));
    expect(find.text('Dr. Server Doctor'), findsOneWidget);
    expect(find.text('✓  KMPDC Registration: 99999'), findsOneWidget);
  });

  testWidgets('queue renders server appointment data', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final appointment = AppointmentDto.fromJson({
      'id': 'a',
      'patient_id': 'p',
      'patient_display_name': 'Server patient',
      'status': 'CONFIRMED',
      'queue_actionable': true,
      'doctor_lifecycle': 'CONFIRMED'
    });
    await tester.pumpWidget(
        harness(const QueuePage(), DoctorState(queue: [appointment])));
    expect(find.text('Consultation History'), findsOneWidget);
    await tester.pump();
    expect(find.text('Server patient'), findsOneWidget);
    expect(find.text('Scheduled'), findsOneWidget);
  });

  testWidgets('queue shows safe retry state for server failure',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(harness(
        const QueuePage(), const DoctorState(error: 'Service unavailable')));
    expect(find.text('Service unavailable'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  // The error used to push every row down by one, which rebuilt the search
  // field empty and would replay the entrance of the whole page.
  testWidgets('a failed refresh keeps the typed queue search', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final appointment = AppointmentDto.fromJson({
      'id': 'a',
      'patient_display_name': 'Server patient',
      'status': 'CONFIRMED',
      'queue_actionable': true,
      'doctor_lifecycle': 'CONFIRMED'
    });
    await tester.pumpWidget(
        harness(const QueuePage(), DoctorState(queue: [appointment])));
    await tester.enterText(find.byType(TextField), 'server');
    await tester.pump();
    final cubit = tester.element(find.byType(QueuePage)).read<DoctorCubit>();
    cubit.emit(cubit.state.copyWith(error: 'Service unavailable'));
    await tester.pump();
    expect(find.text('Service unavailable'), findsOneWidget);
    expect(find.text('server'), findsOneWidget);
    expect(find.text('Server patient'), findsOneWidget);
  });

  // These pages never say when they were updated. The line kept free for that
  // came and went with every refresh, and the page moved (2026-12-26).
  for (final (name, page, below) in [
    ('Home', HomePage(onOpenTab: (_) {}), 'Quick Actions'),
    (
      'My Appointments',
      AppointmentsPage(onBack: () {}, onOpenSchedule: () {}),
      'Server patient'
    ),
    ('the schedule', const SchedulePage(), 'Select Date'),
  ]) {
    testWidgets('$name stays where it is during a refresh', (tester) async {
      tester.view.physicalSize = const Size(1080, 4800);
      tester.view.devicePixelRatio = 2.6;
      addTearDown(tester.view.reset);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final appointment = AppointmentDto.fromJson({
        'id': 'a',
        'patient_id': 'p',
        'patient_display_name': 'Server patient',
        'status': 'CONFIRMED',
        'start_time': DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 5))
            .toIso8601String(),
      });
      await tester.pumpWidget(
          harness(page, DoctorState(queue: [appointment], duty: true)));
      Future<double> top() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        return tester.getTopLeft(find.text(below).first).dy;
      }

      final cubit = tester.element(find.byWidget(page)).read<DoctorCubit>();
      cubit.emit(cubit.state.copyWith(refreshing: false));
      final still = await top();
      cubit.emit(cubit.state.copyWith(refreshing: true));
      expect(await top(), still);
      cubit.emit(cubit.state
          .copyWith(refreshing: false, lastUpdatedAt: DateTime.now().toUtc()));
      expect(await top(), still);
    });
  }

  testWidgets('queue action toolbar stays on one line at common Android widths',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    // A long name/complaint plus the narrowest realistic widths is exactly
    // the combination that previously forced "Call Patient" to wrap onto
    // three lines, breaking "Patient" mid-word.
    final appointment = AppointmentDto.fromJson({
      'id': 'a',
      'patient_id': 'p',
      'patient_display_name': 'Mohammad Abdur Rahman Chowdhury',
      'status': 'CONFIRMED',
      'queue_actionable': true,
      'modality': 'VIDEO',
      'conversation_id': 'shared-conversation',
      'doctor_lifecycle': 'UPCOMING',
      'chief_complaint':
          'Severe abdominal pain with recurring fever since yesterday',
    });
    for (final width in [360.0, 390.0, 412.0]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.pumpWidget(
          harness(const QueuePage(), DoctorState(queue: [appointment])));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'width=$width');
      expect(find.text('Consultation History'), findsOneWidget);
      await tester.pump();
      expect(find.text('Start video consultation'), findsOneWidget,
          reason: 'width=$width');
      expect(find.text('Follow-up messages'), findsOneWidget,
          reason: 'width=$width');
      // Not started yet: no prescription (product owner, 2026-11-24).
      expect(find.text('Write prescription'), findsNothing,
          reason: 'width=$width');
      expect(find.text('Start chat consultation'), findsNothing,
          reason: 'width=$width');

      // The same consultation once someone has joined the call: the
      // prescription action appears and the toolbar still fits.
      final started = AppointmentDto.fromJson({
        'id': 'a',
        'patient_id': 'p',
        'patient_display_name': 'Mohammad Abdur Rahman Chowdhury',
        'status': 'IN_CONSULTATION',
        'queue_actionable': true,
        'modality': 'VIDEO',
        'conversation_id': 'shared-conversation',
        'doctor_lifecycle': 'IN_CONSULTATION',
        'chief_complaint':
            'Severe abdominal pain with recurring fever since yesterday',
      });
      await tester.pumpWidget(harness(
          Scaffold(body: ConsultationActions(appointment: started)),
          DoctorState(queue: [started])));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'started, width=$width');
      expect(find.text('Write prescription'), findsOneWidget,
          reason: 'started, width=$width');
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets(
      'schedule shows human-readable time and real patient linkage, no overflow',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final bookedStart =
        DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 10, 30);
    final booked = SlotDto(
        id: 's-booked',
        status: 'BOOKED',
        start: bookedStart,
        end: bookedStart.add(const Duration(minutes: 10)),
        appointmentId: 'a-booked',
        patientId: 'p1',
        patientName: 'Mohammad Abdur Rahman Chowdhury');
    final available = SlotDto(
        id: 's-open',
        status: 'AVAILABLE',
        start: bookedStart.add(const Duration(hours: 1)),
        end: bookedStart.add(const Duration(hours: 1, minutes: 10)));
    final appointment = AppointmentDto.fromJson({
      'id': 'a-booked',
      'patient_id': 'p1',
      'patient_display_name': 'Mohammad Abdur Rahman Chowdhury',
      'status': 'CONFIRMED',
      'modality': 'VIDEO',
      'doctor_lifecycle': 'BOOKED',
    });

    for (final width in [360.0, 390.0, 412.0]) {
      // Tall enough that both slot cards sit below the schedule header
      // without scrolling (the reference cards are taller than before).
      await tester.binding.setSurfaceSize(Size(width, 1600));
      await tester.pumpWidget(harness(const SchedulePage(),
          DoctorState(slots: [booked, available], queue: [appointment])));
      await tester.pumpAndSettle();
      // Jump the date slider to the slots' date (they're seeded "tomorrow"
      // so this always exercises the non-today card, not just day one).
      await tester.tap(find.text('${bookedStart.day}').first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'width=$width');
      // Must never show a raw ISO timestamp.
      expect(find.textContaining('T00:00:00'), findsNothing,
          reason: 'width=$width');
      expect(find.textContaining('Mohammad Abdur Rahman Chowdhury'),
          findsOneWidget,
          reason: 'width=$width');
      expect(find.text('Start video consultation'), findsOneWidget,
          reason: 'width=$width');
      expect(find.text('Start chat consultation'), findsNothing,
          reason: 'width=$width');
      expect(find.text('Cancel Slot ✕'), findsOneWidget,
          reason: 'width=$width');
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('blocked Web slots do not become mobile patient bookings',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final now = kenyaTime(DateTime.now());
    final start = kenyaWallTime(now.year, now.month, now.day, 23, 0);
    final blocked = SlotDto.fromJson({
      'id': 'blocked-web-slot',
      'status': 'BLOCKED',
      'start_time': start.toIso8601String(),
      'end_time': start.add(const Duration(minutes: 10)).toIso8601String()
    });
    expect(blocked.status, 'BLOCKED');
    await tester.pumpWidget(
        harness(const SchedulePage(), DoctorState(slots: [blocked])));
    await tester.pumpAndSettle();
    expect(find.text('Blocked'), findsWidgets);
    expect(
        find.text('Blocked — unavailable for patient booking'), findsOneWidget);
    // Zero counts read "Booked" / "Available" with no "(0)", as in the
    // empty schedule reference; nothing claims a booking.
    expect(find.textContaining('Booked ('), findsNothing);
    expect(find.textContaining('Available ('), findsNothing);
    expect(find.text('All Slots (1)'), findsOneWidget);
    expect(find.text('Call Patient'), findsNothing);
    expect(find.textContaining('Cancel Slot'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Bug audit Care L1 (2026-12-22): after adding a slot the page loaded the
  // day shown before, then switched to the new slot's day without that day's
  // slots. It must load the new slot's own day first. The date and times are
  // typed (the pickers' text entry), so the test works on any day.
  testWidgets("adding a slot loads the slot's own day first", (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.binding.setSurfaceSize(const Size(412, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = true;
    addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);
    final repo = _DayLoadRepository();
    await tester.pumpWidget(
        repoHarness(const SchedulePage(), const DoctorState(), repo));
    await tester.pumpAndSettle();

    final today = kenyaTime(DateTime.now());
    final target = DateTime(today.year, today.month, today.day + 3);
    String two(int n) => n.toString().padLeft(2, '0');
    Finder dialogField() => find.descendant(
        of: find.byType(Dialog), matching: find.byType(TextField));

    await tester.tap(find.text('Add Slot').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pumpAndSettle();
    await tester.enterText(dialogField(),
        '${two(target.month)}/${two(target.day)}/${target.year}');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    // Start 10:00, end 10:10.
    for (final minute in ['00', '10']) {
      await tester.tap(find.byTooltip('Switch to text input mode'));
      await tester.pumpAndSettle();
      await tester.enterText(dialogField().at(0), '10');
      await tester.enterText(dialogField().at(1), minute);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }

    final created = repo.events.indexOf('create ${_dayKey(target)}');
    expect(created, isNonNegative, reason: '${repo.events}');
    expect(repo.events[created + 1], 'load ${_dayKey(target)}',
        reason: "the new slot's day loads first: ${repo.events}");
    expect(tester.takeException(), isNull);
  });

  // Edge cases 2027-01-02, EC-45.
  testWidgets('left open past midnight, the schedule goes on to the new day',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    addTearDown(() => ServerClock.set(Duration.zero));
    await tester.binding.setSurfaceSize(const Size(412, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    void at(DateTime time) => ServerClock.set(time.difference(DateTime.now()));
    final repo = _DayLoadRepository();
    at(kenyaWallTime(2027, 1, 1, 23, 59));
    await tester.pumpWidget(
        repoHarness(const SchedulePage(), const DoctorState(), repo));
    await tester.pumpAndSettle();
    expect(repo.events.last, 'load ${_dayKey(DateTime(2027, 1, 1))}');

    at(kenyaWallTime(2027, 1, 2, 0, 0));
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(repo.events.last, 'load ${_dayKey(DateTime(2027, 1, 2))}');

    // Another day that was chosen stays.
    await tester.tap(find.text('4').first);
    await tester.pumpAndSettle();
    at(kenyaWallTime(2027, 1, 3, 0, 0));
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(repo.events.last, 'load ${_dayKey(DateTime(2027, 1, 4))}');
  });

  testWidgets('empty schedule matches the empty reference', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.binding.setSurfaceSize(const Size(412, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(harness(const SchedulePage(), const DoctorState()));
    await tester.pumpAndSettle();
    expect(find.text('Consultation Schedule'), findsOneWidget);
    expect(find.text('0 Booked'), findsOneWidget);
    expect(find.text('Consultations'), findsOneWidget);
    expect(find.text('All Slots (0)'), findsOneWidget);
    expect(find.text('No consultations scheduled yet'), findsOneWidget);
    // Header link and the empty-card button both add a slot.
    expect(find.text('Add Slot'), findsNWidgets(2));
    expect(find.text('Today'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // EC-23 (edge cases 2027-01-01): a time can be opened 90 days ahead, but only
  // today and five days could be looked at afterwards.
  testWidgets('every day a time can be opened on can be looked at',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.binding.setSurfaceSize(const Size(412, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = kenyaTime(DateTime.now());
    final day = DateTime.utc(now.year, now.month, now.day + 62);
    SlotDto slot(String id, DateTime day, int hour) => SlotDto(
        id: id,
        status: 'AVAILABLE',
        start: kenyaWallTime(day.year, day.month, day.day, hour, 0),
        end: kenyaWallTime(day.year, day.month, day.day, hour, 10));
    await tester.pumpWidget(harness(
        const SchedulePage(), DoctorState(slots: [slot('later', day, 9)])));
    await tester.pumpAndSettle();
    expect(find.textContaining('9:00 AM'), findsNothing);
    final tile = find.ancestor(
        of: find.text('${day.day}'), matching: find.byType(AnimatedContainer));

    // A swipe reaches it, and it says in which month it is.
    await tester.scrollUntilVisible(tile.last, 300,
        scrollable: find
            .ancestor(of: find.text('Today'), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    final month = DateFormat('MMM', 'en_US').format(day);
    expect(find.descendant(of: tile.last, matching: find.text(month)),
        findsOneWidget);
    await tester.tap(tile.last);
    await tester.pumpAndSettle();
    expect(find.textContaining('9:00 AM'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('schedule-date')),
            matching: find.text('${day.day} $month')),
        findsOneWidget);

    // The calendar goes there too, and the row of days follows.
    await tester.tap(find.byKey(const ValueKey('schedule-date')));
    await tester.pumpAndSettle();
    final picker =
        tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(picker.lastDate.difference(picker.firstDate).inDays, 90);
    Navigator.of(tester.element(find.byType(DatePickerDialog)))
        .pop(picker.firstDate);
    await tester.pumpAndSettle();
    expect(find.text('Today').hitTestable(), findsOneWidget);
    expect(find.textContaining('9:00 AM'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // The banner counted free slots as patients, and passed free slots as
  // completed consultations (2026-12-24).
  testWidgets("today's figures count booked patients only", (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.binding.setSurfaceSize(const Size(412, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = kenyaTime(DateTime.now());
    SlotDto slot(String id, String status, int hour, int minute,
        {String? appointment}) {
      final start = kenyaWallTime(now.year, now.month, now.day, hour, minute);
      return SlotDto(
          id: id,
          status: status,
          start: start,
          // Until midnight, so the slots are still ahead at any time of day.
          end: hour == 0
              ? start.add(const Duration(minutes: 1))
              : kenyaWallTime(now.year, now.month, now.day + 1, 0, 0),
          appointmentId: appointment);
    }

    AppointmentDto appointment(String id, String status,
            {DateTime? missedAt}) =>
        AppointmentDto(
            id: id,
            status: status,
            lifecycle: status,
            modality: 'VIDEO',
            missedAt: missedAt);

    await tester.pumpWidget(harness(
        const SchedulePage(),
        DoctorState(slots: [
          slot('passed-free', 'AVAILABLE', 0, 0),
          slot('booked-1', 'BOOKED', 23, 50, appointment: 'a1'),
          slot('free-1', 'AVAILABLE', 23, 51),
          slot('blocked', 'BLOCKED', 23, 52),
          // Ended early: done although its slot time is not over.
          slot('done', 'BOOKED', 23, 53, appointment: 'a2'),
          slot('missed', 'BOOKED', 23, 54, appointment: 'a3'),
          slot('cancelled', 'CANCELLED', 23, 55),
          slot('free-2', 'AVAILABLE', 23, 56),
          slot('booked-2', 'BOOKED', 23, 57, appointment: 'a4'),
        ], queue: [
          appointment('a1', 'CONFIRMED'),
          appointment('a2', 'COMPLETED'),
          appointment('a3', 'CONFIRMED', missedAt: now),
          appointment('a4', 'WAITING'),
        ])));
    await tester.pumpAndSettle();
    expect(find.text('2 Left To See'), findsOneWidget);
    expect(find.text('(1 Completed)'), findsOneWidget);
    // A missed visit is labelled as missed, never as completed.
    await tester.scrollUntilVisible(find.text('Missed'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Missed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'booked slot cannot be self-cancelled; open slot cancel requires confirmation',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final bookedStart =
        DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 10, 30);
    final booked = SlotDto(
        id: 's-booked',
        status: 'BOOKED',
        start: bookedStart,
        end: bookedStart.add(const Duration(minutes: 10)),
        appointmentId: 'a-booked',
        patientId: 'p1',
        patientName: 'Mohammad Abdur Rahman Chowdhury');
    final available = SlotDto(
        id: 's-open',
        status: 'AVAILABLE',
        start: bookedStart.add(const Duration(hours: 1)),
        end: bookedStart.add(const Duration(hours: 1, minutes: 10)));
    final appointment = AppointmentDto.fromJson({
      'id': 'a-booked',
      'patient_id': 'p1',
      'patient_display_name': 'Mohammad Abdur Rahman Chowdhury',
      'status': 'BOOKED',
      'doctor_lifecycle': 'BOOKED',
    });

    // Tall enough that both slot cards sit below the schedule header.
    await tester.binding.setSurfaceSize(const Size(412, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(harness(const SchedulePage(),
        DoctorState(slots: [booked, available], queue: [appointment])));
    await tester.pumpAndSettle();
    await tester.tap(find.text('${bookedStart.day}').first);
    await tester.pumpAndSettle();

    // The booked slot must never expose a self-cancel affordance — the
    // backend's cancel_own_slot only ever permits cancelling AVAILABLE
    // slots — it shows the "cannot be self-cancelled" note instead.
    expect(find.textContaining('cannot be self-cancelled'), findsOneWidget);

    // Exactly one "Cancel Slot ✕" button exists (the open slot's), and
    // tapping it must require confirmation before it can take effect.
    expect(find.text('Cancel Slot ✕'), findsOneWidget);
    await tester.ensureVisible(find.text('Cancel Slot ✕'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel Slot ✕'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel this slot?'), findsOneWidget);

    // Choosing "Keep slot" must dismiss the dialog without cancelling —
    // the slot and its button must still be there afterward.
    await tester.tap(find.text('Keep slot'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel this slot?'), findsNothing);
    expect(find.text('Cancel Slot ✕'), findsOneWidget);
  });

  testWidgets(
      'Q&A shows real unanswered questions, suggested answers, no overflow',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final question = QnaDto.fromJson({
      'id': 'q1',
      'question_text':
          'My 6-year-old has had a fever of 101°F for two days with mild cough, what should I do?',
      'status': 'OPEN',
      'category': 'Pediatrics',
      'created_at': DateTime.now()
          .toUtc()
          .subtract(const Duration(hours: 2))
          .toIso8601String(),
    });
    const profile = ProfileDto(
        name: 'Dr. Test Doctor',
        license: '45821',
        hospital: 'Test Hospital',
        specialty: 'General',
        verificationStatus: 'VERIFIED',
        qualifications: []);

    for (final width in [360.0, 390.0, 412.0]) {
      await tester.binding.setSurfaceSize(Size(width, 900));
      await tester.pumpWidget(harness(const QnaPage(),
          DoctorState(questions: [question], profile: profile)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'width=$width');
      expect(find.text('Open Health Q&A Triage'), findsOneWidget,
          reason: 'width=$width');
      expect(find.textContaining('KMPDC #45821'), findsOneWidget,
          reason: 'width=$width');
      expect(find.textContaining('fever of 101'), findsOneWidget,
          reason: 'width=$width');
      expect(find.text('2h ago'), findsNothing, reason: 'width=$width');
      expect(find.textContaining('2h ago'), findsOneWidget,
          reason: 'width=$width');
      expect(find.text('Publish Verified Doctor Answer'), findsOneWidget,
          reason: 'width=$width');
      // Tap a suggestion and confirm it actually lands in the answer field.
      await tester.enterText(find.byType(TextField), '');
      await tester.ensureVisible(find.text('How PrEP works'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('How PrEP works'));
      await tester.pump();
      expect(find.textContaining('PrEP is medicine that'), findsOneWidget,
          reason: 'width=$width');
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('cached content exposes refresh and offline state',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(
        home: CacheStatusBar(
            offline: true,
            refreshing: true,
            lastUpdated: DateTime(2026, 10, 5, 8, 42))));
    expect(find.textContaining('Offline'), findsOneWidget);
    expect(find.textContaining('Last updated'), findsOneWidget);
    // The line waits a second, so that a quick refresh does not flash it
    // (refresh_line.dart).
    await tester.pump(const Duration(milliseconds: 1100));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  testWidgets(
      'schedule gates Block/Unblock exactly like Cancel: AVAILABLE shows '
      'Block, BOOKED shows neither', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final bookedStart =
        DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 10, 30);
    final booked = SlotDto(
        id: 's-booked',
        status: 'BOOKED',
        start: bookedStart,
        end: bookedStart.add(const Duration(minutes: 10)),
        appointmentId: 'a-booked',
        patientId: 'p1',
        patientName: 'Booked Patient');
    final available = SlotDto(
        id: 's-open',
        status: 'AVAILABLE',
        start: bookedStart.add(const Duration(hours: 1)),
        end: bookedStart.add(const Duration(hours: 1, minutes: 10)));
    final appointment = AppointmentDto.fromJson({
      'id': 'a-booked',
      'patient_id': 'p1',
      'patient_display_name': 'Booked Patient',
      'status': 'BOOKED',
      'doctor_lifecycle': 'BOOKED',
    });

    // Tall enough that both slot cards sit below the schedule header.
    await tester.binding.setSurfaceSize(const Size(412, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(harness(const SchedulePage(),
        DoctorState(slots: [booked, available], queue: [appointment])));
    await tester.pumpAndSettle();
    await tester.tap(find.text('${bookedStart.day}').first);
    await tester.pumpAndSettle();

    // The AVAILABLE slot shows both Cancel and Block; the BOOKED slot shows
    // neither (same gating as the existing self-cancel restriction).
    expect(find.text('Cancel Slot ✕'), findsOneWidget);
    expect(find.text('Block'), findsOneWidget);
    expect(find.text('Unblock Slot'), findsNothing);
  });

  testWidgets('BLOCKED slot shows only Unblock, never Cancel or Block',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final now = kenyaTime(DateTime.now());
    final start = kenyaWallTime(now.year, now.month, now.day, 23, 0);
    final blocked = SlotDto(
        id: 's-blocked',
        status: 'BLOCKED',
        start: start,
        end: start.add(const Duration(minutes: 10)));
    await tester.pumpWidget(
        harness(const SchedulePage(), DoctorState(slots: [blocked])));
    await tester.pumpAndSettle();
    expect(find.text('Unblock Slot'), findsOneWidget);
    expect(find.textContaining('Cancel Slot'), findsNothing);
    expect(find.text('Block'), findsNothing);
  });

  testWidgets(
      'tapping Block on an available slot calls the repository and updates '
      'the displayed status', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final now = kenyaTime(DateTime.now());
    final start = kenyaWallTime(now.year, now.month, now.day, 23, 0);
    final available = SlotDto(
        id: 's-open',
        status: 'AVAILABLE',
        start: start,
        end: start.add(const Duration(minutes: 10)));
    final repo = _StubScheduleRepository([available]);

    await tester.pumpWidget(repoHarness(
        const SchedulePage(), DoctorState(slots: [available]), repo));
    await tester.pumpAndSettle();

    expect(find.text('Block'), findsOneWidget);
    expect(find.text('Unblock Slot'), findsNothing);
    await tester.tap(find.text('Block'));
    await tester.pumpAndSettle();

    expect(repo.updateCalls, ['s-open:BLOCKED']);
    expect(find.text('Unblock Slot'), findsOneWidget);
    expect(find.text('Block'), findsNothing);
  });

  // Bug audit Care L14 (2026-12-22): saved data can be days old, but the
  // label showed only a time, which read as today's.
  testWidgets('saved data from another day shows its date', (tester) async {
    final yesterday = DateTime.now().toUtc().subtract(const Duration(days: 1));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CacheStatusBar(
                offline: true, refreshing: false, lastUpdated: yesterday))));
    final label = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .firstWhere((t) => t.contains(':'), orElse: () => '');
    final shownDay = kenyaTime(yesterday).day.toString();
    expect(label, contains('$shownDay '), reason: label);
  });
}
