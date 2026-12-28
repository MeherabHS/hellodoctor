// What the app does when an answer gets lost on a weak network: nothing is
// done twice, nothing typed is lost, and nobody is signed out for it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/media/camera_return.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/network/retry_key.dart';
import 'package:hellodoctor_mobile/core/time/server_clock.dart';
import 'package:hellodoctor_mobile/core/video/call_reports.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/peer/peer_chats.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_requests.dart';
import 'package:hellodoctor_mobile/features/peer/peer_ui.dart';
import 'package:image_picker/image_picker.dart';

import 'fake_server.dart';

String _token(String user) {
  String part(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${part({'alg': 'EdDSA'})}.${part({
        'role': 'PEER',
        'user_id': user
      })}.sig';
}

Map<String, dynamic> _message(String id, String text) => {
      'id': id,
      'sender_id': 'me',
      'content': text,
      'sent_at': DateTime.utc(2026, 12, 1, 8).toIso8601String(),
    };

void main() {
  test('the same content keeps its key for two minutes', () {
    final key = RetryKey();
    final at = DateTime(2026, 12, 28, 10);
    final first = key.of('Yes', now: at);
    expect(key.of('Yes', now: at.add(const Duration(seconds: 119))), first);
    expect(key.of('No', now: at), isNot(first));
    final again = key.of('Yes', now: at);
    expect(again, isNot(first));
    // Minutes later a second "Yes" is meant.
    expect(
        key.of('Yes', now: at.add(const Duration(minutes: 2))), isNot(again));
    // A phone clock that was put back does not keep a key for ever.
    expect(
        key.of('Yes', now: at.subtract(const Duration(days: 1))), isNot(again));
    final sent = key.of('Yes', now: at);
    key.answered();
    expect(key.of('Yes', now: at), isNot(sent));
  });

  testWidgets('call reports arrive in order, also after a gap', (tester) async {
    final reports = CallReports();
    final arrived = <String>[], lost = <Object>[];
    var down = 2;
    Future<void> report(String name, {Object? always}) =>
        reports.send(() async {
          if (always != null) throw always;
          if (down-- > 0) throw const ApiException(null, 'offline');
          arrived.add(name);
        }, (error, _) => lost.add(error));

    report('joined');
    report('left');
    await tester.pump(const Duration(seconds: 1));
    expect(arrived, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 5));
    expect(arrived, ['joined', 'left']);

    // Refused for good: given up at once, and the next one still goes.
    report('refused', always: const ApiException(404, 'gone'));
    report('joined again');
    await tester.pump();
    expect(lost, hasLength(1));
    expect(arrived.last, 'joined again');

    // Not for ever either.
    report('away', always: const ApiException(503, 'down'));
    await tester.pump(const Duration(seconds: 60));
    for (final wait in [2, 5, 15, 30]) {
      await tester.pump(Duration(seconds: wait));
    }
    expect(lost, hasLength(2));
  });

  group('A photo that outlived the app', () {
    late Directory folder;
    late XFile photo;
    var now = DateTime(2026, 12, 28, 10);
    var waiting = <XFile>[];
    CameraReturn camera(FakeServer server) =>
        CameraReturn(server.api, waiting: () async => waiting, now: () => now);

    setUp(() {
      now = DateTime(2026, 12, 28, 10);
      folder = Directory.systemTemp.createTempSync('camera_return');
      photo =
          XFile((File('${folder.path}/rx.jpg')..writeAsBytesSync([1])).path);
      waiting = [];
    });
    tearDown(() => folder.deleteSync(recursive: true));

    test('goes to the consultation it was taken for, once', () async {
      final server = FakeServer();
      await camera(server).opening('a1');
      waiting = [photo];
      expect(await camera(server).collect('a2'), isEmpty);
      expect(await camera(server).collect('a1'), [photo]);
      expect(await camera(server).collect('a1'), isEmpty);
    });

    test('is not used half an hour later or after a sign-out', () async {
      final server = FakeServer();
      await camera(server).opening('a1');
      waiting = [photo];
      now = now.add(const Duration(minutes: 31));
      expect(await camera(server).collect('a1'), isEmpty);

      await camera(server).opening('a1');
      await server.store.clear();
      waiting = [photo];
      expect(await camera(server).collect('a1'), isEmpty);
    });

    test('an old one is deleted before the camera opens again', () async {
      final server = FakeServer();
      waiting = [photo];
      await camera(server).opening('a1');
      expect(File(photo.path).existsSync(), isFalse);
      // Taken and used while the app stayed open.
      await camera(server).closed();
      expect(await camera(server).collect('a1'), isEmpty);
    });
  });

  group('Starting the app with a stored session', () {
    Future<AuthState> start(Object? answer) async {
      final server = FakeServer(tokens: {
        'access_token': _token('me'),
        'refresh_token': 'refresh-1',
      })
        ..answers['/auth/refresh'] = answer;
      final auth = AuthCubit(server.api);
      addTearDown(auth.close);
      await auth.restore();
      final kept = await server.store.read('refresh_token') != null;
      expect(kept, auth.state is SignedIn);
      return auth.state;
    }

    for (final status in [500, 502, 503, 429, 408]) {
      test('an answer $status keeps it', () async {
        expect(await start(status), isA<SignedIn>());
      });
    }
    test('a page of the Wi-Fi network keeps it', () async {
      expect(await start('<html>Welcome</html>'), isA<SignedIn>());
    });
    test('a refusal ends it', () async {
      expect(await start(401), isA<SignedOut>());
    });
  });

  testWidgets('what is typed while a peer message is sent stays',
      (tester) async {
    final server = FakeServer(tokens: {'access_token': _token('me')})
      ..answers.addAll({
        'GET /peer-chats/c1/messages': [_message('m1', 'Habari')],
        'POST /peer-chats/c1/messages': _message('m2', 'One'),
        'POST /peer-chats/c1/read': const {},
      });
    await tester.pumpWidget(MaterialApp(
        home: PeerChatPage(
            repo: PeerRepository(server.api),
            chatId: 'c1',
            requestId: 'r1',
            name: 'Amina M.',
            status: 'ACCEPTED')));
    await tester.pumpAndSettle();
    expect(find.text('Habari'), findsOneWidget);
    final box = find.byKey(const ValueKey('peer-message-input'));
    server.slow();
    await tester.enterText(box, 'One');
    await tester.tap(find.byKey(const ValueKey('peer-send')));
    await tester.pump();
    await tester.enterText(box, 'One, two');
    server.go();
    await tester.pumpAndSettle();
    expect(find.text('One'), findsOneWidget);
    expect(find.text('One, two'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a peer chat asks less often while the server is away',
      (tester) async {
    final server = FakeServer(tokens: {'access_token': _token('me')})
      ..answers.addAll({
        'GET /peer-chats/c1/messages': [_message('m1', 'Habari')],
        'POST /peer-chats/c1/read': const {},
      });
    await tester.pumpWidget(MaterialApp(
        home: PeerChatPage(
            repo: PeerRepository(server.api),
            chatId: 'c1',
            requestId: 'r1',
            name: 'Amina M.',
            status: 'ACCEPTED')));
    await tester.pumpAndSettle();
    Future<int> asksIn(Duration time) async {
      final before = server.asked.length;
      for (var t = 0; t < time.inSeconds; t++) {
        await tester.pump(const Duration(seconds: 1));
      }
      return server.asked
          .sublist(before)
          .where((a) => a.startsWith('GET'))
          .length;
    }

    final usual = await asksIn(const Duration(minutes: 3));
    server.lost = true;
    final away = await asksIn(const Duration(minutes: 3));
    expect(usual, greaterThanOrEqualTo(12));
    expect(away, lessThan(usual ~/ 2));
    expect(find.text('Habari'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
  });

  testWidgets('an accepted request is not reported as failed', (tester) async {
    tester.view.physicalSize = const Size(400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final soon = DateTime.now().toUtc().add(const Duration(hours: 2));
    Map<String, dynamic> request(String status) => {
          'id': 'r1',
          'patient_display_name': 'Amina M.',
          'start_time': soon.toIso8601String(),
          'end_time': soon.add(const Duration(minutes: 10)).toIso8601String(),
          'support_type': 'CHAT',
          'topic': 'Staying on track',
          'status': status,
        };
    final server = FakeServer(tokens: {'access_token': _token('me')});
    var status = 'PENDING';
    server.answers.addAll({
      '/peer/requests': (Map<String, dynamic> _) => [request(status)],
      // The first try worked and its answer was lost: this one is refused.
      'POST /peer/requests/r1/accept': 409,
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: PeerRequestsTab(
                repo: PeerRepository(server.api), onSetAvailability: () {}))));
    await tester.pumpAndSettle();
    status = 'ACCEPTED';
    await tester.tap(find.text('Accept Request'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Request accepted. The chat is open.'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Accept Request'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  test('peer times are Kenyan and follow the server\'s clock', () {
    // 22:30 UTC is already the next day in Kenya, whatever the phone's zone.
    final late = DateTime.utc(2026, 12, 28, 22, 30);
    expect(peerTime(late), peerTime(late.toLocal()));
    expect(peerSameDay(late, DateTime.utc(2026, 12, 29, 9)), isTrue);
    expect(peerSameDay(late, DateTime.utc(2026, 12, 28, 9)), isFalse);
    addTearDown(() => ServerClock.set(Duration.zero));
    // This phone is one hour behind.
    ServerClock.set(const Duration(hours: 1));
    final real = DateTime.now().toUtc().add(const Duration(hours: 1));
    expect(peerAgo(real.subtract(const Duration(minutes: 5))), contains('5'));
  });
}
