import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/time/server_clock.dart';
import 'package:hellodoctor_mobile/core/widgets/doctor_widgets.dart';
import 'package:hellodoctor_mobile/core/widgets/glass.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';

import 'doctor_cubit_test.dart' show StubDoctorRepository;

// Prescriptions (redesigned 2026-12-24): choose a patient (All / Awaiting Rx /
// Locked), then photograph and dispatch. The rules are unchanged: a
// prescription decision is final.

const _step1 = 'Step 1 of 2 • Choose the patient';
const _step2 = 'Step 2 of 2 • Add the prescription photos';

class _QuietNotifications extends NotificationCubit {
  _QuietNotifications(super.repo);
  @override
  Future<void> load() async {}
}

AppointmentDto _apt(String id, String name, String status,
        {String? outcome,
        DateTime? completed,
        DateTime? start,
        bool chat = false}) =>
    AppointmentDto(
        id: id,
        number: 'AM-$id',
        status: status,
        lifecycle: status,
        patientName: name,
        modality: chat ? 'CHAT' : 'VIDEO',
        clinicalOutcome: outcome,
        completedAt: completed?.toIso8601String(),
        end: completed,
        start: start ?? DateTime.now().toUtc());

final _now = DateTime.now().toUtc();
final _queue = [
  _apt('jm', 'John Mwangi', 'IN_CONSULTATION'),
  _apt('an', 'Amina Njeri', 'WAITING', chat: true),
  _apt('pk', 'Peter Kariuki', 'CONFIRMED'),
  // Completed 2 hours ago, no decision yet: the late-Rx window is open.
  _apt('sn', 'Sarah Nditiru', 'COMPLETED',
      outcome: 'REFERRED', completed: _now.subtract(const Duration(hours: 2))),
  // Prescription already sent yesterday: shown, but locked.
  _apt('dk', 'David Kimani', 'COMPLETED',
      outcome: 'COMPLETED_WITH_RX',
      completed: _now.subtract(const Duration(hours: 20))),
  // Decided long ago: not shown at all.
  _apt('old', 'Old Patient', 'COMPLETED',
      outcome: 'COMPLETED_NO_RX',
      completed: _now.subtract(const Duration(days: 5))),
];

/// Pages of this consultation that are already on the server.
class _PagesSent extends StubDoctorRepository {
  @override
  Future<Set<String>> uploadedRxPages(String id) async => {'s1', 's2'};
}

/// [pending] leaves the first load under way until the test completes it.
Future<void> _pump(WidgetTester tester, Widget home,
    {Size size = const Size(412, 1800),
    double textScale = 1,
    bool dark = false,
    List<AppointmentDto>? queue,
    StubDoctorRepository? repository,
    Completer<List<AppointmentDto>>? pending}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final repo = (repository ?? StubDoctorRepository())
    ..queueResponse = pending ??
        (Completer<List<AppointmentDto>>()..complete(queue ?? _queue));
  final cubit = DoctorCubit(repo);
  addTearDown(cubit.close);
  final load = cubit.loadAll();
  if (pending == null) await load;
  final notifications =
      _QuietNotifications(NotificationRepository(ApiClient(dio: Dio())));
  addTearDown(notifications.close);
  await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<DoctorCubit>.value(value: cubit),
        BlocProvider<NotificationCubit>.value(value: notifications),
      ],
      child: MaterialApp(
          theme: dark
              ? DoctorTokens.doctorDarkTheme()
              : DoctorTokens.doctorTheme(),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!),
          home: Builder(
              builder: (c) => Scaffold(
                  body: Center(
                      child: TextButton(
                          onPressed: () => Navigator.push(
                              c, MaterialPageRoute(builder: (_) => home)),
                          child: const Text('origin'))))))));
  await tester.tap(find.text('origin'));
  if (pending == null) {
    await tester.pumpAndSettle();
  } else {
    // The loading placeholders move until the list arrives.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }
}

/// Chooses Sarah's consultation and opens the photos step.
Future<void> _continueWithSarah(WidgetTester tester) async {
  await tester.tap(find.text('Sarah Nditiru'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
  await tester.pumpAndSettle();
}

void main() {
  test('the list holds completed consultations only', () {
    final now = DateTime.now();
    // Not completed: never in the list (prescribed from the consultation).
    expect(rxKindName(_queue[0], now), isNull);
    expect(rxKindName(_queue[1], now), isNull);
    expect(rxKindName(_queue[2], now), isNull);
    expect(rxKindName(_queue[3], now), 'awaiting');
    expect(rxKindName(_queue[4], now), 'locked');
    expect(rxKindName(_queue[5], now), isNull);
  });

  test('a prescription only after the consultation has started', () {
    final now = DateTime.now().toUtc();
    AppointmentDto c(String status, {bool chat = false, Duration? startIn}) =>
        _apt('x', 'X', status,
            chat: chat, start: startIn == null ? null : now.add(startIn));
    // Video: someone has joined (IN_CONSULTATION); nobody yet: no.
    expect(rxDispatchAllowed(c('IN_CONSULTATION'), now), isTrue);
    expect(rxDispatchAllowed(c('CONFIRMED'), now), isFalse);
    expect(rxDispatchAllowed(c('WAITING'), now), isFalse);
    // Chat: once its window opens (15 minutes before the start).
    expect(
        rxDispatchAllowed(
            c('CONFIRMED', chat: true, startIn: const Duration(minutes: 10)),
            now),
        isTrue);
    expect(
        rxDispatchAllowed(
            c('CONFIRMED', chat: true, startIn: const Duration(hours: 2)), now),
        isFalse);
    // Completed: within 24 hours, no decision yet.
    expect(rxDispatchAllowed(_queue[3], now), isTrue);
    expect(rxDispatchAllowed(_queue[4], now), isFalse);
    expect(rxHoursLeft(_queue[3], now), 22);
  });

  test('times read as Today / Yesterday in Nairobi time', () {
    final now = DateTime.utc(2026, 11, 24, 9); // 12:00 in Nairobi
    expect(
        rxWhen(DateTime.utc(2026, 11, 24, 7, 30), now: now), 'Today, 10:30 AM');
    expect(rxWhen(DateTime.utc(2026, 11, 23, 13, 15), now: now),
        'Yesterday, 04:15 PM');
    expect(rxWhen(DateTime.utc(2026, 11, 20, 6), now: now), '20 Nov, 09:00 AM');
    expect(rxWhen(null, now: now), '');
  });

  testWidgets('picker: filters, locked rows and Continue', (tester) async {
    await _pump(tester, const ScannerPage());
    expect(tester.takeException(), isNull);
    expect(find.text('Prescriptions'), findsOneWidget);
    expect(find.text(_step1), findsOneWidget);
    expect(find.byTooltip('Past prescriptions'), findsOneWidget);
    expect(find.text('All (2)'), findsOneWidget);
    expect(find.text('Awaiting Rx (1)'), findsOneWidget);
    expect(find.text('Locked (1)'), findsOneWidget);
    // Completed consultations only.
    for (final name in [
      'John Mwangi',
      'Amina Njeri',
      'Peter Kariuki',
      'Old Patient'
    ]) {
      expect(find.text(name), findsNothing, reason: name);
    }
    expect(find.text('Sarah Nditiru'), findsOneWidget);
    expect(find.text('22 h left'), findsOneWidget);
    expect(find.text('Sent. Tap to add a correction note.'), findsOneWidget);

    FilledButton continueButton() => tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue'));
    expect(continueButton().onPressed, isNull, reason: 'nothing picked yet');

    // A sent prescription cannot be picked again; tapping it offers a
    // correction note instead.
    await tester.tap(find.text('David Kimani'));
    await tester.pumpAndSettle();
    expect(find.text('Add a correction note'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(continueButton().onPressed, isNull);

    // Filters narrow the list.
    await tester.ensureVisible(find.text('Awaiting Rx (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Awaiting Rx (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Sarah Nditiru'), findsOneWidget);
    expect(find.text('David Kimani'), findsNothing);
    await tester.ensureVisible(find.text('All (2)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All (2)'));
    await tester.pumpAndSettle();

    // Search by name.
    await tester.enterText(find.byType(TextField), 'sarah');
    await tester.pumpAndSettle();
    expect(find.text('Sarah Nditiru'), findsOneWidget);
    expect(find.text('David Kimani'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();

    // Pick the completed consultation and continue to the capture step.
    await tester.tap(find.text('Sarah Nditiru'));
    await tester.pump();
    expect(continueButton().onPressed, isNotNull);
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Prescription'), findsOneWidget);
    expect(find.text(_step2), findsOneWidget);
    expect(find.text('Dr. Test Doctor'), findsOneWidget);
    expect(find.text('KMPDC Reg. No. 12345'), findsOneWidget);
    expect(find.text('Appointment #AM-sn'), findsOneWidget);
    expect(find.text('Patient Case History'), findsOneWidget);
    expect(find.text('0/5 pages'), findsOneWidget);
    expect(find.text('Handwritten Rx only'), findsOneWidget);
    expect(find.text('Changing consultation clears pages and notes.'),
        findsOneWidget);
    expect(find.text('Dispatch Prescription to Patient'), findsOneWidget);
    expect(
        find.text(
            'Unsent photos are removed from this device when you leave this screen.'),
        findsOneWidget);

    // The advice counter follows the text.
    await tester.enterText(find.byType(TextField), 'Take after meals.');
    await tester.pump();
    expect(find.text('17/1000'), findsOneWidget);

    // Back returns to the picker (pages and notes cleared), not to origin.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text(_step1), findsOneWidget);
    expect(find.text('origin'), findsNothing);
  });

  // The box used to come back empty while the list was still filtered.
  testWidgets('the search box and the list agree after coming back',
      (tester) async {
    await _pump(tester, const ScannerPage());
    await tester.enterText(find.byKey(const ValueKey('rx-search')), 'sarah');
    await tester.pumpAndSettle();
    await _continueWithSarah(tester);
    expect(find.text(_step2), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    final box =
        tester.widget<TextField>(find.byKey(const ValueKey('rx-search')));
    expect(box.controller!.text, 'sarah');
    expect(find.text('All (1)'), findsOneWidget);
    expect(find.text('David Kimani'), findsNothing);
    // Clearing the box brings everyone back.
    await tester.enterText(find.byKey(const ValueKey('rx-search')), '');
    await tester.pumpAndSettle();
    expect(find.text('David Kimani'), findsOneWidget);
  });

  // Continue used to open the chosen patient even while a search hid them.
  testWidgets('a patient hidden by the search cannot be continued with',
      (tester) async {
    await _pump(tester, const ScannerPage());
    FilledButton continueButton() => tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue'));
    await tester.tap(find.text('Sarah Nditiru'));
    await tester.pumpAndSettle();
    expect(continueButton().onPressed, isNotNull);
    await tester.enterText(find.byKey(const ValueKey('rx-search')), 'david');
    await tester.pumpAndSettle();
    expect(find.text('Sarah Nditiru'), findsNothing);
    expect(continueButton().onPressed, isNull);
    // Back in sight, she is still the one chosen.
    await tester.enterText(find.byKey(const ValueKey('rx-search')), '');
    await tester.pumpAndSettle();
    expect(continueButton().onPressed, isNotNull);
  });

  testWidgets('a failed first load says so, not "No consultations here."',
      (tester) async {
    final load = Completer<List<AppointmentDto>>();
    await _pump(tester, const ScannerPage(), pending: load);
    load.completeError(const ApiException(503, 'Service unavailable'));
    await tester.pumpAndSettle();
    expect(find.byType(ErrorPanel), findsOneWidget);
    expect(find.text('No consultations here.'), findsNothing);
  });

  testWidgets('the first load shows placeholders, not an empty list',
      (tester) async {
    final load = Completer<List<AppointmentDto>>();
    await _pump(tester, const ScannerPage(), pending: load);
    expect(find.byType(Skeleton), findsOneWidget);
    expect(find.text('No consultations here.'), findsNothing);
    load.complete(_queue);
    await tester.pumpAndSettle();
    expect(find.byType(Skeleton), findsNothing);
    expect(find.text('Sarah Nditiru'), findsOneWidget);
  });

  testWidgets('with nothing to choose there is no Continue', (tester) async {
    // Only consultations that are not completed.
    await _pump(tester, const ScannerPage(), queue: _queue.sublist(0, 3));
    expect(find.text('No consultations here.'), findsOneWidget);
    expect(find.text('Past prescriptions'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);
    expect(find.byKey(const ValueKey('rx-search')), findsNothing);
  });

  testWidgets('a sent prescription alone cannot be continued with',
      (tester) async {
    await _pump(tester, const ScannerPage(), queue: [_queue[4]]);
    expect(find.text('David Kimani'), findsOneWidget);
    expect(find.text('Sent. Tap to add a correction note.'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);
  });

  testWidgets('choosing a card does not change its size', (tester) async {
    await _pump(tester, const ScannerPage());
    final card = find.ancestor(
        of: find.text('Sarah Nditiru'), matching: find.byType(GlassCard));
    final before = tester.getSize(card);
    expect(find.byIcon(Icons.check), findsNothing);
    await tester.tap(find.text('Sarah Nditiru'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(tester.getSize(card), before);
  });

  testWidgets('the minute refresh does not replay the list entrance',
      (tester) async {
    await _pump(tester, const ScannerPage());
    // Another consultation finishes; it is listed above Sarah's.
    _queue.add(_apt('gw', 'Grace Wanjiru', 'COMPLETED',
        outcome: 'REFERRED',
        completed: _now.subtract(const Duration(hours: 1)),
        start: _now.subtract(const Duration(hours: 2))));
    addTearDown(_queue.removeLast);
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(find.text('Grace Wanjiru'), findsOneWidget);
    final row = tester.widget<Transform>(find
        .descendant(
            of: find
                .ancestor(
                    of: find.text('Sarah Nditiru'),
                    matching: find.byType(Appear))
                .first,
            matching: find.byType(Transform))
        .first);
    expect(row.transform.getTranslation().y, 0);
    await tester.pumpAndSettle();
  });

  testWidgets('dispatching with no pages asks for a page first',
      (tester) async {
    await _pump(tester, ScannerPage(initialAppointment: _queue[0]));
    expect(find.text(_step2), findsOneWidget,
        reason: 'opened for one consultation: straight to capture');
    await tester.tap(find.text('Dispatch Prescription to Patient'));
    await tester.pump();
    expect(find.text('Capture or attach a prescription page first.'),
        findsOneWidget);
    // Opened for one consultation, back leaves the screen.
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('origin'), findsOneWidget);
  });

  group('the server decides', () {
    AppointmentDto withRx(AppointmentDto a, Map<String, dynamic> rx) =>
        AppointmentDto(
            id: a.id,
            number: a.number,
            status: a.status,
            lifecycle: a.lifecycle,
            patientName: a.patientName,
            modality: a.modality,
            clinicalOutcome: a.clinicalOutcome,
            completedAt: a.completedAt,
            end: a.end,
            start: a.start,
            rx: RxEligibility.tryParse(rx));
    tearDown(() => ServerClock.set(Duration.zero));

    test('a video both apps joined counts as started while CONFIRMED', () {
      final a = withRx(_queue[2], {'allowed': true, 'reason': 'OK'});
      expect(rxDispatchAllowed(a), isTrue);
    });

    test('a chat with an open window but no patient message is refused', () {
      final a = withRx(_apt('c', 'Chat', 'CONFIRMED', chat: true), {
        'allowed': false,
        'reason': 'NOT_STARTED',
        'message':
            'A prescription can be sent once the consultation has started.'
      });
      expect(rxDispatchAllowed(a), isFalse);
      expect(rxBlockedReason(a), contains('has started'));
    });

    test('deadlines follow the server clock, not the phone', () {
      final closes = DateTime.now().toUtc().add(const Duration(hours: 3));
      final a = withRx(_queue[3], {
        'allowed': true,
        'reason': 'OK',
        'closes_at': closes.toIso8601String()
      });
      expect(rxWindowOpen(a), isTrue);
      expect(rxHoursLeft(a), 3);
      // The phone is 4 hours behind the server: the window has closed.
      ServerClock.set(const Duration(hours: 4));
      expect(rxWindowOpen(a), isFalse);
      // 2.5 hours ahead: under an hour left, so the capture step warns.
      ServerClock.set(const Duration(minutes: 150));
      expect(rxClosingSoon(a), isTrue);
    });

    test('the server clock is read from the Date header', () {
      final received = DateTime.utc(2026, 11, 24, 10);
      ServerClock.observe('Tue, 24 Nov 2026 12:00:00 GMT',
          receivedAt: received);
      final now = ServerClock.now();
      expect(now.difference(DateTime.now().toUtc()).inMinutes, closeTo(120, 1));
      ServerClock.observe('not a date');
      expect(ServerClock.now().difference(now).inSeconds.abs(), lessThan(5));
    });
  });

  // Edge cases 2027-01-01, EC-06: advice travels with a page, so words typed
  // when only "Finish Dispatch" was left went nowhere.
  testWidgets('advice cannot be typed when no page is left to carry it',
      (tester) async {
    await _pump(tester, const ScannerPage(), repository: _PagesSent());
    await _continueWithSarah(tester);
    expect(find.text('Finish Dispatch'), findsOneWidget);
    final advice =
        tester.widget<TextField>(find.byKey(const ValueKey('rx-advice')));
    expect(advice.enabled, isFalse);
    expect(find.textContaining('correction note'), findsOneWidget);
  });

  testWidgets('opened for a consultation that has not started, it explains why',
      (tester) async {
    await _pump(tester, ScannerPage(initialAppointment: _queue[2]));
    expect(
        find.text(
            'A prescription for Peter Kariuki can be sent once the consultation has started.'),
        findsOneWidget);
    expect(find.text(_step1), findsOneWidget);
    expect(find.text(_step2), findsNothing);
  });

  for (final size in const [Size(320, 568), Size(412, 915)]) {
    testWidgets('both steps lay out without overflow at $size', (tester) async {
      await _pump(tester, const ScannerPage(), size: size);
      expect(tester.takeException(), isNull);
      // Below the fold on small phones: scroll down like a doctor would.
      await tester.scrollUntilVisible(find.text('Sarah Nditiru'), 100,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sarah Nditiru'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Patient Case History'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Choose File'), 200,
          scrollable: find.byType(Scrollable).first);
      expect(tester.takeException(), isNull);
      expect(find.text('Prescription photos'), findsOneWidget);
    });
  }

  for (final dark in [false, true]) {
    testWidgets(
        'both steps fit very large text and the keyboard '
        '(${dark ? 'dark' : 'light'})', (tester) async {
      await _pump(tester, const ScannerPage(),
          size: const Size(360, 640), textScale: 2, dark: dark);
      final page = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(find.text('Sarah Nditiru'), 200,
          scrollable: page);
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Sarah Nditiru'));
      await tester.pumpAndSettle();
      await _continueWithSarah(tester);
      expect(find.text(_step2), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.byKey(const ValueKey('rx-advice')));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('the summary fits very large text (${dark ? 'dark' : 'light'})',
        (tester) async {
      await _pump(
          tester,
          Scaffold(
              body: rxSubmittedPreview(
                  patient: 'Sarah Nditiru', pages: 2, at: DateTime.now())),
          size: const Size(360, 640),
          textScale: 2,
          dark: dark);
      expect(tester.takeException(), isNull);
      expect(find.text('Prescription Submitted!'), findsOneWidget);
    });
  }
}
