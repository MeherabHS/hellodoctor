// The page after a video call sends the prescription itself (product owner,
// 2026-12-24): no detour through Smart Rx, no way out without a decision, and
// nothing lost to a slip, a bad connection or a second device.
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/features/doctor/call_close_out_page.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';

import 'doctor_cubit_test.dart' show StubDoctorRepository;
import 'hold.dart';

AppointmentDto _visit(
        {String status = 'IN_CONSULTATION',
        String? outcome,
        RxEligibility? rx}) =>
    AppointmentDto(
        id: 'a1',
        status: status,
        lifecycle: status,
        patientName: 'After Call Patient',
        modality: 'VIDEO',
        clinicalOutcome: outcome,
        rx: rx);

class _Server extends StubDoctorRepository {
  AppointmentDto listed = _visit();

  /// Calls in the order the server received them.
  final calls = <String>[];
  int endCallFails = 0;
  bool refuseUpload = false;

  /// The server's answer to closing a visit the patient never joined
  /// (`ensure_took_place`).
  String? notTakenPlace;

  @override
  Future<List<AppointmentDto>> queue({int limit = 25, int offset = 0}) async =>
      [listed];
  @override
  Future<Set<String>> uploadedRxPages(String id) async => {};
  @override
  Future<void> endCall(String id) async {
    calls.add('end-call');
    if (endCallFails-- > 0) throw const ApiException(null, 'No connection.');
  }

  @override
  Future<dynamic> uploadPrescription(
      String id, String base64Photo, String? notes,
      {String? mimeType, void Function(int, int)? onSendProgress}) async {
    calls.add('page');
    if (refuseUpload) {
      throw const ApiException(
          409, 'The prescription has already been dispatched.');
    }
    return {'id': 'p1'};
  }

  @override
  Future<Json> complete(String id, String outcome) async {
    calls.add(outcome);
    return {};
  }

  @override
  Future<Json> completeNoRx(String id, String reason) async {
    calls.add('no-rx');
    if (notTakenPlace case final why?) throw ApiException(409, why);
    return {};
  }
}

class _Quiet extends NotificationCubit {
  _Quiet(super.repo);
  @override
  Future<void> load() async {}
}

Future<_Server> _open(WidgetTester tester,
    {AppointmentDto? before,
    AppointmentDto? listed,
    bool told = true,
    int endCallFails = 0,
    Size size = const Size(412, 1500),
    double textScale = 1,
    bool dark = false}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = _Server()..endCallFails = endCallFails;
  if (listed != null) server.listed = listed;
  final cubit = DoctorCubit(server);
  addTearDown(cubit.close);
  final notices = _Quiet(NotificationRepository(ApiClient(dio: Dio())));
  addTearDown(notices.close);
  await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<DoctorCubit>.value(value: cubit),
        BlocProvider<NotificationCubit>.value(value: notices),
      ],
      child: MaterialApp(
          theme: dark
              ? DoctorTokens.doctorDarkTheme()
              : DoctorTokens.doctorTheme(),
          builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!),
          home: Scaffold(
              body: Builder(
                  builder: (c) => TextButton(
                      onPressed: () => Navigator.push(
                          c,
                          MaterialPageRoute(
                              builder: (_) => CallCloseOutPage(
                                  callEndTold: told,
                                  appointment: before ?? _visit()))),
                      child: const Text('home')))))));
  await tester.tap(find.text('home'));
  await tester.pumpAndSettle();
  return server;
}

/// Takes a photo and accepts it in the review.
Future<void> _addPhoto(WidgetTester tester) async {
  final dir = Directory.systemTemp.createTempSync('after_call_');
  addTearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });
  final photo = File('${dir.path}/page1.jpg')
    ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 1, 2, 3]); // starts as a JPEG does
  const picker = MethodChannel('plugins.flutter.io/image_picker');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
      picker, (call) async => call.method == 'pickImage' ? photo.path : null);
  addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
  for (final step in [
    find.text('Take a photo of the prescription'),
    find.byKey(const ValueKey('photo-review-use')),
  ]) {
    await tester.runAsync(() async {
      await tester.tap(step);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }
  expect(find.text('1/5 pages'), findsOneWidget);
}

/// Lets work that began in real time (reading the photo) carry on.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pumpAndSettle();
  }
}

/// Taps Dispatch, holds to confirm, and lets the page be read from disk and
/// sent.
Future<void> _dispatch(WidgetTester tester) async {
  await tester.tap(find.text('Dispatch Prescription to Patient'));
  await holdToConfirm(tester);
  for (var i = 0; i < 8; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  testWidgets('the prescription is photographed, sent and closed right here',
      (tester) async {
    final server = await _open(tester);
    expect(find.text('Video call ended'), findsOneWidget);
    expect(find.textContaining('before you continue'), findsOneWidget);
    expect(find.text('After Call Patient'), findsOneWidget);
    expect(find.text('Take a photo of the prescription'), findsOneWidget);
    // Not the Smart Rx picker, and nothing that leads away.
    expect(find.textContaining('Step '), findsNothing);
    expect(find.byTooltip('Back'), findsNothing);
    await _addPhoto(tester);
    await _dispatch(tester);
    expect(server.calls, ['page', 'COMPLETED_WITH_RX']);
    expect(find.text('Prescription Submitted!'), findsOneWidget);
    expect(find.text('Send Another Prescription'), findsNothing);
    await tester.tap(find.text('Done'));
    await _settle(tester);
    expect(find.byType(CallCloseOutPage), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('the list read before the call does not block sending',
      (tester) async {
    const before = RxEligibility(allowed: false, reason: 'NOT_STARTED');
    await _open(tester, before: _visit(status: 'CONFIRMED', rx: before));
    expect(find.text('Take a photo of the prescription'), findsOneWidget);
    expect(find.byKey(const ValueKey('rx-after-call-refused')), findsNothing);
  });

  // Edge cases 2027-01-01, EC-02: the server refuses to close a visit that
  // never took place, and this page could then not be left at all.
  testWidgets('a patient who never joined: it says why, and can be left',
      (tester) async {
    const why = 'A prescription can be sent once the consultation has started.';
    final server = await _open(tester,
        listed: _visit(
            status: 'CONFIRMED',
            rx: const RxEligibility(
                allowed: false, reason: 'NOT_STARTED', message: why)));
    expect(find.text(why), findsOneWidget);
    expect(find.text('No prescription needed'), findsNothing,
        reason: 'the server would refuse it');
    // Nothing on the page may still ask for what cannot be done.
    expect(find.textContaining('there is nothing to record'), findsOneWidget);
    expect(find.textContaining('before you continue'), findsNothing);
    expect(find.text('Take a photo of the prescription'), findsNothing);
    expect(find.text('Dispatch Prescription to Patient'), findsNothing);
    expect(find.byKey(const ValueKey('rx-advice')), findsNothing);
    expect(find.text('Call dropped? Rejoin call'), findsOneWidget);
    await tester.tap(find.text('Leave: the patient did not join'));
    await tester.pumpAndSettle();
    expect(server.calls, isEmpty);
    expect(find.byType(CallCloseOutPage), findsNothing);
  });

  testWidgets('a patient who joins after all: the prescription comes back',
      (tester) async {
    final server = await _open(tester,
        listed: _visit(
            status: 'CONFIRMED',
            rx: const RxEligibility(
                allowed: false, reason: 'NOT_STARTED', message: 'Not yet.')));
    expect(find.text('Dispatch Prescription to Patient'), findsNothing);
    server.listed = _visit();
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text('Take a photo of the prescription'), findsOneWidget);
    expect(find.text('Dispatch Prescription to Patient'), findsOneWidget);
    expect(find.text('No prescription needed'), findsOneWidget);
    expect(find.text('Leave: the patient did not join'), findsNothing);
  });

  testWidgets('a refused close shows the server\'s reason and can be left',
      (tester) async {
    const why = 'A consultation can be completed once it has started.';
    // The list has not caught up yet: it still says the call is going on.
    final server = await _open(tester)
      ..notTakenPlace = why;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(CallCloseOutPage), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No prescription needed'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Follow-up — no prescription needed').last);
    await tester.pumpAndSettle();
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(server.calls, ['no-rx']);
    expect(find.text(why), findsOneWidget);
    expect(find.text('A decision is already recorded for this consultation.'),
        findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(CallCloseOutPage), findsNothing);
  });

  testWidgets('photos already added are not thrown away by a slip',
      (tester) async {
    final server = await _open(tester);
    await _addPhoto(tester);
    await tester.tap(find.text('No prescription needed'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
        find.textContaining('You added prescription photos'), findsOneWidget);
    expect(find.text('Reason for no prescription'), findsNothing);
    await tester.tap(find.text('Call dropped? Rejoin call'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Rejoin the call?'), findsOneWidget);
    await tester.tap(find.text('Stay'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('1/5 pages'), findsOneWidget);
    expect(server.calls, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a decision from another device closes the page', (tester) async {
    final server = await _open(tester);
    await _addPhoto(tester);
    server
      ..refuseUpload = true
      ..listed = _visit(status: 'COMPLETED', outcome: 'COMPLETED_WITH_RX');
    await _dispatch(tester);
    await _settle(tester);
    expect(find.byType(CallCloseOutPage), findsNothing);
    expect(find.text('A decision is already recorded for this consultation.'),
        findsOneWidget);
    expect(server.calls, ['page'], reason: 'nothing is completed twice');
  });

  testWidgets('a failed page says why and only it is sent again',
      (tester) async {
    final server = await _open(tester);
    await _addPhoto(tester);
    server.refuseUpload = true;
    await _dispatch(tester);
    expect(find.text('Prescription Submitted!'), findsNothing);
    expect(find.textContaining('Page 1: The prescription has already'),
        findsOneWidget);
    expect(find.text('Retry Failed Pages'), findsOneWidget);
    server.refuseUpload = false;
    // The same page again: not asked a second time.
    await tester.tap(find.text('Retry Failed Pages'));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(server.calls, ['page', 'page', 'COMPLETED_WITH_RX']);
    expect(find.text('Prescription Submitted!'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // The server takes an empty room for a dropped call unless it is told the
  // Doctor ended it, and then allows 3 minutes only.
  testWidgets('the end of the call is told again until the server has it',
      (tester) async {
    final server = await _open(tester, told: false, endCallFails: 2);
    expect(server.calls, ['end-call']);
    await tester.pump(const Duration(seconds: 15));
    await tester.pump(const Duration(seconds: 15));
    expect(server.calls, hasLength(3));
    await tester.pump(const Duration(seconds: 60));
    expect(server.calls, hasLength(3), reason: 'it stops once told');
  });

  testWidgets('a call end the server already has is not told again',
      (tester) async {
    final server = await _open(tester);
    await tester.pump(const Duration(seconds: 60));
    expect(server.calls, isEmpty);
  });

  for (final dark in [false, true]) {
    testWidgets(
        'small phone, very large text, no overflow (${dark ? 'dark' : 'light'})',
        (tester) async {
      await _open(tester, size: const Size(360, 740), textScale: 2, dark: dark);
      expect(tester.takeException(), isNull);
      expect(find.text('No prescription needed').hitTestable(), findsOneWidget);
    });
  }
}
