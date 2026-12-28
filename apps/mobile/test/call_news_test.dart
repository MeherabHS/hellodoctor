// During a call the chat button counts what is new behind it: the patient's
// messages and the files they attached (product owner, 2026-12-28). The files
// open from that same panel. The pages and the repository are the real ones.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/device/picture_memory.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/notifications/unread_chats.dart';
import 'package:hellodoctor_mobile/core/video/call_in_progress.dart';
import 'package:hellodoctor_mobile/core/video/call_service.dart';
import 'package:hellodoctor_mobile/core/widgets/unread_badge.dart';
import 'package:hellodoctor_mobile/dev/preview_agora_engine.dart';
import 'package:hellodoctor_mobile/features/doctor/agora_page.dart';
import 'package:hellodoctor_mobile/features/doctor/call_again.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';

import 'fake_server.dart';

class _Kept implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

void main() {
  late FakeServer server;
  late DoctorRepository repo;
  late List<Map<String, dynamic>> files;

  Map<String, dynamic> file(String id, {String status = 'CLEAN'}) =>
      {'id': id, 'mime_type': 'image/jpeg', 'security_status': status};
  Map<String, dynamic> join() {
    final now = DateTime.now().toUtc();
    return {
      'eligible': true,
      'reason': 'OK',
      'join_open_at': now.toIso8601String(),
      'join_close_at': now.add(const Duration(hours: 1)).toIso8601String(),
      'server_time': now.toIso8601String(),
    };
  }

  setUp(() {
    server = FakeServer(tokens: {'access_token': 't'});
    repo = DoctorRepository(server.api);
    files = [];
    server.answers.addAll({
      '/consultations/a1/join-eligibility': (_) => join(),
      '/consultations/a1/rtc-token': {
        'app_id': 'a',
        'channel_name': 'c',
        'token': 't',
        'uid': 1,
        'expires_in': 3600,
      },
      '/consultations/a1/telemetry/events': <String, dynamic>{},
      '/doctor/consultations/a1/summary': (_) => {'documents': files},
      '/appointments/a1/conversation': {
        'id': 'c1',
        'appointment_id': 'a1',
        'patient_id': 'p1',
        'is_locked': false,
        'expires_at': '2099-01-01T00:00:00Z',
      },
      '/chat/c1/messages': <Map<String, dynamic>>[],
      '/appointments/a1/trace-ack': <String, dynamic>{},
    });
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> call(WidgetTester tester, {AgoraPage? page}) async {
    final cubit = DoctorCubit(repo);
    addTearDown(cubit.close);
    await tester.pumpWidget(BlocProvider.value(
        value: cubit,
        child: MaterialApp(
            key: UniqueKey(),
            home: page ??
                AgoraPage(
                    appointmentId: 'a1',
                    engine: PreviewAgoraEngine(),
                    requestPermissions: () async => true))));
    await settle(tester);
  }

  /// Closes the call page, and lets its last report go out.
  Future<void> hangUp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 2));
  }

  final button = find.byKey(const ValueKey('call-open-chat'));
  int number(WidgetTester tester) => tester
      .widget<UnreadBadge>(
          find.descendant(of: button, matching: find.byType(UnreadBadge)))
      .count;

  testWidgets('files attached in the waiting room are counted, shown and seen',
      (tester) async {
    files = [file('f1'), file('bad', status: 'INFECTED')];
    await call(tester);
    expect(number(tester), 1, reason: 'an unsafe file is left out');

    files = [file('f1'), file('f2')];
    await tester.pump(const Duration(seconds: 15));
    await settle(tester);
    expect(number(tester), 2);

    await tester.tap(button);
    await settle(tester);
    expect(find.text('Patient’s files (2)'), findsOneWidget);
    expect(find.text('File 1 • New'), findsOneWidget);
    expect(find.byType(DocumentButton), findsNWidgets(2));
    // One more while the panel is open appears there at once.
    files = [file('f1'), file('f2'), file('f3')];
    await tester.pump(const Duration(seconds: 15));
    await settle(tester);
    expect(find.text('Patient’s files (3)'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await settle(tester);
    await settle(tester);
    expect(number(tester), 0);
    // Joining the call again does not announce them a second time.
    await call(tester);
    expect(number(tester), 0);
    await hangUp(tester);
  });

  testWidgets('unread messages and new files add up; no files, no strip',
      (tester) async {
    final unread = UnreadChats([
      () async => {'c1': (count: 2, appointment: 'a1')}
    ])
      ..start();
    addTearDown(unread.dispose);
    files = [file('f1')];
    await call(tester);
    expect(number(tester), 3);
    expect(find.byTooltip('Chat, 3 new'), findsOneWidget);
    files = [];
    await tester.pump(const Duration(seconds: 15));
    await settle(tester);
    expect(number(tester), 2);
    await tester.tap(button);
    await settle(tester);
    expect(find.byKey(const ValueKey('call-files')), findsNothing);
    await hangUp(tester);
  });

  testWidgets('closing the page tells the server that the doctor left',
      (tester) async {
    await call(tester);
    await tester.pump(const Duration(seconds: 2));
    await hangUp(tester);
    final reports = [
      for (final (i, asked) in server.asked.indexed)
        if (asked == 'POST /consultations/a1/telemetry/events')
          for (final event in (server.bodies[i] as Map)['events'] as List)
            '${(event as Map)['event_type']}'
    ];
    expect(reports.first, 'DOCTOR_JOINED');
    expect(reports.last, 'DOCTOR_DISCONNECTED');
  });

  testWidgets('an open call says once a minute that it is still there',
      (tester) async {
    int said() => [
          for (final (i, asked) in server.asked.indexed)
            if (asked == 'POST /consultations/a1/telemetry/events' &&
                ((server.bodies[i] as Map)['events'] as List).isEmpty)
              i
        ].length;
    await call(tester);
    expect(said(), 0);
    await tester.pump(const Duration(minutes: 1));
    expect(said(), 1);
    // Losing one is no error for the doctor.
    server.answers['/consultations/a1/telemetry/events'] = 500;
    await tester.pump(const Duration(minutes: 1));
    await settle(tester);
    expect(tester.takeException(), isNull);
    server.answers['/consultations/a1/telemetry/events'] = <String, dynamic>{};
    await tester.pump(const Duration(minutes: 1));
    expect(said(), 3);
    await hangUp(tester);
    expect(said(), 3, reason: 'a closed page says nothing');
  });

  testWidgets('a failed answer keeps the files that are shown', (tester) async {
    files = [file('f1')];
    await call(tester);
    server.answers['/doctor/consultations/a1/summary'] = 500;
    await tester.pump(const Duration(seconds: 15));
    await settle(tester);
    expect(number(tester), 1);
    await hangUp(tester);
  });

  testWidgets('the panel fits a small phone, also while typing',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    files = [file('f1'), file('f2'), file('f3')];
    await call(tester);
    await tester.tap(button);
    await settle(tester);
    expect(find.byKey(const ValueKey('call-files')), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('call-files')), findsNothing);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    tester.view.viewInsets = FakeViewPadding.zero;
    await settle(tester);
    expect(find.byKey(const ValueKey('call-files')), findsOneWidget);
    await hangUp(tester);
  });

  testWidgets('pictures get less memory during a call, and it is given back',
      (tester) async {
    final pictures = PaintingBinding.instance.imageCache;
    PictureMemory.limit(weak: false); // as at the app's start
    final before = pictures.maximumSizeBytes;
    await call(tester);
    expect(pictures.maximumSizeBytes, 32 * 1024 * 1024);
    await hangUp(tester);
    expect(pictures.maximumSizeBytes, before);
  });

  testWidgets('coming back to the app shows a new file at once',
      (tester) async {
    files = [file('f1')];
    await call(tester);
    final before = number(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    files = [file('f1'), file('f2')];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(number(tester), before + 1);
    await hangUp(tester);
  });

  testWidgets('Android is told while a call is up, and not a moment longer',
      (tester) async {
    final asked = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CallService.channel, (c) async {
      asked.add(c.method);
      if (c.method == 'start') {
        expect(c.arguments, {
          'title': 'Call in progress',
          'text': 'Tap to return to your call',
        });
      }
      return null;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(CallService.channel, null));
    await call(tester);
    expect(asked, ['start']);
    // Back from another app: asked again, in case Android refused before.
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
      await tester.pump();
    }
    expect(asked, ['start', 'start']);
    await hangUp(tester);
    expect(asked, ['start', 'start', 'stop']);

    // A call that never connects announces nothing.
    asked.clear();
    await call(tester,
        page: AgoraPage(
            appointmentId: 'a1',
            engine: PreviewAgoraEngine(),
            requestPermissions: () async => false));
    await hangUp(tester);
    expect(asked, isEmpty);
  });

  group('Android closed the app during the call', () {
    late _Kept kept;
    setUp(() => CallInProgress.store = kept = _Kept());

    Future<void> reopen(WidgetTester tester) async {
      final cubit = DoctorCubit(repo);
      addTearDown(cubit.close);
      await tester.pumpWidget(BlocProvider.value(
          value: cubit,
          child: MaterialApp(
              key: UniqueKey(),
              home: Builder(
                  builder: (c) => TextButton(
                      onPressed: () => offerCallAgain(c),
                      child: const Text('opened'))))));
      await tester.tap(find.text('opened'));
      await settle(tester);
    }

    testWidgets('a call is remembered until the doctor leaves it',
        (tester) async {
      await call(tester);
      expect(kept.values.values.single, endsWith(' a1'));
      await hangUp(tester);
      expect(kept.values, isEmpty);
    });

    testWidgets('the next opening leads back to the call', (tester) async {
      await CallInProgress.began('a1');
      await reopen(tester);
      expect(find.text('Your call is still open'), findsOneWidget);
      await tester.tap(find.text('Return to call'));
      await settle(tester);
      final page = tester.widget<AgoraPage>(find.byType(AgoraPage));
      expect(page.appointmentId, 'a1');
      expect(page.closeOutOnExit, isTrue);
      await hangUp(tester);
    });

    testWidgets('"Not now" is asked once', (tester) async {
      await CallInProgress.began('a1');
      await reopen(tester);
      await tester.tap(find.text('Not now'));
      await settle(tester);
      expect(find.byType(AgoraPage), findsNothing);
      expect(kept.values, isEmpty);
    });

    testWidgets('never offered once the server closed the room, or late',
        (tester) async {
      server.answers['/consultations/a1/join-eligibility'] =
          (_) => {...join(), 'eligible': false, 'reason': 'INVALID_STATE'};
      await CallInProgress.began('a1');
      await reopen(tester);
      expect(find.text('Your call is still open'), findsNothing);
      expect(kept.values, isEmpty);

      server.answers['/consultations/a1/join-eligibility'] = (_) => join();
      final old = DateTime.now().subtract(const Duration(hours: 3));
      kept.values['call_in_progress'] = '${old.millisecondsSinceEpoch} a1';
      await reopen(tester);
      expect(find.text('Your call is still open'), findsNothing);
      expect(kept.values, isEmpty);
    });
  });

  testWidgets('a peer call never asks for clinical files', (tester) async {
    final unread = UnreadChats([
      () async => {'pc': (count: 1, appointment: null)}
    ])
      ..start();
    addTearDown(unread.dispose);
    await call(tester,
        page: AgoraPage(
            appointmentId: 'a1',
            engine: PreviewAgoraEngine(),
            requestPermissions: () async => true,
            loadJoin: () => repo.joinEligibility('a1'),
            loadToken: () => repo.rtcToken('a1'),
            peerChatId: 'pc',
            loadChat: () async => const Text('chat')));
    await tester.pump(const Duration(seconds: 15));
    await settle(tester);
    expect(
        server.asked, isNot(contains('GET /doctor/consultations/a1/summary')));
    expect(number(tester), 1);
    await hangUp(tester);
  });

  testWidgets('the buttons keep clear of the phone\'s own bars',
      (tester) async {
    tester.view.physicalSize = const Size(384, 832);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 32, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 48);
    addTearDown(tester.view.reset);
    await call(tester);
    for (final icon in [Icons.mic, Icons.call_end]) {
      expect(tester.getRect(find.byIcon(icon)).bottom,
          lessThanOrEqualTo(832 - 48));
    }
    expect(tester.getRect(find.text('Video Consultation')).top,
        greaterThanOrEqualTo(32));
    await hangUp(tester);
  });
}
