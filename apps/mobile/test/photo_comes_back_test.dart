// On a phone with little memory Android may close the app while its camera is
// open. The photo is there again when the same chat is opened, checked
// and sent like any other.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/media/camera_return.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_chats.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';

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
    await tester.pumpWidget(BlocProvider(
        create: (_) => DoctorCubit(DoctorRepository(server.api)),
        child: MaterialApp(key: UniqueKey(), home: page)));
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 2));
  }

  Widget doctorChat(String id) => ChatThreadPage(
          chat: ChatDto.fromJson({
        'id': id,
        'appointment_id': 'a1',
        'patient_id': 'p1',
        'is_locked': false,
        'expires_at': '2099-01-01T00:00:00Z',
      }));

  // Inside each test, so that it shares the test's clock.
  void start() => server = FakeServer(tokens: {'access_token': 't'})
    ..answers.addAll({
      for (final id in ['c1', 'c2']) ...{
        'GET /chat/$id/messages': <Map<String, dynamic>>[],
        'GET /peer-chats/$id/messages': <Map<String, dynamic>>[],
        'POST /peer-chats/$id/read': <String, dynamic>{},
      },
      '/appointments/a1/trace-ack': <String, dynamic>{},
    });

  testWidgets('in the doctor chat it was taken for', (tester) async {
    start();
    final photo = await _taken(server, 'chat:c1');
    await open(tester, doctorChat('c2'));
    expect(_use, findsNothing, reason: 'another patient');
    await open(tester, doctorChat('c1'));
    await _until(tester, () => _use.evaluate().isNotEmpty);
    expect(photo.existsSync(), isFalse, reason: 'no copy stays on the phone');
    await tester.tap(_use);
    await _until(
        tester, () => server.asked.contains('POST /chat/c1/attachments'));
    // Only once.
    await open(tester, doctorChat('c1'));
    expect(_use, findsNothing);
    await leave(tester);
  });

  testWidgets('in the peer chat it was taken for', (tester) async {
    start();
    Widget chat(String id) => PeerChatPage(
        repo: PeerRepository(server.api),
        chatId: id,
        requestId: 'r1',
        name: 'Amina M.',
        status: 'ACCEPTED');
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
}
