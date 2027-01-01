// On a phone with little memory Android may close the app while its camera is
// open. The photo is there again when the same page is opened, checked
// and sent like any other.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:hellodoctor_mobile_patient/core/media/camera_return.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/pre_consult_intake_modal.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/patient_chat_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_pages.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'fake_server.dart';

/// A photo waits in the picker, taken for [place]; answers with its file.
Future<File> _taken(FakeServer server, String place) async {
  final folder = Directory.systemTemp.createTempSync('photo_comes_back');
  addTearDown(() => folder.deleteSync(recursive: true));
  final photo = File('${folder.path}/page.jpg')
    ..writeAsBytesSync([0xFF, 0xD8, 0xFF]);
  const picker = MethodChannel('plugins.flutter.io/image_picker');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
      picker,
      (call) async => call.method == 'retrieve'
          ? {
              'type': 'image',
              'path': photo.path,
              'pathList': [photo.path]
            }
          : null);
  addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
  await CameraReturn(server.api, waiting: () async => []).opening(place);
  return photo;
}

/// Files are read outside the test's own clock, and slowly on a busy computer.
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 400 && !done(); i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue);
}

final _use = find.byKey(const ValueKey('photo-review-use'));

void main() {
  late FakeServer server;

  Future<void> open(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: page)));
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 2));
  }

  // Inside each test, so that it shares the test's clock.
  void start() => server = FakeServer(tokens: {'access_token': 't'})
    ..answers.addAll({
      for (final id in ['c1', 'c2']) ...{
        'GET /chat/$id/messages': <Map<String, dynamic>>[],
        'GET /peer-chats/$id/messages': <Map<String, dynamic>>[],
        'POST /peer-chats/$id/read': <String, dynamic>{},
      },
      for (final id in ['a1', 'a2'])
        'GET /appointments/$id/prescriptions': {
          'editable': true,
          'documents': []
        },
    });

  // Edge cases 2027-01-01, EC-24: after two refusals Android no longer asks.
  testWidgets('a refused camera says what can be done', (tester) async {
    start();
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
    await expectLater(
        CameraReturn(server.api).pick('chat:c1', ImageSource.camera),
        throwsA(isA<ApiException>()
            .having((e) => e.code, 'code', cameraOff)
            .having((e) => e.userMessage, 'text',
                startsWith('Camera access is off.'))));
    // Nothing waits for that chat.
    expect(await CameraReturn(server.api).collect('chat:c1'), isEmpty);
  });

  testWidgets('in the consultation chat it was taken for', (tester) async {
    start();
    Widget chat(String id) => PatientChatPage(
        conversation: ChatConversationDto(
            id: id,
            appointmentId: 'a1',
            expiresAt: DateTime.now().toUtc().add(const Duration(hours: 20)),
            isLocked: false),
        doctorDisplayName: 'Dr. Sample',
        repo: ChatRepository(server.api),
        myUserId: 'me');
    final photo = await _taken(server, 'chat:c1');
    await open(tester, chat('c2'));
    expect(_use, findsNothing);
    await open(tester, chat('c1'));
    await _until(tester, () => _use.evaluate().isNotEmpty);
    expect(photo.existsSync(), isFalse, reason: 'no copy stays on the phone');
    await tester.tap(_use);
    await _until(
        tester, () => server.asked.contains('POST /chat/c1/attachments'));
    // Only once.
    await open(tester, chat('c1'));
    expect(_use, findsNothing);
    await leave(tester);
  });

  testWidgets('in the peer chat it was taken for', (tester) async {
    start();
    Widget chat(String id) => PatientPeerChatPage(
        repo: PatientPeerRepository(server.api),
        bookingRepo: BookingRepository(server.api),
        chatId: id,
        requestId: 'r1',
        peerName: 'Neema K.',
        requestStatus: 'ACCEPTED',
        myUserId: 'me');
    await _taken(server, 'peer-chat:c1');
    await open(tester, chat('c2'));
    expect(_use, findsNothing);
    await open(tester, chat('c1'));
    await _until(tester, () => _use.evaluate().isNotEmpty);
    await tester.tap(_use);
    await _until(
        tester, () => server.asked.contains('POST /peer-chats/c1/attachments'));
    await leave(tester);
  });

  testWidgets('among the health records it was taken for', (tester) async {
    start();
    Widget records(String id) => PreConsultIntakeModal(
        doctorName: 'Dr. Sample',
        appointmentId: id,
        repo: BookingRepository(server.api));
    await _taken(server, 'intake:a1');
    await open(tester, records('a2'));
    expect(_use, findsNothing);
    await open(tester, records('a1'));
    await _until(tester, () => _use.evaluate().isNotEmpty);
    await tester.tap(_use);
    await _until(
        tester, () => find.textContaining('page.jpg').evaluate().isNotEmpty);
    await leave(tester);
  });
}
