import 'package:flutter/services.dart';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/media/camera_return.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';
import 'package:hellodoctor_mobile/features/doctor/call_close_out_page.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:image/image.dart' as img;

import 'doctor_cubit_test.dart' show StubDoctorRepository;
import 'hold.dart';

// Product-owner rules, 2026-11-13: ending a video call requires a recorded
// prescription decision; "no Rx" is Follow-up or an explained Other reason;
// once dispatched, the Rx for that consultation cannot be sent again.

class _Repo extends StubDoctorRepository {
  final noRx = <String, String>{};
  final completed = <String, String>{};

  /// The server already holds a decision for a1 (recorded elsewhere).
  bool alreadyDecided = false;

  /// The server cannot complete the consultation now.
  bool refuseComplete = false;

  /// Rx pages already uploaded for a1 (an earlier visit that did not finish).
  int serverPages = 0;
  int uploads = 0;
  @override
  Future<Set<String>> uploadedRxPages(String id) async {
    if (listFails) throw const ApiException(null, 'No connection.');
    return {for (var i = 1; i <= serverPages + stored; i++) 's$i'};
  }

  /// Pages stored in this visit, whether or not the doctor was told.
  int stored = 0;

  /// What the next uploads do instead of answering: 'lost' stores the page
  /// and drops the answer, 'gone' never reaches the server.
  final mishaps = <String>[];
  bool listFails = false;
  @override
  Future<dynamic> uploadPrescription(
      String id, String base64Photo, String? notes,
      {String? mimeType, void Function(int, int)? onSendProgress}) async {
    onSendProgress?.call(1, 1);
    final mishap = mishaps.isEmpty ? null : mishaps.removeAt(0);
    if (mishap == 'lost') stored++;
    if (mishap != null) throw const ApiException(null, 'No connection.');
    uploads++;
    stored++;
    return {'id': 's${serverPages + stored}'};
  }

  @override
  Future<Json> completeNoRx(String id, String reason) async {
    if (alreadyDecided) throw const ApiException(409, 'Already completed.');
    noRx[id] = reason;
    return {};
  }

  @override
  Future<List<AppointmentDto>> queue({int limit = 25, int offset = 0}) async =>
      alreadyDecided
          ? const [
              AppointmentDto(
                  id: 'a1',
                  status: 'COMPLETED',
                  lifecycle: 'COMPLETED',
                  clinicalOutcome: 'COMPLETED_NO_RX')
            ]
          : [listed ?? _apt()];

  /// What the server lists for a1; the consultation under way by default.
  AppointmentDto? listed;

  /// Tries that "end call" fails for want of a connection, and those made.
  int endCallFails = 0, endCalls = 0;
  @override
  Future<void> endCall(String id) async {
    endCalls++;
    if (endCallFails-- > 0) throw const ApiException(null, 'No connection.');
  }

  @override
  Future<Json> complete(String id, String outcome) async {
    if (refuseComplete) throw const ApiException(503, 'Unavailable.');
    completed[id] = outcome;
    return {};
  }
}

class _QuietNotifications extends NotificationCubit {
  _QuietNotifications(super.repo);
  @override
  Future<void> load() async {}
}

AppointmentDto _apt(
        {String status = 'IN_CONSULTATION',
        String? outcome,
        DateTime? completed}) =>
    AppointmentDto(
        id: 'a1',
        status: status,
        lifecycle: status,
        patientName: 'Close Out Tester',
        modality: 'VIDEO',
        clinicalOutcome: outcome,
        completedAt: completed?.toIso8601String(),
        end: completed);

Future<_Repo> _pump(WidgetTester tester, Widget home,
    {int serverPages = 0}) async {
  tester.view.physicalSize = const Size(412, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final repo = _Repo()..serverPages = serverPages;
  final cubit = DoctorCubit(repo);
  addTearDown(cubit.close);
  final notifications =
      _QuietNotifications(NotificationRepository(ApiClient(dio: Dio())));
  addTearDown(notifications.close);
  await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<DoctorCubit>.value(value: cubit),
        BlocProvider<NotificationCubit>.value(value: notifications),
      ],
      child: MaterialApp(
          home: Scaffold(
              body: Builder(
                  builder: (c) => Center(
                      child: TextButton(
                          onPressed: () => Navigator.push(
                              c, MaterialPageRoute(builder: (_) => home)),
                          child: const Text('origin'))))))));
  await tester.tap(find.text('origin'));
  await tester.pumpAndSettle();
  return repo;
}

/// Takes a photo for the first page and accepts it. The picked page is read
/// from disk and shown first, so it can be turned upright (product owner,
/// 2026-12-23); it waits in real time, so it is accepted there.
Future<void> _addPhoto(WidgetTester tester) async {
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
}

/// Counts how often a file is asked for; none is ever chosen.
class _NoFiles extends FilePicker {
  int asked = 0;
  @override
  Future<FilePickerResult?> pickFiles(
      {String? dialogTitle,
      String? initialDirectory,
      FileType type = FileType.any,
      List<String>? allowedExtensions,
      Function(FilePickerStatus)? onFileLoading,
      bool allowCompression = true,
      int compressionQuality = 30,
      bool allowMultiple = false,
      bool withData = false,
      bool withReadStream = false,
      bool lockParentWindow = false,
      bool readSequential = false}) async {
    asked++;
    return null;
  }
}

void main() {
  final now = DateTime.utc(2026, 11, 13, 12);

  test('a dispatched or no-Rx consultation can never take an Rx again', () {
    final recent = now.subtract(const Duration(hours: 1));
    expect(rxDispatchAllowed(_apt(), now), isTrue);
    expect(
        rxDispatchAllowed(
            _apt(
                status: 'COMPLETED',
                outcome: 'COMPLETED_WITH_RX',
                completed: recent),
            now),
        isFalse);
    expect(
        rxDispatchAllowed(
            _apt(
                status: 'COMPLETED',
                outcome: 'COMPLETED_NO_RX',
                completed: recent),
            now),
        isFalse);
    // A referred consultation keeps the 24-hour late-Rx path.
    expect(
        rxDispatchAllowed(
            _apt(status: 'COMPLETED', outcome: 'REFERRED', completed: recent),
            now),
        isTrue);
  });

  testWidgets('the Rx screen for an already-decided consultation is locked',
      (tester) async {
    await _pump(
        tester,
        ScannerPage(
            initialAppointment: _apt(
                status: 'COMPLETED',
                outcome: 'COMPLETED_WITH_RX',
                completed: DateTime.now()
                    .toUtc()
                    .subtract(const Duration(hours: 1)))));
    expect(find.textContaining('is already recorded and cannot be changed'),
        findsOneWidget);
    expect(find.text('Step 1 of 2 • Choose the patient'), findsOneWidget,
        reason: 'the consultation is not preselected');
    expect(
        find.text('Step 2 of 2 • Add the prescription photos'), findsNothing);
  });

  testWidgets('the close-out cannot be dismissed with back', (tester) async {
    await _pump(tester, CallCloseOutPage(appointment: _apt()));
    expect(find.text('Video call ended'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(CallCloseOutPage), findsOneWidget);
    expect(find.textContaining('Record the prescription decision before'),
        findsOneWidget);
  });

  testWidgets('No prescription needed â†’ Follow-up records it and closes',
      (tester) async {
    final repo = await _pump(tester, CallCloseOutPage(appointment: _apt()));
    await tester.tap(find.text('No prescription needed'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(noRxFollowUpReason).last);
    await tester.pumpAndSettle();
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(repo.noRx['a1'], noRxFollowUpReason);
    expect(find.byType(CallCloseOutPage), findsNothing);
    expect(find.text('origin'), findsOneWidget);
  });

  // Bug audit Care H5 (2026-12-22): after a real conflict (the decision was
  // already recorded elsewhere) the close-out page could not be left.
  testWidgets('a decision already on the server closes the page',
      (tester) async {
    final repo = await _pump(tester, CallCloseOutPage(appointment: _apt()));
    repo.alreadyDecided = true;
    await tester.tap(find.text('No prescription needed'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(noRxFollowUpReason).last);
    await tester.pumpAndSettle();
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(find.byType(CallCloseOutPage), findsNothing);
    expect(find.text('origin'), findsOneWidget);
    expect(find.text('A decision is already recorded for this consultation.'),
        findsOneWidget);
  });

  testWidgets('Other reason must be explained', (tester) async {
    final repo = await _pump(tester, CallCloseOutPage(appointment: _apt()));
    await tester.tap(find.text('No prescription needed'));
    await tester.pumpAndSettle();
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(find.text('Select a reason.'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Other reason').last);
    await tester.pumpAndSettle();
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(find.text('Please explain the reason.'), findsOneWidget);
    expect(repo.noRx, isEmpty);
    await tester.enterText(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)),
        'Patient already on effective treatment');
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(repo.noRx['a1'], 'Patient already on effective treatment');
    expect(find.byType(CallCloseOutPage), findsNothing);
  });

  testWidgets('there is no refer or escalate outcome', (tester) async {
    await _pump(tester, CallCloseOutPage(appointment: _apt()));
    expect(find.text('Refer or escalate'), findsNothing);
    expect(find.text('Dispatch Prescription to Patient'), findsOneWidget);
    expect(find.text('No prescription needed'), findsOneWidget);
  });

  // Bug audit Care H2 (2026-12-22): Back while the pages were being sent
  // left the screen; the remaining pages were dropped, the consultation
  // stayed open and sending again later duplicated pages.
  testWidgets('Back while sending keeps the doctor on Smart Rx',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('rx_h2_');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final photo = File('${dir.path}/page1.jpg')
      ..writeAsBytesSync([0xFF, 0xD8, 0xFF]);
    const picker = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        picker, (call) async => call.method == 'pickImage' ? photo.path : null);
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));

    await _pump(tester, ScannerPage(initialAppointment: _apt()));
    await _addPhoto(tester);
    expect(find.text('1/5 pages'), findsOneWidget,
        reason: 'the page is listed');
    await tester.tap(find.text('Dispatch Prescription to Patient'));
    await holdToConfirm(tester);
    // Sending: the page upload is under way.
    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ScannerPage), findsOneWidget);
    expect(
        find.text(
            'Sending the prescription. Stay on this screen until it finishes.'),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('camera, gallery and files can add the first and the next page',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('rx_sources_');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final photo = File('${dir.path}/page1.jpg')
      ..writeAsBytesSync([0xFF, 0xD8, 0xFF]);
    const picker = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final asked = <String>[];
    messenger.setMockMethodCallHandler(picker, (call) async {
      if (call.method != 'retrieve') asked.add(call.method);
      return call.method == 'pickImage' ? photo.path : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    final files = _NoFiles();
    FilePicker.platform = files;

    await _pump(tester, ScannerPage(initialAppointment: _apt()));
    // No page yet: the area is the camera, the other two are below it.
    await tester.tap(find.text('Gallery'));
    await tester.pump();
    expect(asked, ['pickMultiImage']);
    await tester.tap(find.text('Choose File'));
    await tester.pump();
    expect(files.asked, 1);
    expect(find.text('Add page'), findsNothing);
    await _addPhoto(tester);
    expect(asked, ['pickMultiImage', 'pickImage']);
    expect(find.text('1/5 pages'), findsOneWidget);
    expect(find.text('Take a photo of the prescription'), findsNothing);

    // With a page listed, "Add page" offers the same three.
    Future<void> add(String source) async {
      await tester.tap(find.text('Add page'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      for (final label in ['Camera', 'Gallery', 'Choose File']) {
        expect(find.text(label), findsOneWidget);
      }
      await tester.tap(find.text(source));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await add('Gallery');
    expect(asked.last, 'pickMultiImage');
    await add('Choose File');
    expect(files.asked, 2);

    // Removing is easy to hit; the last page gone, the area is back.
    final remove = find
        .ancestor(
            of: find.byIcon(Icons.close),
            matching: find.byType(GestureDetector))
        .first;
    expect(tester.getSize(remove), const Size(48, 48));
    await tester.tap(remove);
    await tester.pump();
    expect(find.text('0/5 pages'), findsOneWidget);
    expect(find.text('Take a photo of the prescription'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // Edge cases 2027-01-01, EC-24: after two refusals Android no longer asks,
  // and the camera button did nothing at all.
  testWidgets('a refused camera says what can be done', (tester) async {
    const picker = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(picker, (call) async {
      if (call.method == 'pickImage') {
        throw PlatformException(code: 'camera_access_denied');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    await _pump(tester, ScannerPage(initialAppointment: _apt()));
    await tester.tap(find.text('Take a photo of the prescription'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(cameraOffText), findsOneWidget);
    expect(find.text('Open Settings'), findsOneWidget);
    expect(find.text('0/5 pages'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // Product owner (2026-12-23): a page can be turned upright before it is
  // listed; the turned page replaces the picker's copy that is uploaded.
  testWidgets('a page turned before it is listed is saved turned',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('rx_turn_');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final photo = File('${dir.path}/page1.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 4, height: 2)));
    const picker = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        picker, (call) async => call.method == 'pickImage' ? photo.path : null);
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));

    await _pump(tester, ScannerPage(initialAppointment: _apt()));
    await tester.runAsync(() async {
      await tester.tap(find.text('Take a photo of the prescription'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const ValueKey('photo-review-rotate')));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('photo-review-use')));
      for (var i = 0;
          i < 50 && find.text('1/5 pages').evaluate().isEmpty;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      }
    });
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('1/5 pages'), findsOneWidget,
        reason: 'the page is listed');
    final saved = img.decodeJpg(photo.readAsBytesSync())!;
    expect((saved.width, saved.height), (2, 4));
    await tester.pumpWidget(const SizedBox());
  });

  // Edge cases 2027-01-01, EC-09: a page whose answer got lost was removed
  // and photographed again; the patient had both, the wrong one included.
  group('a failed page is removed only when it never arrived', () {
    Future<_Repo> failed(WidgetTester tester, List<String> mishaps,
        {int serverPages = 0, int pages = 1}) async {
      final dir = Directory.systemTemp.createTempSync('rx_ec09_');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      });
      const picker = MethodChannel('plugins.flutter.io/image_picker');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var n = 0;
      messenger.setMockMethodCallHandler(picker, (call) async {
        if (call.method != 'pickImage') return null;
        n++;
        return (File('${dir.path}/page$n.jpg')
              ..writeAsBytesSync([0xFF, 0xD8, 0xFF, n]))
            .path;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
      final repo = await _pump(tester, ScannerPage(initialAppointment: _apt()),
          serverPages: serverPages);
      repo.mishaps.addAll(mishaps);
      await _addPhoto(tester);
      await tester.tap(find.text('Dispatch Prescription to Patient'));
      await holdToConfirm(tester);
      // The page is read from disk, which takes real time.
      for (var i = 0;
          i < 20 && find.text('Retry Failed Pages').evaluate().isEmpty;
          i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(find.text('Retry Failed Pages'), findsOneWidget);
      return repo;
    }

    testWidgets('it reached the patient: it stays, and the doctor is told',
        (tester) async {
      final repo = await failed(tester, ['lost'], serverPages: 1);
      await tester.tap(find.bySemanticsLabel('Remove page 1'));
      await tester.pumpAndSettle();
      expect(find.text('This page was already sent'), findsOneWidget);
      expect(
          find.textContaining('It reached Close Out Tester'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.textContaining('failed'), findsNothing);
      expect(find.bySemanticsLabel('Remove page 1'), findsNothing);
      expect(repo.stored, 1);
    });

    testWidgets('it never arrived: it goes', (tester) async {
      final repo = await failed(tester, ['gone']);
      await tester.tap(find.bySemanticsLabel('Remove page 1'));
      await tester.pumpAndSettle();
      expect(find.text('0/5 pages'), findsOneWidget);
      expect(repo.stored, 0);
    });

    testWidgets('nobody can tell: it stays and can be retried', (tester) async {
      final repo = await failed(tester, ['lost']);
      repo.listFails = true;
      await tester.tap(find.bySemanticsLabel('Remove page 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
          find.textContaining('may have reached the patient'), findsOneWidget);
      expect(find.text('Retry Failed Pages'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    test('which page arrived', () {
      String? who(Set<String>? before, Set<String>? now,
              {Set<String> known = const {}, int unsure = 1}) =>
          arrivedRxPage(before: before, now: now, known: known, unsure: unsure);
      expect(who({}, {'a'}), 'a');
      expect(who({'a'}, {'a'}), '');
      expect(who({'a'}, {'a', 'b'}, known: {'b'}), '');
      expect(who({}, {'a', 'b'}, unsure: 2), isNotEmpty);
      expect(who({}, {'a'}, unsure: 2), isNull, reason: 'one of the two');
      expect(who(null, {'a'}), isNull, reason: 'it may be an older page');
      expect(who({}, null), isNull);
    });
  });

  // Bug audit Care H2, the remaining gap: after the app was closed mid-
  // dispatch, the pages already on the server were invisible and sent
  // again. Now they are shown and dispatched without uploading.
  testWidgets('pages already on the server are finished, not sent again',
      (tester) async {
    final repo = await _pump(tester, ScannerPage(initialAppointment: _apt()),
        serverPages: 2);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rx-on-server')), findsOneWidget);
    expect(find.textContaining('2 pages are already sent'), findsOneWidget);
    await tester.tap(find.text('Finish Dispatch'));
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(repo.uploads, 0);
    expect(repo.completed['a1'], 'COMPLETED_WITH_RX');
  });

  testWidgets('the sent tick waits for the server', (tester) async {
    final repo = await _pump(tester, ScannerPage(initialAppointment: _apt()),
        serverPages: 1);
    repo.refuseComplete = true;
    await tester.tap(find.text('Finish Dispatch'));
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(find.text('Prescription Submitted!'), findsNothing);
    expect(find.byType(SuccessTick), findsNothing);

    repo.refuseComplete = false;
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await tester.tap(find.text('Finish Dispatch'));
    await tester.pumpAndSettle();
    expect(repo.completed['a1'], 'COMPLETED_WITH_RX');
    expect(find.text('Prescription Submitted!'), findsOneWidget);
    expect(find.byType(SuccessTick), findsOneWidget);
  });
}
