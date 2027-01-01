import 'package:dio/dio.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/validation/upload_validation.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/pre_consult_intake_modal.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'hold.dart';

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

class _FakeRepo extends BookingRepository {
  _FakeRepo(this.uploads)
      : super(ApiClient(dio: Dio(), tokenStore: _NoopStore()));
  IntakeUploads uploads;
  final removed = <String>[];
  Object? removeError;
  final sentBatches = <int>[];
  int failOnBatch = -1;

  /// The next request arrives and its answer is lost.
  bool loseAnswer = false;
  Completer<void>? hold;

  @override
  Future<int> uploadIntake(
      String appointmentId, List<Map<String, String>> files,
      {void Function(int sent, int total)? onSendProgress}) async {
    onSendProgress?.call(1, 2);
    if (hold != null) await hold!.future;
    if (sentBatches.length == failOnBatch) {
      failOnBatch = -1;
      throw const ApiException(409, 'Upload failed.');
    }
    sentBatches.add(files.length);
    if (loseAnswer) {
      loseAnswer = false;
      final had = uploads.documents;
      uploads = IntakeUploads(editable: true, documents: [
        ...had,
        for (var i = 0; i < files.length; i++)
          IntakeUploadDto(
              id: 'n$i',
              pageNumber: had.length + i + 1,
              mimeType: 'image/jpeg'),
      ]);
      throw const ApiException(null, 'No answer.');
    }
    return files.length;
  }

  @override
  Future<IntakeUploads> intakeUploads(String appointmentId) async => uploads;

  @override
  Future<void> removeIntake(String appointmentId, String documentId) async {
    if (removeError != null) throw removeError!;
    removed.add(documentId);
  }
}

Widget _host(BookingRepository repo) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: PreConsultIntakeModal(
            doctorName: 'Dr. Amina Odhiambo',
            appointmentId: 'apt-1',
            repo: repo),
      ),
    );

const _twoPages = IntakeUploads(editable: true, documents: [
  IntakeUploadDto(id: 'd1', pageNumber: 1, mimeType: 'image/jpeg'),
  IntakeUploadDto(id: 'd2', pageNumber: 2, mimeType: 'image/jpeg'),
]);

/// Taps [target] and lets real file reads run until [until] shows (at most
/// 5 s): picked files are read from disk, outside the fake clock.
Future<void> _tapUntil(WidgetTester tester, Finder target, Finder until) async {
  await tester.runAsync(() async {
    await tester.tap(target);
    for (var i = 0; i < 50 && until.evaluate().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
}

final _usePhoto = find.byKey(const ValueKey('photo-review-use'));

void main() {
  testWidgets('lists uploaded pages and removes one after confirmation',
      (tester) async {
    final repo = _FakeRepo(_twoPages);
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();

    expect(find.text('Already uploaded'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(find.text('Page 2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('intake-remove-d2')));
    await tester.pumpAndSettle();
    expect(find.text('Remove this page?'), findsOneWidget);
    await holdToConfirm(tester);

    expect(repo.removed, ['d2']);
    expect(find.text('Page 2'), findsNothing);
    expect(find.text('Page 1'), findsOneWidget);
  });

  testWidgets('cancelling the confirmation keeps the page', (tester) async {
    final repo = _FakeRepo(_twoPages);
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('intake-remove-d1')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(repo.removed, isEmpty);
    expect(find.text('Page 1'), findsOneWidget);
  });

  testWidgets('a server refusal shows its message and keeps the page',
      (tester) async {
    final repo = _FakeRepo(_twoPages)
      ..removeError = const ApiException(
          409, 'Uploads can no longer be changed for this consultation.');
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('intake-remove-d1')));
    await tester.pumpAndSettle();
    await holdToConfirm(tester);

    expect(find.text('Uploads can no longer be changed for this consultation.'),
        findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
  });

  testWidgets('a closed consultation shows pages read-only', (tester) async {
    final repo = _FakeRepo(const IntakeUploads(editable: false, documents: [
      IntakeUploadDto(id: 'd1', pageNumber: 1, mimeType: 'image/jpeg'),
    ]));
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();

    expect(find.text('Page 1'), findsOneWidget);
    expect(find.byKey(const ValueKey('intake-remove-d1')), findsNothing);
    expect(find.text('Uploads for this consultation can no longer be changed.'),
        findsOneWidget);
  });

  test('IntakeUploads parses the server response', () {
    final parsed = IntakeUploads.fromJson({
      'editable': true,
      'documents': [
        {'id': 'a', 'page_number': 3, 'mime_type': 'application/pdf'},
        {'page_number': 4},
      ],
    });
    expect(parsed.editable, isTrue);
    expect(parsed.documents, hasLength(1));
    expect(parsed.documents.single.pageNumber, 3);
    expect(parsed.documents.single.isPdf, isTrue);
  });

  // F22 (bug audit 2026-12-22): a picker error (camera permission denied)
  // was unhandled and the tap seemed to do nothing.
  testWidgets('a camera that is refused says what can be done', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'camera_access_denied');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(_host(_FakeRepo(
        const IntakeUploads(editable: true, documents: <IntakeUploadDto>[]))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Camera'));
    await tester.pumpAndSettle();
    expect(
        find.text(
            "Camera access is off. Allow it in the phone's settings, or choose a photo from your gallery."),
        findsOneWidget);
  });

  // Bug audit backend 3 (2026-12-23): every picked file went in one request,
  // over the server's limit for a few photos. They go in requests that fit.
  test('files are grouped into requests that fit the limit', () {
    const mib = 1024 * 1024;
    // 3 MiB raw is 4 MiB of base64: two fit 8 MiB, a third does not.
    expect(intakeBatchLength([3 * mib, 3 * mib, 3 * mib]), 2);
    expect(intakeBatchLength([3 * mib]), 1);
    // One file over the limit still goes alone.
    expect(intakeBatchLength([20 * mib, 1]), 1);
    expect(intakeBatchLength([10, 10, 10]), 3);
    expect(intakeBatchLength(const <int>[]), 0);
  });

  // Product owner (2026-12-28): uploads follow the speed of the phone's own
  // connection.
  test('a slow connection gets small requests, a fast one large ones', () {
    const sent = 800 * 1024;
    expect(nextIntakeLimit(sent, const Duration(seconds: 40)), 700 * 1024);
    expect(nextIntakeLimit(sent, const Duration(seconds: 7)), 4000 * 1024);
    expect(nextIntakeLimit(sent, const Duration(milliseconds: 100)),
        kIntakeRequestBytes);
    expect(nextIntakeLimit(sent, Duration.zero), kIntakeRequestBytes);
    expect(nextIntakeLimit(1, const Duration(minutes: 5)), 1);
    // One PDF of the largest size still fits a request.
    expect((kIntakePdfBytes + 2) ~/ 3 * 4, lessThan(10 * 1024 * 1024));
  });

  testWidgets('large photos go in several requests; a retry sends the rest',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('intake_batches');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final paths = [
      for (var i = 0; i < 3; i++)
        (File('${dir.path}/page$i.jpg')
              ..writeAsBytesSync([
                0xFF,
                0xD8,
                0xFF,
                ...List<int>.filled(3 * 1024 * 1024 - 3, i)
              ]))
            .path,
    ];
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pickMultiImage') return paths;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final repo = _FakeRepo(
        const IntakeUploads(editable: true, documents: <IntakeUploadDto>[]))
      ..failOnBatch = 1;
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();

    final send = find.text('Attach & Continue →');
    await _tapUntil(
        tester,
        find.text('Upload Prescription or Test Images (1 to 20)'),
        find.text('Photo 1 of 3'));
    // Each photo is shown before it is added (product owner, 2026-12-23).
    for (var i = 1; i <= 3; i++) {
      expect(find.text('Photo $i of 3'), findsOneWidget);
      await _tapUntil(
          tester, _usePhoto, i < 3 ? find.text('Photo ${i + 1} of 3') : send);
    }
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    // The first goes alone, to see how fast the connection is. It arrived;
    // the second request failed.
    expect(repo.sentBatches, [1]);
    expect(find.text('Upload failed.'), findsOneWidget);

    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(repo.sentBatches, [1, 2]);
    expect(find.text('Records attached successfully.'), findsOneWidget);
  });

  testWidgets('files whose answer was lost are shown as sent, not sent twice',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('intake_lost');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final path = (File('${dir.path}/page.jpg')
          ..writeAsBytesSync([0xFF, 0xD8, 0xFF, ...List<int>.filled(1024, 1)]))
        .path;
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel,
        (call) async => call.method == 'pickMultiImage' ? [path] : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final repo = _FakeRepo(_twoPages)..loseAnswer = true;
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();
    final send = find.text('Attach & Continue →');
    await _tapUntil(tester,
        find.text('Upload Prescription or Test Images (1 to 20)'), _usePhoto);
    await _tapUntil(tester, _usePhoto, send);
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(repo.sentBatches, [1]);
    expect(find.text('Records attached successfully.'), findsOneWidget);
    expect(find.text('No answer.'), findsNothing);
  });

  // F7 (bug audit 2026-12-22): files could still be added while an upload
  // was running, so what was uploaded could differ from what was listed.
  testWidgets('no file can be added while an upload runs', (tester) async {
    final dir = Directory.systemTemp.createTempSync('intake_lock');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final path = (File('${dir.path}/page.jpg')
          ..writeAsBytesSync([0xFF, 0xD8, 0xFF, ...List<int>.filled(1024, 1)]))
        .path;
    var picks = 0;
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'pickMultiImage') return null;
      picks++;
      return [path];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final repo = _FakeRepo(
        const IntakeUploads(editable: true, documents: <IntakeUploadDto>[]))
      ..hold = Completer<void>();
    await tester.pumpWidget(_host(repo));
    await tester.pumpAndSettle();
    final gallery = find.text('Upload Prescription or Test Images (1 to 20)');
    final send = find.text('Attach & Continue →');
    await _tapUntil(tester, gallery, _usePhoto);
    await _tapUntil(tester, _usePhoto, send);
    expect(picks, 1);

    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pump();
    expect(find.text('Sending file 1 of 1. Please keep this open.'),
        findsOneWidget);
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        .5);
    // Uploading: the gallery tile does nothing.
    await tester.ensureVisible(gallery);
    await tester.pump();
    await tester.tap(gallery, warnIfMissed: false);
    await tester.pump();
    expect(picks, 1);

    repo.hold!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Records attached successfully.'), findsOneWidget);
  });
}
