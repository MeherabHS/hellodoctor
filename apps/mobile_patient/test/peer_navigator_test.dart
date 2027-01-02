import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/kenya_time.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/screen_refresh.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/module_screens.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_pages.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:intl/intl.dart' show DateFormat;

import 'hold.dart';

class _Tokens implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

ApiClient _api() => ApiClient(
    dio: Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1/api/v1')),
    tokenStore: _Tokens());

/// 10:00 EAT tomorrow in Kenya (the screens group days in Kenya time).
final _tomorrow10 = () {
  final k = kenyaTime(DateTime.now());
  return DateTime.utc(k.year, k.month, k.day + 1, 7).toLocal();
}();

const _peer =
    PeerNavigatorDto(id: 'p1', fullName: 'Neema K.', county: 'Nairobi');

PatientPeerRequestDto _req(String id, String status,
        {String? chat, DateTime? start}) =>
    PatientPeerRequestDto(
        id: id,
        peerId: 'p1',
        peerName: 'Neema K.',
        start: start ?? _tomorrow10,
        end: (start ?? _tomorrow10).add(const Duration(minutes: 10)),
        supportType: 'CHAT',
        topic: 'Staying on track',
        status: status,
        conversationId: chat);

class _Repo extends PatientPeerRepository {
  _Repo({this.peerList = const [_peer], this.requests = const [], this.slots})
      : super(_api());
  final List<PeerOpenSlotDto>? slots;
  Object? slotsError, requestError;
  final List<PeerNavigatorDto> peerList;
  List<PatientPeerRequestDto> requests;
  final created = <Map<String, String>>[];
  final cancelled = <String>[];
  final sent = <String>[];

  @override
  Future<(List<PeerNavigatorDto>, int)> peerPart(
      String search, int limit, int offset) async {
    parts.add((search, limit, offset));
    homeCounty = myCounty;
    final found = [
      for (final p in peerList)
        if (p.fullName.toLowerCase().contains(search.toLowerCase())) p
    ];
    return (found.skip(offset).take(limit).toList(), found.length);
  }

  final parts = <(String, int, int)>[];
  String? myCounty;

  @override
  Future<List<PeerOpenSlotDto>> openSlots(String peerId) async {
    if (slotsError != null) throw slotsError!;
    return slots?.toList() ??
        [
          PeerOpenSlotDto(
              id: 's1',
              start: _tomorrow10,
              end: _tomorrow10.add(const Duration(minutes: 10))),
          PeerOpenSlotDto(
              id: 's2',
              start: _tomorrow10.add(const Duration(hours: 1)),
              end: _tomorrow10.add(const Duration(hours: 1, minutes: 10))),
        ];
  }

  @override
  Future<PatientPeerRequestDto> request(
      {required String slotId,
      required String supportType,
      required String topic}) async {
    created.add({'slot': slotId, 'type': supportType, 'topic': topic});
    if (requestError != null) throw requestError!;
    return _req('r-new', 'PENDING');
  }

  @override
  Future<List<PatientPeerRequestDto>> myRequests() async => requests;
  @override
  Future<PatientPeerRequestDto> cancel(String requestId) async {
    cancelled.add(requestId);
    requests = [];
    return _req(requestId, 'CANCELLED');
  }

  @override
  Future<List<PeerChatMessageDto>> messages(String chatId) async => [
        PeerChatMessageDto(
            id: 'm1',
            senderId: 'peer-user',
            content: 'Hi Amina, I am glad you reached out.',
            sentAt: DateTime.now(),
            hasImage: false),
        PeerChatMessageDto(
            id: 'm2',
            senderId: 'me',
            content: 'Thank you!',
            sentAt: DateTime.now(),
            hasImage: false,
            isRead: true),
      ];
  @override
  Future<PeerChatMessageDto> send(String chatId, String content) async {
    sent.add(content);
    return PeerChatMessageDto(
        id: 'm3',
        senderId: 'me',
        content: content,
        sentAt: DateTime.now(),
        hasImage: false);
  }

  final images = <(String, int)>[];
  @override
  Future<PeerChatMessageDto> sendImage(
      String chatId, Uint8List bytes, String mime, String key) async {
    images.add((mime, bytes.length));
    return PeerChatMessageDto(
        id: 'm4',
        senderId: 'me',
        content: '',
        sentAt: DateTime.now(),
        hasImage: true);
  }

  @override
  Future<void> markRead(String chatId) async {}
}

const _nav = PatientShellNav(
    openServices: _noop, openMessages: _noop, openProfile: _noop, select: _sel);
void _noop() {}
void _sel(int _) {}

Widget _host(Widget child, {String language = 'en'}) => MaterialApp(
    locale: Locale(language),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: child);

void _tall(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 3200);
  tester.view.devicePixelRatio = 2.6;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('booking needs a time and a topic, then sends the request',
      (tester) async {
    _tall(tester);
    final repo = _Repo();
    await tester.pumpWidget(_host(BookPeerSupportPage(
        repo: repo,
        bookingRepo: BookingRepository(_api()),
        nav: _nav,
        peer: _peer)));
    await tester.pumpAndSettle();
    expect(find.text('Book Peer Support'), findsOneWidget);
    expect(find.text('Neema K.'), findsOneWidget);
    expect(find.text('Select Date'), findsOneWidget);
    expect(find.text('Available Slots'), findsOneWidget);
    expect(find.text('Times shown in EAT (UTC+3)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('peer-request-support')));
    await tester.pumpAndSettle();
    expect(find.text('Choose a time.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('slot-s1')));
    await tester.tap(find.byKey(const ValueKey('support-CALL')));
    await tester.enterText(find.byKey(const ValueKey('peer-topic')), 'hi');
    await tester.tap(find.byKey(const ValueKey('peer-request-support')));
    await tester.pumpAndSettle();
    expect(find.text('Write at least 3 characters about your topic.'),
        findsOneWidget);
    expect(repo.created, isEmpty);

    await tester.enterText(
        find.byKey(const ValueKey('peer-topic')), 'Sticking to my PrEP');
    await tester.tap(find.byKey(const ValueKey('peer-request-support')));
    await tester.pumpAndSettle();
    expect(repo.created, [
      {'slot': 's1', 'type': 'CALL', 'topic': 'Sticking to my PrEP'}
    ]);
    expect(find.text('Support Request Sent!'), findsOneWidget);
    expect(find.text('Waiting for peer acceptance'), findsOneWidget);
    expect(find.textContaining('as soon as Neema K. accepts'), findsOneWidget);
  });

  testWidgets('a request whose answer was lost is found, not sent again',
      (tester) async {
    _tall(tester);
    final repo = _Repo()
      ..requestError =
          const ApiException(null, 'timed out', clientKind: 'TIMEOUT');
    Future<void> ask() async {
      await tester.tap(find.byKey(const ValueKey('peer-request-support')));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(_host(BookPeerSupportPage(
        repo: repo,
        bookingRepo: BookingRepository(_api()),
        nav: _nav,
        peer: _peer)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('slot-s1')));
    await tester.enterText(
        find.byKey(const ValueKey('peer-topic')), 'Sticking to my PrEP');
    // It never arrived: the time stays chosen for another try.
    await ask();
    expect(find.text('Support Request Sent!'), findsNothing);
    // This time it did, and only the answer was lost.
    repo.requests = [_req('r1', 'PENDING')];
    await ask();
    expect(find.text('Support Request Sent!'), findsOneWidget);
    expect(repo.created, hasLength(2));
  });

  // Each day's times reserved the room of the bottom bar below them, which
  // left a large empty space between the days (product owner, 2026-12-24).
  testWidgets('one day of times at a time, with no empty space around them',
      (tester) async {
    _tall(tester);
    tester.view.padding = const FakeViewPadding(bottom: 260);
    final repo = _Repo(slots: [
      for (var day = 0; day < 3; day++)
        for (var i = 0; i < 6; i++)
          PeerOpenSlotDto(
              id: 'd$day-$i',
              start: _tomorrow10.add(Duration(days: day, minutes: 10 * i)),
              end: _tomorrow10.add(Duration(days: day, minutes: 10 * i + 10))),
    ]);
    await tester.pumpWidget(_host(BookPeerSupportPage(
        repo: repo,
        bookingRepo: BookingRepository(_api()),
        nav: _nav,
        peer: _peer)));
    await tester.pumpAndSettle();
    Finder day(int offset) => find.byKey(ValueKey(
        'slot-day-${DateFormat('yyyy-MM-dd').format(kenyaTime(_tomorrow10.add(Duration(days: offset))))}'));
    expect(day(0), findsOneWidget);
    expect(day(2), findsOneWidget);
    // The first day is open and its times are packed together.
    expect(find.text('10:00 AM'), findsOneWidget);
    expect(find.byKey(const ValueKey('slot-d0-5')), findsOneWidget);
    expect(find.byKey(const ValueKey('slot-d1-0')), findsNothing);
    final first = tester.getRect(find.byKey(const ValueKey('slot-d0-0')));
    final last = tester.getRect(find.byKey(const ValueKey('slot-d0-5')));
    // Two in a row with the wide test font: three rows, 8 apart.
    expect(last.bottom - first.top, 3 * first.height + 16);
    final topic = tester.getRect(find.byKey(const ValueKey('peer-topic')));
    // Only the topic heading between them (the bottom bar is 100 high).
    expect(topic.top - last.bottom, lessThan(100));

    // Another day drops the time chosen on the first one.
    await tester.tap(find.byKey(const ValueKey('slot-d0-0')));
    await tester.tap(day(1));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('slot-d0-0')), findsNothing);
    await tester.enterText(
        find.byKey(const ValueKey('peer-topic')), 'Sticking to my PrEP');
    await tester.tap(find.byKey(const ValueKey('peer-request-support')));
    await tester.pumpAndSettle();
    expect(find.text('Choose a time.'), findsOneWidget);
    expect(repo.created, isEmpty);

    await tester.tap(find.byKey(const ValueKey('slot-d1-2')));
    await tester.tap(find.byKey(const ValueKey('peer-request-support')));
    await tester.pumpAndSettle();
    expect(repo.created.single['slot'], 'd1-2');
  });

  testWidgets('a time that is gone leaves the page; a failed refresh does not',
      (tester) async {
    _tall(tester);
    final slots = [
      PeerOpenSlotDto(
          id: 's1',
          start: _tomorrow10,
          end: _tomorrow10.add(const Duration(minutes: 10))),
      PeerOpenSlotDto(
          id: 's2',
          start: _tomorrow10.add(const Duration(days: 1)),
          end: _tomorrow10.add(const Duration(days: 1, minutes: 10))),
    ];
    final repo = _Repo(slots: slots);
    await tester.pumpWidget(_host(BookPeerSupportPage(
        repo: repo,
        bookingRepo: BookingRepository(_api()),
        nav: _nav,
        peer: _peer)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('slot-s1')));

    repo.slotsError = Exception('offline');
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('slot-s1')), findsOneWidget);

    // Someone else took it: the next day opens instead.
    repo.slotsError = null;
    slots.removeAt(0);
    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('slot-s1')), findsNothing);
    expect(find.byKey(const ValueKey('slot-s2')), findsOneWidget);
  });

  testWidgets('the topic is capped at 200 characters', (tester) async {
    _tall(tester);
    await tester.pumpWidget(_host(BookPeerSupportPage(
        repo: _Repo(),
        bookingRepo: BookingRepository(_api()),
        nav: _nav,
        peer: _peer)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('peer-topic')), 'x' * 250);
    await tester.pump();
    final field =
        tester.widget<TextField>(find.byKey(const ValueKey('peer-topic')));
    expect(field.controller!.text.length, peerTopicMaxLength);
  });

  testWidgets('the list shows approved peers and an honest empty state',
      (tester) async {
    await tester.pumpWidget(_host(PeerNavigatorListPage(
        repo: _Repo(peerList: const []),
        bookingRepo: BookingRepository(_api()),
        nav: _nav)));
    await tester.pumpAndSettle();
    expect(find.text('No Peer Navigators available yet'), findsOneWidget);

    await tester.pumpWidget(_host(PeerNavigatorListPage(
        key: UniqueKey(),
        repo: _Repo(),
        bookingRepo: BookingRepository(_api()),
        nav: _nav)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-p1')));
    await tester.pumpAndSettle();
    expect(find.text('Book Peer Support'), findsOneWidget);
  });

  testWidgets('a hundred peers: own county first, more while scrolling, search',
      (tester) async {
    final repo = _Repo(peerList: [
      for (var i = 0; i < 100; i++)
        PeerNavigatorDto(
            id: 'p$i',
            fullName: 'Peer $i',
            county: i < 40 ? 'Nairobi' : 'Kisumu'),
    ])
      ..myCounty = 'Nairobi';
    await tester.pumpWidget(_host(PeerNavigatorListPage(
        repo: repo, bookingRepo: BookingRepository(_api()), nav: _nav)));
    await tester.pumpAndSettle();
    expect(find.text('Nairobi, your county'), findsOneWidget);
    expect(repo.parts, [('', 25, 0)], reason: 'one part, not everybody');

    final last = find.byKey(const ValueKey('peer-p99'));
    for (var i = 0; i < 60 && last.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -600));
      await tester.pumpAndSettle();
    }
    expect(last, findsOneWidget, reason: 'the last peer can be reached');
    expect(repo.parts, hasLength(4));
  });

  testWidgets('a search waits until the typing stops and says who is missing',
      (tester) async {
    final repo = _Repo();
    await tester.pumpWidget(_host(PeerNavigatorListPage(
        repo: repo, bookingRepo: BookingRepository(_api()), nav: _nav)));
    await tester.pumpAndSettle();
    repo.parts.clear();
    for (final typed in ['z', 'zz', 'zzz']) {
      await tester.enterText(find.byType(TextField), typed);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(repo.parts, [('zzz', 25, 0)], reason: 'one request, not three');
    expect(find.text('Nobody has this name'), findsOneWidget);
  });

  testWidgets('a pending request can be cancelled; an accepted one opens chat',
      (tester) async {
    _tall(tester);
    final repo = _Repo(requests: [
      _req('r1', 'PENDING'),
      _req('r2', 'ACCEPTED', chat: 'c2'),
    ]);
    await tester.pumpWidget(_host(Scaffold(
        body: ListView(children: [
      PatientPeerRequestsSection(
          repo: repo, bookingRepo: BookingRepository(_api()), myUserId: 'me'),
    ]))));
    await tester.pumpAndSettle();
    expect(find.text('My support requests'), findsOneWidget);
    expect(find.text('Waiting for acceptance'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-open-chat-r2')), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-cancel-r2')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('peer-cancel-r1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep request'));
    await tester.pumpAndSettle();
    expect(repo.cancelled, isEmpty);
    await tester.tap(find.byKey(const ValueKey('peer-cancel-r1')));
    await tester.pumpAndSettle();
    await holdToConfirm(tester);
    expect(repo.cancelled, ['r1']);
    expect(find.text('My support requests'), findsNothing);
  });

  testWidgets('a request shows the time left, then closes with a kind word',
      (tester) async {
    _tall(tester);
    final now = DateTime.now();
    var again = 0;
    final repo = _Repo(requests: [
      _req('r1', 'PENDING',
          start: now.add(const Duration(hours: 3, minutes: 5, seconds: 30))),
      // The server says so, or the list is older than the start time.
      _req('r2', 'EXPIRED', start: now.subtract(const Duration(hours: 1))),
      _req('r3', 'PENDING', start: now.subtract(const Duration(minutes: 1))),
      _req('r4', 'EXPIRED', start: now.subtract(const Duration(days: 3))),
    ]);
    await tester.pumpWidget(_host(Scaffold(
        body: ListView(children: [
      PatientPeerRequestsSection(
          repo: repo,
          bookingRepo: BookingRepository(_api()),
          myUserId: 'me',
          onChooseAgain: () => again++),
    ]))));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('Neema K. has 3 h 5 min left to reply'), findsOne);
    expect(find.text('No reply'), findsNWidgets(2));
    expect(find.textContaining('this request has closed'), findsNWidgets(2));
    expect(find.byKey(const ValueKey('peer-cancel-r1')), findsOne);
    expect(find.byKey(const ValueKey('peer-cancel-r3')), findsNothing);
    expect(find.byKey(const ValueKey('peer-choose-again-r4')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('peer-choose-again-r2')));
    expect(again, 1);
  });

  // F10 (bug audit 2026-12-22): My requests sits on a pushed page outside
  // the session's providers, so a chat opened from it lost the Book button
  // on a doctor referral.
  testWidgets('a chat opened from My requests can book a referred doctor',
      (tester) async {
    _tall(tester);
    final repo = _ReferralRepo(requests: [_req('r2', 'ACCEPTED', chat: 'c2')]);
    final family =
        FamilyProfilesCubit(FamilyProfilesRepository(ApiClient(dio: Dio())));
    addTearDown(family.close);
    await tester.pumpWidget(_host(Scaffold(
        body: ListView(children: [
      PatientPeerRequestsSection(
          repo: repo,
          bookingRepo: BookingRepository(_api()),
          myUserId: 'me',
          familyProfilesCubit: family),
    ]))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-open-chat-r2')));
    await tester.pumpAndSettle();
    expect(find.text('Dr. Amina Hassan'), findsWidgets);
    expect(find.text('Book Consultation'), findsOneWidget);
    // Stop the chat poll.
    await tester.pumpWidget(const SizedBox());
  });

  // F13 (bug audit 2026-12-22): the peer chat polled every 10 s and marked
  // messages read while another page covered it.
  testWidgets('peer chat stops polling behind another page, resumes on return',
      (tester) async {
    final repo = _CountingRepo();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [screenRouteObserver],
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PatientPeerChatPage(
            repo: repo,
            bookingRepo: BookingRepository(_api()),
            chatId: 'c2',
            requestId: 'r2',
            peerName: 'Neema K.',
            requestStatus: 'ACCEPTED',
            myUserId: 'me')));
    await tester.pumpAndSettle();
    expect(repo.loads, 1);
    expect(repo.reads, 1);

    unawaited(navigator.currentState!
        .push(MaterialPageRoute<void>(builder: (_) => const Scaffold())));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 45));
    expect(repo.loads, 1, reason: 'no polling while covered');
    expect(repo.reads, 1, reason: 'nothing marked read while covered');

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(repo.loads, greaterThan(1), reason: 'polls again once in front');
    expect(repo.reads, greaterThan(1));
    // Let the new rows' photo requests settle, then stop the poll.
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pumpWidget(const SizedBox());
  });

  group('Peer chat on a weak network', () {
    Future<_WeakRepo> open(WidgetTester tester) async {
      _tall(tester);
      final repo = _WeakRepo();
      await tester.pumpWidget(_host(PatientPeerChatPage(
          repo: repo,
          bookingRepo: BookingRepository(_api()),
          chatId: 'c2',
          requestId: 'r2',
          peerName: 'Neema K.',
          requestStatus: 'ACCEPTED',
          myUserId: 'me',
          pickImage: (_) async =>
              (Uint8List.fromList([1, 2, 3]), 'image/jpeg'))));
      await tester.pumpAndSettle();
      return repo;
    }

    testWidgets('what is typed while a message is sent stays', (tester) async {
      final repo = await open(tester);
      final box = find.byKey(const ValueKey('peer-message-input'));
      repo.sending = Completer<void>();
      await tester.enterText(box, 'One');
      await tester.tap(find.byKey(const ValueKey('peer-send')));
      await tester.pump();
      await tester.enterText(box, 'One, two');
      repo.sending!.complete();
      await tester.pumpAndSettle();
      expect(repo.sent, ['One']);
      expect(find.text('One'), findsOneWidget);
      expect(find.text('One, two'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an older answer does not take a sent message away',
        (tester) async {
      final repo = await open(tester);
      repo.reading = Completer<void>();
      final asked = repo.asked;
      for (var i = 0; i < 30 && repo.asked == asked; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(repo.asked, greaterThan(asked));
      await tester.enterText(
          find.byKey(const ValueKey('peer-message-input')), 'Karibu');
      await tester.tap(find.byKey(const ValueKey('peer-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Karibu'), findsOneWidget);
      repo.reading!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Karibu'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the same photo after a lost answer is the same message',
        (tester) async {
      final repo = await open(tester)
        ..photoError = const ApiException(null, 'offline');
      Future<void> photo() async {
        await tester.tap(find.byKey(const ValueKey('peer-attach')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('peer-attach-gallery')));
        await tester.pumpAndSettle();
      }

      await photo();
      // The message about it covers the button for a moment.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      repo.photoError = null;
      await photo();
      expect(repo.keys, hasLength(2));
      expect(repo.keys.last, repo.keys.first);
      // Sent for sure: once more is meant.
      await photo();
      expect(repo.keys.last, isNot(repo.keys.first));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('it asks less often while the server is away', (tester) async {
      final repo = await open(tester);
      Future<int> asksIn(int seconds) async {
        final before = repo.asked;
        for (var i = 0; i < seconds; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        return repo.asked - before;
      }

      final usual = await asksIn(180);
      repo.away = true;
      final away = await asksIn(180);
      expect(usual, greaterThanOrEqualTo(12));
      expect(away, lessThan(usual ~/ 2));
      expect(find.text('Thank you!'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets(
      'peer chat matches the reference: header, banner, day chip, ticks, '
      'sending appends', (tester) async {
    final repo = _Repo();
    await tester.pumpWidget(_host(PatientPeerChatPage(
        repo: repo,
        bookingRepo: BookingRepository(_api()),
        chatId: 'c2',
        requestId: 'r2',
        peerName: 'Neema K.',
        requestStatus: 'ACCEPTED',
        myUserId: 'me')));
    await tester.pumpAndSettle();
    expect(find.text('Neema K. (Peer Navigator)', findRichText: true),
        findsOneWidget);
    expect(find.text('Verified Peer'), findsOneWidget);
    expect(find.text('Trained Peer Navigator'), findsNothing);
    expect(find.text('Accepted'), findsOneWidget);
    expect(find.text('Peer support conversation active'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-start-call')), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-attach')), findsOneWidget);
    // Own message read by the peer: double ticks; none on the peer's.
    expect(find.byKey(const ValueKey('peer-ticks-m2-read')), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-ticks-m1-read')), findsNothing);
    expect(find.byKey(const ValueKey('peer-ticks-m1-sent')), findsNothing);
    double leftOf(String id) =>
        tester.getTopLeft(find.byKey(ValueKey('peer-message-$id'))).dx;
    expect(leftOf('m1'), lessThan(leftOf('m2')));

    await tester.enterText(
        find.byKey(const ValueKey('peer-message-input')), 'See you then');
    await tester.tap(find.byKey(const ValueKey('peer-send')));
    await tester.pumpAndSettle();
    expect(repo.sent, ['See you then']);
    expect(find.text('See you then'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-ticks-m3-sent')), findsOneWidget);
    // Stop the 10-second poll.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('peer chat: the paperclip sends a photo', (tester) async {
    final repo = _Repo();
    await tester.pumpWidget(_host(PatientPeerChatPage(
        repo: repo,
        bookingRepo: BookingRepository(_api()),
        chatId: 'c2',
        requestId: 'r2',
        peerName: 'Neema K.',
        requestStatus: 'ACCEPTED',
        myUserId: 'me',
        pickImage: (_) async => (Uint8List.fromList([1, 2, 3]), 'image/png'))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-attach')));
    await tester.pumpAndSettle();
    expect(find.text('Share a photo'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('peer-attach-gallery')));
    await tester.pumpAndSettle();
    expect(repo.images, [('image/png', 3)]);
    expect(find.byKey(const ValueKey('peer-view-image-m4')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('peer chat: session details from the menu', (tester) async {
    final repo = _Repo(requests: [_req('r2', 'ACCEPTED', chat: 'c2')]);
    await tester.pumpWidget(_host(PatientPeerChatPage(
        repo: repo,
        bookingRepo: BookingRepository(_api()),
        chatId: 'c2',
        requestId: 'r2',
        peerName: 'Neema K.',
        requestStatus: 'ACCEPTED',
        myUserId: 'me')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-chat-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Session details'));
    await tester.pumpAndSettle();
    expect(find.text('Staying on track'), findsOneWidget);
    expect(find.textContaining('Tomorrow'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the booking screen renders in Swahili', (tester) async {
    _tall(tester);
    await tester.pumpWidget(_host(
        BookPeerSupportPage(
            repo: _Repo(),
            bookingRepo: BookingRepository(_api()),
            nav: _nav,
            peer: _peer),
        language: 'sw'));
    await tester.pumpAndSettle();
    expect(find.text('Weka Msaada wa Rika'), findsOneWidget);
    expect(find.text('Omba Msaada'), findsOneWidget);
    expect(find.text('Chagua Tarehe'), findsOneWidget);
  });

  // Product owner, 2026-12-24: open questions answered by Peer Navigators.
  testWidgets('Open questions on the Peer Navigator page reaches only peers',
      (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final asked = <Uri>[];
    final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1/api/v1'))
      ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
        asked.add(o.uri);
        h.resolve(Response(requestOptions: o, statusCode: 200, data: {
          'success': true,
          'data': [
            {
              'id': 'q1',
              'question_text': 'How do you remember your medicine?',
              'status': 'ANSWERED',
              'channel': 'PEER',
              'created_at': '2026-12-24T08:00:00Z',
              'answer_text': 'I set an alarm.',
              'answering_peer': 'Neema Kamau',
            }
          ]
        }));
      }));
    final api = ApiClient(dio: dio, tokenStore: _Tokens());
    addTearDown(api.dispose);
    final family = FamilyProfilesCubit(FamilyProfilesRepository(api));
    addTearDown(family.close);
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PeerNavigatorPage(
            nav: PatientShellNav(
                openServices: () {},
                openMessages: () {},
                openProfile: () {},
                select: (_) {}),
            repo: _QuietRepo(api),
            bookingRepo: BookingRepository(api),
            familyProfilesCubit: family)));
    await tester.pumpAndSettle();
    Future<void> tap(Finder what) async {
      await tester.ensureVisible(what);
      await tester.pumpAndSettle();
      await tester.tap(what);
      await tester.pumpAndSettle();
    }

    await tap(find.byKey(const ValueKey('peer-open-questions')));
    // The page the doctors have, with its topics.
    expect(find.byType(SupportChatPage), findsOneWidget);
    expect(find.text('Open questions'), findsOneWidget);
    expect(find.text('Neema Kamau'), findsNothing);
    await tap(find.byKey(const ValueKey('see-open-questions')));
    final feed = asked.singleWhere((u) => u.path.endsWith('/qna/questions'));
    expect(feed.queryParameters['channel'], 'PEER');
    expect(find.text('Neema Kamau'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(find.text('ART'));
    expect(find.byKey(const Key('qna-question')), findsOneWidget);
    expect(find.text('Ask a Peer Navigator'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _ReferralRepo extends _Repo {
  _ReferralRepo({super.requests});
  @override
  Future<List<PeerChatMessageDto>> messages(String chatId) async => [
        PeerChatMessageDto.fromJson({
          'id': 'm1',
          'sender_id': 'peer-user',
          'content': 'Doctor referral: Dr. Amina Hassan',
          'sent_at': DateTime.now().toUtc().toIso8601String(),
          'referral': {
            'id': 'f1',
            'doctor_id': 'd1',
            'doctor_name': 'Dr. Amina Hassan',
            'doctor_specialty': 'General Practitioner',
            'peer_name': 'Grace',
            'recommended_within_days': 7,
            'reason': 'Needs a medical assessment.',
          },
        }),
      ];
}

/// Every load returns one more message, so each load counts as new.
class _CountingRepo extends _Repo {
  int loads = 0;
  int reads = 0;
  @override
  Future<List<PeerChatMessageDto>> messages(String chatId) async {
    loads++;
    return [
      for (var i = 0; i < loads; i++)
        PeerChatMessageDto(
            id: 'm$i',
            senderId: 'peer-user',
            content: 'Message $i',
            sentAt: DateTime.now(),
            hasImage: false),
    ];
  }

  @override
  Future<void> markRead(String chatId) async => reads++;
}

/// A peer chat on a weak network: answers come when the test says so.
class _WeakRepo extends _Repo {
  Completer<void>? sending, reading;
  bool away = false;
  int asked = 0;
  final keys = <String>[];
  Object? photoError;

  @override
  Future<List<PeerChatMessageDto>> messages(String chatId) async {
    asked++;
    if (away) throw const ApiException(null, 'offline');
    final before = await super.messages(chatId);
    await reading?.future;
    return before;
  }

  @override
  Future<PeerChatMessageDto> send(String chatId, String content) async {
    await sending?.future;
    return super.send(chatId, content);
  }

  @override
  Future<PeerChatMessageDto> sendImage(
      String chatId, Uint8List bytes, String mime, String key) async {
    keys.add(key);
    if (photoError != null) throw photoError!;
    return super.sendImage(chatId, bytes, mime, key);
  }
}

/// No requests of the patient's own to show.
class _QuietRepo extends PatientPeerRepository {
  _QuietRepo(super.api);
  @override
  Future<List<PatientPeerRequestDto>> myRequests() async => const [];
}
