import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/time/kenya_time.dart';
import 'package:hellodoctor_mobile/core/widgets/kenyan_ring.dart';
import 'package:hellodoctor_mobile/core/widgets/afya_auth_widgets.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';
import 'package:hellodoctor_mobile/core/widgets/pill_bottom_nav.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/auth/welcome_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart'
    show QnaDto;
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart'
    show QnaTriage;
import 'package:hellodoctor_mobile/features/notifications/notification_models.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_pages.dart';
import 'package:hellodoctor_mobile/features/peer/peer_referral.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_ui.dart';
import 'birth_date_picker_test.dart' show birthDateField, chooseBirthDate;
import 'hold.dart';
import 'skip_photo.dart';

class _MemoryStore implements TokenStore {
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

String _token(String role, String userId) {
  String part(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${part({'alg': 'EdDSA'})}.${part({
        'role': role,
        'user_id': userId
      })}.sig';
}

ApiClient _api() {
  final store = _MemoryStore()..values['access_token'] = _token('PEER', 'me');
  return ApiClient(dio: Dio(), tokenStore: store);
}

final _soon = DateTime.now().add(const Duration(hours: 2));

/// Six this morning in Kenya, wherever the test runs.
DateTime _early() {
  final day = kenyaTime(DateTime.now());
  return kenyaWallTime(day.year, day.month, day.day, 6, 0);
}

PeerInboxItem _item(String id, String status,
        {String name = 'Amina M.',
        String? chat,
        String type = 'CHAT',
        DateTime? start,
        DateTime? missedAt,
        DateTime? referredAt}) =>
    PeerInboxItem(
        id: id,
        patientName: name,
        ageRange: '15-19',
        start: start ?? _soon,
        end: (start ?? _soon).add(const Duration(minutes: 10)),
        supportType: type,
        topic: 'Staying on track',
        status: status,
        conversationId: chat,
        missedAt: missedAt,
        referredAt: referredAt);

class _FakeRepo extends PeerRepository {
  _FakeRepo(
      {this.status = 'APPROVED', List<PeerInboxItem>? items, this.chatList})
      : items = items ??
            [
              _item('r1', 'PENDING'),
              _item('r2', 'ACCEPTED', name: 'Neema K.', chat: 'c2'),
            ],
        super(_api());
  final String status;
  final List<PeerInboxItem> items;
  final List<PeerChatSummary>? chatList;
  final decisions = <String>[];
  final referrals = <String>[];
  @override
  Future<(List<ReferralDoctor>, int)> referralDoctorPart(
      String search, String? specialty, int limit, int offset) async {
    doctorsAsked.add((search, specialty, limit, offset));
    specialties = {for (final d in doctors) d.specialty}.toList();
    final found = [
      for (final d in doctors)
        if (d.name.toLowerCase().contains(search.toLowerCase()) &&
            (specialty == null || d.specialty == specialty))
          d
    ];
    return (found.skip(offset).take(limit).toList(), found.length);
  }

  final doctorsAsked = <(String, String?, int, int)>[];
  List<ReferralDoctor> doctors = [
    ReferralDoctor(
        id: 'd1',
        name: 'Dr. Amina Hassan',
        specialty: 'General Practice',
        nextAvailable: DateTime.now().add(const Duration(hours: 2))),
    const ReferralDoctor(
        id: 'd2', name: 'Dr. Kevin Otieno', specialty: 'HIV Care'),
  ];
  @override
  Future<PeerChatMessage> refer(
      String chatId, String doctorId, String reason) async {
    referrals.add('$chatId:$doctorId:$reason');
    return PeerChatMessage(
        id: 'm-ref',
        senderId: 'me',
        content: 'Doctor referral: Dr. Amina Hassan',
        sentAt: DateTime.now(),
        hasImage: false,
        referral: PeerReferral(
            id: 'f1',
            doctorId: doctorId,
            doctorName: 'Dr. Amina Hassan',
            specialty: 'General Practice',
            reason: reason));
  }

  static String _ago(Duration d) =>
      DateTime.now().toUtc().subtract(d).toIso8601String();
  final asked = <QnaDto>[
    QnaDto(
        id: 'q1',
        question: 'How do you remember your medicine?',
        status: 'OPEN',
        category: 'ART',
        createdAt: _ago(const Duration(minutes: 25))),
    QnaDto(
        id: 'q2',
        question: 'Who did you tell first?',
        status: 'ANSWERED',
        createdAt: _ago(const Duration(hours: 30)),
        answer: 'My sister.',
        answeredAt: _ago(const Duration(minutes: 40))),
  ];
  final answers = <String>[];
  Object? answerError, questionsError;
  @override
  Future<List<QnaDto>> questions(String status) async {
    if (questionsError != null) throw questionsError!;
    return asked.where((q) => q.status == status).toList();
  }

  /// The server's rule: one answer, published under the author's name.
  void answered(String id, String text, String? by) {
    final i = asked.indexWhere((q) => q.id == id);
    asked[i] = QnaDto(
        id: id,
        question: asked[i].question,
        status: 'ANSWERED',
        category: asked[i].category,
        createdAt: asked[i].createdAt,
        answer: text,
        answeringDoctor: by,
        answeredAt: _ago(Duration.zero));
  }

  @override
  Future<void> answerQuestion(String id, String answer) async {
    answers.add('$id:$answer');
    if (answerError != null) throw answerError!;
    answered(id, answer, profileValue.fullName);
  }

  final created = <DateTime>[];
  final sent = <String>[];
  final images = <String>[];
  PeerProfile profileValue = const PeerProfile(
      id: 'p1',
      fullName: 'Grace Wanjiku',
      county: 'Kisumu',
      approvalStatus: 'APPROVED');

  @override
  Future<PeerProfile> profile() async => PeerProfile(
      id: 'p1',
      fullName: profileValue.fullName,
      county: profileValue.county,
      bio: profileValue.bio,
      organization: profileValue.organization,
      approvalStatus: status);
  @override
  Future<PeerProfile> updateProfile(
      {String? fullName,
      String? county,
      String? organization,
      String? bio}) async {
    profileValue = PeerProfile(
        id: 'p1',
        fullName: profileValue.fullName,
        county: county ?? profileValue.county,
        organization: organization ?? profileValue.organization,
        bio: bio ?? profileValue.bio,
        approvalStatus: 'APPROVED');
    return profileValue;
  }

  @override
  Future<List<PeerInboxItem>> requests({String? status}) async => items;
  @override
  Future<List<PeerChatSummary>> chats() async =>
      chatList ??
      [
        PeerChatSummary(
            id: 'c2',
            requestId: 'r2',
            name: 'Neema K.',
            supportType: 'CHAT',
            requestStatus: 'ACCEPTED',
            start: _soon,
            unread: 2,
            lastMessage: 'That would be great.',
            lastMessageAt: DateTime.now()),
      ];
  @override
  Future<PeerInboxItem> decide(String id, String action, {String? note}) async {
    decisions.add('$action:$id');
    if (action == 'refer') {
      return _item(id, 'ACCEPTED', chat: 'c1', referredAt: DateTime.now());
    }
    return _item(id, action == 'accept' ? 'ACCEPTED' : 'COMPLETED', chat: 'c1');
  }

  @override
  Future<List<PeerSlot>> slots(DateTime from, DateTime to) async => [
        PeerSlot(
            id: 's-booked',
            start: from.add(const Duration(hours: 10, minutes: 10)),
            end: from.add(const Duration(hours: 10, minutes: 20)),
            status: 'BOOKED'),
        PeerSlot(
            id: 's-open',
            start: from.add(const Duration(hours: 10)),
            end: from.add(const Duration(hours: 10, minutes: 10)),
            status: 'AVAILABLE'),
      ];
  @override
  Future<PeerSlot> addSlot(DateTime start) async {
    created.add(start);
    return PeerSlot(
        id: 's',
        start: start,
        end: start.add(const Duration(minutes: 10)),
        status: 'AVAILABLE');
  }

  @override
  Future<List<PeerChatMessage>> messages(String chatId) async => [
        PeerChatMessage(
            id: 'm1',
            senderId: 'patient',
            content: 'Hi! Thanks for accepting.',
            sentAt: DateTime.now(),
            hasImage: false),
        PeerChatMessage(
            id: 'm2',
            senderId: 'me',
            content: 'Glad you reached out.',
            sentAt: DateTime.now(),
            hasImage: false,
            isRead: true),
      ];
  @override
  Future<PeerChatMessage> send(String chatId, String content) async {
    sent.add(content);
    return PeerChatMessage(
        id: 'm3',
        senderId: 'me',
        content: content,
        sentAt: DateTime.now(),
        hasImage: false);
  }

  @override
  Future<PeerChatMessage> sendImage(
      String chatId, Uint8List bytes, String mime, String key) async {
    images.add('$mime:${bytes.length}');
    return PeerChatMessage(
        id: 'm4',
        senderId: 'me',
        content: '',
        sentAt: DateTime.now(),
        hasImage: true);
  }

  @override
  Future<void> markRead(String chatId) async {}

  final registrations = <Map<String, Object?>>[];
  @override
  Future<void> register(
      {required String fullName,
      required String email,
      required String phone,
      required String dateOfBirth,
      required String password,
      required String county,
      String? organization,
      required List<Map<String, dynamic>> acceptedDocuments}) async {
    registrations.add({
      'county': county,
      'organization': organization,
      'date_of_birth': dateOfBirth
    });
  }

  /// Requests for the sign-up documents that get no answer.
  int documentsFail = 0;
  @override
  Future<List<Map<String, dynamic>>> peerDocuments() async {
    if (documentsFail > 0) {
      documentsFail--;
      throw const ApiException(null, 'No connection.');
    }
    return _peerDocuments();
  }

  List<Map<String, dynamic>> _peerDocuments() => [
        for (final (type, t) in [
          ('PEER_TERMS', 'Peer Navigator Terms'),
          ('PEER_PRIVACY_NOTICE', 'Peer Navigator Privacy Notice'),
          (
            'PEER_CONDUCT_SAFEGUARDING',
            'Peer Navigator Confidentiality, Conduct & Safeguarding Agreement'
          )
        ])
          {
            'document_type': type,
            'version': '1.0',
            'title': t,
            'body': 'Text of $t'
          }
      ];
}

/// Holds the request list back until [gate] is completed.
class _SlowRepo extends _FakeRepo {
  Completer<void>? gate;
  @override
  Future<List<PeerChatSummary>> chats() async {
    await gate?.future;
    return super.chats();
  }

  @override
  Future<List<PeerInboxItem>> requests({String? status}) async {
    final answer = [...items];
    await gate?.future;
    return answer;
  }
}

class _FakeNotifications extends NotificationRepository {
  _FakeNotifications(this.items)
      : super(ApiClient(dio: Dio()), deviceIdStore: _MemoryStore());
  final List<NotificationDto> items;
  final read = <String>[];
  int unreadChecks = 0;
  @override
  Future<List<NotificationDto>> list({int? offset, int? limit}) async => items;
  @override
  Future<int> unreadCount() async {
    unreadChecks++;
    return items.where((n) => !n.isRead).length;
  }

  @override
  Future<void> markRead(String id) async => read.add(id);
}

NotificationDto _notice(
        String id, String type, String entityType, String entity,
        {Duration ago = const Duration(minutes: 5)}) =>
    NotificationDto(
        id: id,
        userId: 'me',
        type: type,
        title:
            type == 'PEER_REQUEST_NEW' ? 'New support request' : 'New message',
        body: 'Someone has requested a support session with you.',
        createdAt: DateTime.now().subtract(ago),
        deliveryStatus: 'SENT',
        relatedEntityType: entityType,
        relatedEntityId: entity);

Widget _host(Widget child) => BlocProvider(
    create: (_) => AuthCubit(ApiClient(dio: Dio())),
    child: MaterialApp(home: child));

void _phone(WidgetTester tester, {double height = 2400}) {
  tester.view.physicalSize = Size(1080, height);
  tester.view.devicePixelRatio = 2.6;
  addTearDown(tester.view.reset);
}

Widget _app(_FakeRepo repo, {List<NotificationDto> notices = const []}) =>
    _host(PeerApp(repo: repo, notifications: _FakeNotifications(notices)));

void main() {
  test('the signed-in role comes from the access token', () {
    expect(roleFromAccessToken(_token('PEER', 'u1')), 'PEER');
    expect(roleFromAccessToken(_token('DOCTOR', 'u1')), 'DOCTOR');
    expect(roleFromAccessToken('not-a-token'), isNull);
    expect(const SignedIn(role: 'PEER').isPeer, isTrue);
    expect(peerUserIdFromToken(_token('PEER', 'u9')), 'u9');
  });

  testWidgets('a pending peer sees the approval gate, not the tabs',
      (tester) async {
    await tester.pumpWidget(_app(_FakeRepo(status: 'PENDING')));
    await tester.pumpAndSettle();
    expect(find.text('Application under review'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-tab-Requests')), findsNothing);
  });

  testWidgets('home shows the counts, the bell dot and quick actions',
      (tester) async {
    _phone(tester);
    await tester.pumpWidget(_app(_FakeRepo(),
        notices: [_notice('n1', 'PEER_REQUEST_NEW', 'PEER_REQUEST', 'r1')]));
    await tester.pumpAndSettle();
    for (final tab in ['Home', 'Requests', 'Schedule', 'Chats', 'Profile']) {
      expect(find.byKey(ValueKey('peer-tab-$tab')), findsOneWidget);
    }
    expect(find.text('Welcome,\nGrace 👋'), findsOneWidget);
    expect(find.textContaining('Welcome,\nPeer Navigator'), findsNothing);
    expect(find.text('Support. Guide. Connect. Follow Up.'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-bell-dot')), findsOneWidget);
    // 1 pending request, 2 unread chat messages.
    final pendingKpi = find.byKey(const ValueKey('peer-kpi-1'));
    expect(find.descendant(of: pendingKpi, matching: find.text('1')),
        findsOneWidget);
    final unreadKpi = find.byKey(const ValueKey('peer-kpi-3'));
    expect(find.descendant(of: unreadKpi, matching: find.text('2')),
        findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('peer-quick-slots')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-quick-slots')));
    await tester.pumpAndSettle();
    expect(find.text('Create Your Support Slots'), findsOneWidget);
  });

  // The page runs under the glass bottom bar; its last card must still be
  // able to scroll clear of it (Sign out was behind the bar).
  testWidgets('the end of each peer tab clears the bottom bar', (tester) async {
    _phone(tester, height: 1900);
    await tester.pumpWidget(_app(_FakeRepo()));
    await tester.pumpAndSettle();
    final bar = tester.getTopLeft(find.byType(PillBottomNav)).dy;
    for (final (tab, last) in [
      ('Home', find.byKey(const ValueKey('peer-open-questions'))),
      ('Requests', find.byType(PeerCard)),
      ('Schedule', find.byType(PeerPrimaryButton)),
      ('Chats', find.byType(PeerCard)),
      ('Profile', find.text('Sign Out')),
    ]) {
      await tester.tap(find.byKey(ValueKey('peer-tab-$tab')));
      await tester.pumpAndSettle();
      final list = tester
          .state<ScrollableState>(find
              .byWidgetPredicate((w) =>
                  w is Scrollable && w.axisDirection == AxisDirection.down)
              .first)
          .position;
      list.jumpTo(list.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(last.last).dy, lessThan(bar), reason: tab);
    }
  });

  // Product owner, 2026-12-24: open questions for Peer Navigators, on the
  // doctors' own screen (its rules are tested in qna_rendering_test.dart).
  Future<void> openQuestions(WidgetTester tester, _FakeRepo repo) async {
    await tester.pumpWidget(_app(repo));
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('peer-open-questions'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    await tester.tap(card);
    await tester.pumpAndSettle();
  }

  Future<void> tab(WidgetTester tester, String label) async {
    await tester.tap(find.descendant(
        of: find.byType(SlidingTabs), matching: find.text(label)));
    await tester.pumpAndSettle();
  }

  // One question waits, so there is one answer field.
  final field = find.descendant(
      of: find.byType(QnaTriage), matching: find.byType(TextField));
  final publishButton = find.byKey(const ValueKey('qna-publish-q1'));

  Future<void> publish(WidgetTester tester) async {
    await tester.ensureVisible(publishButton);
    await tester.pumpAndSettle();
    await tester.tap(publishButton);
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
  }

  testWidgets("open questions: the doctors' screen in a peer's words",
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_app(repo));
    await tester.pumpAndSettle();
    expect(find.text('1 unanswered'), findsOneWidget);
    await openQuestions(tester, repo);
    expect(find.byType(QnaTriage), findsOneWidget);
    expect(
        find.ancestor(
            of: find.byType(QnaTriage),
            matching: find.byType(KenyanRingBackdrop)),
        findsOneWidget);
    expect(find.text('Open Peer Q&A Triage'), findsOneWidget);
    expect(find.text('Peer Community Care'), findsOneWidget);
    expect(find.text('Needs Peer Support • 25m ago'), findsOneWidget);
    expect(find.text('Publish Peer Navigator Answer'), findsOneWidget);
    // Nothing presents the peer as a doctor.
    for (final words in [
      'Physician',
      'Verified Doctor',
      'Doctor Advice',
      'KMPDC'
    ]) {
      expect(find.textContaining(words), findsNothing, reason: words);
    }
  });

  testWidgets('open questions: answered once, then listed', (tester) async {
    _phone(tester);
    final repo = _FakeRepo();
    await openQuestions(tester, repo);
    expect(find.text('How do you remember your medicine?'), findsOneWidget);
    expect(find.text('Who did you tell first?'), findsNothing);

    // Nothing is sent without words, or when the confirmation is closed.
    await tester.tap(publishButton);
    await tester.pumpAndSettle();
    expect(find.text('Write an answer before publishing.'), findsOneWidget);
    await tester.enterText(field, '  I set an alarm.  ');
    await tester.tap(publishButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(repo.answers, isEmpty);

    await publish(tester);
    expect(repo.answers, ['q1:I set an alarm.']);
    expect(find.text('No open questions'), findsOneWidget);
    await tab(tester, 'Answered');
    expect(find.textContaining('Grace Wanjiku · '), findsOneWidget);
    // Another peer's answer never shows whose it is.
    expect(find.textContaining('Another Peer Navigator · '), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('No unanswered questions'), findsOneWidget);
  });

  testWidgets('open questions: a failed answer is kept and can be sent again',
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo()
      ..answerError = const ApiException(503, 'No connection.');
    await openQuestions(tester, repo);
    await tester.enterText(field, 'I set an alarm.');
    await publish(tester);
    expect(find.text('Answer published.'), findsNothing);
    expect(find.text('I set an alarm.'), findsOneWidget);
    // Another tab and back keeps the words too.
    await tab(tester, 'Answered');
    await tab(tester, 'Unanswered');
    expect(find.text('I set an alarm.'), findsOneWidget);
    repo.answerError = null;
    await publish(tester);
    expect(repo.answers, hasLength(2));
    expect(find.text('No open questions'), findsOneWidget);
  });

  testWidgets('open questions: another peer was first', (tester) async {
    _phone(tester);
    final repo = _FakeRepo()
      ..answerError = const ApiException(409, 'Already answered.');
    await openQuestions(tester, repo);
    await tester.enterText(field, 'I set an alarm.');
    repo.answered('q1', 'I use a pill box.', null);
    await publish(tester);
    expect(
        find.text('This question has already been answered.'), findsOneWidget);
    expect(find.text('Answer published.'), findsNothing);
    expect(find.text('No open questions'), findsOneWidget);
  });

  testWidgets('open questions: the suggestions are for peers, PEP first',
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo();
    await openQuestions(tester, repo);
    String typed() => tester.widget<TextField>(field).controller!.text;
    Future<void> suggest(String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    double x(String label) => tester.getTopLeft(find.text(label)).dx;
    // "remember" is in the question.
    expect(x('Staying on track'), lessThan(x('Ask a doctor')));
    expect(find.text('Daily PrEP safety'), findsNothing);
    await suggest('Ask a doctor');
    expect(typed(), startsWith('This is a question for a doctor.'));
    // Another suggestion takes its place; own words stay above it.
    await suggest('Talk to a peer');
    expect(typed(), startsWith('You are not alone in this.'));
    await tester.enterText(field, 'Hello.');
    await suggest('Ask a doctor');
    expect(typed(), startsWith('Hello.\n\nThis is a question for a doctor.'));

    repo.asked[0] = const QnaDto(
        id: 'q3',
        question: 'The condom broke, who can I tell?',
        status: 'OPEN');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_host(PeerQuestionsPage(repo: repo)));
    await tester.pumpAndSettle();
    expect(x('PEP within 72 hours'), lessThan(x('Talk to a peer')));
  });

  testWidgets('open questions: load failure offers Retry, Home still opens',
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo()
      ..questionsError = const ApiException(500, 'Server error.');
    await openQuestions(tester, repo);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('No open questions'), findsNothing);
    repo.questionsError = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('How do you remember your medicine?'), findsOneWidget);
  });

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets('open questions fit a 320 dp phone, text $scale',
        (tester) async {
      tester.view.physicalSize = const Size(320, 1400);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await tester.pumpWidget(_host(PeerQuestionsPage(repo: _FakeRepo())));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.byType(SlidingTabs), 200,
          scrollable: find.byType(Scrollable).first);
      await tab(tester, 'All');
      expect(tester.takeException(), isNull);
    });
  }

  test('open questions: what is sent to and read from the server', () async {
    final sent = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
        sent.add(o);
        h.resolve(Response(requestOptions: o, statusCode: 200, data: {
          'success': true,
          'data': o.method == 'POST'
              ? {'status': 'ANSWERED'}
              : [
                  {
                    'id': 'q1',
                    'question_text': 'How?',
                    'status': 'ANSWERED',
                    'category': null,
                    'created_at': '2026-12-24T08:00:00Z',
                    'answer_text': 'Like this.',
                    'answered_at': '2026-12-24T09:00:00Z',
                    'answering_peer': null,
                  }
                ]
        }));
      }));
    final repo =
        PeerRepository(ApiClient(dio: dio, tokenStore: _MemoryStore()));
    final q = (await repo.questions('ANSWERED')).single;
    expect(sent.single.path, endsWith('/peer/qna/questions'));
    expect(sent.single.queryParameters['status'], 'ANSWERED');
    expect((q.status, q.answer, q.answeringDoctor),
        ('ANSWERED', 'Like this.', null));
    expect(q.answeredAt, '2026-12-24T09:00:00Z');
    await repo.answerQuestion('q1', 'Like this.');
    expect(sent.last.path, endsWith('/peer/qna/questions/q1/answers'));
    expect(sent.last.data, {'answer_text': 'Like this.'});
  });

  testWidgets('requests: pending tab, accept, and open conversation',
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_app(repo));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-tab-Requests')));
    await tester.pumpAndSettle();
    expect(find.text('Support Requests'), findsOneWidget);
    expect(find.text('Amina M.'), findsOneWidget);
    expect(find.text('Neema K.'), findsNothing, reason: 'Pending tab only');
    expect(find.text('Age 15–19'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('accept-r1')));
    await tester.pumpAndSettle();
    expect(repo.decisions, ['accept:r1']);

    await tester.tap(find.byKey(const ValueKey('peer-pill-Accepted')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('open-conversation-r2')), findsOneWidget);
  });

  // Edge cases 2027-01-01, EC-13: after hundreds of finished sessions, the
  // one accepted today was the last card of the tab.
  test('requests: what still needs the peer comes first', () {
    // The real time: whether a request still waits is asked of the clock.
    final now = DateTime.now().toUtc();
    PeerInboxItem at(String id, String status, int hours) => PeerInboxItem(
        id: id,
        patientName: 'A.',
        start: now.add(Duration(hours: hours)),
        end: now.add(Duration(hours: hours, minutes: 10)),
        supportType: 'CHAT',
        topic: 'x',
        status: status);
    final ordered = peerRequestsInOrder([
      at('done-old', 'COMPLETED', -90),
      at('never-held', 'ACCEPTED', -50),
      at('done', 'COMPLETED', -2),
      at('later', 'ACCEPTED', 9),
      at('soon', 'ACCEPTED', 1),
      at('asked-later', 'PENDING', 30),
      at('asked', 'PENDING', 20),
    ], now);
    expect([
      for (final r in ordered) r.id
    ], [
      'asked', 'asked-later', 'soon', 'later', //
      'done', 'never-held', 'done-old'
    ]);
  });

  testWidgets('requests: search filters by name or topic', (tester) async {
    _phone(tester);
    final repo = _FakeRepo(items: [
      _item('r1', 'PENDING'),
      _item('r3', 'PENDING', name: 'Peter K.'),
    ]);
    await tester.pumpWidget(_host(
        Scaffold(body: PeerRequestsTab(repo: repo, onSetAvailability: () {}))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-requests-search')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('peer-requests-query')), 'peter');
    await tester.pumpAndSettle();
    expect(find.text('Peter K.'), findsOneWidget);
    expect(find.text('Amina M.'), findsNothing);
  });

  testWidgets('requests: empty state offers Set Availability', (tester) async {
    _phone(tester);
    var opened = false;
    await tester.pumpWidget(_host(Scaffold(
        body: PeerRequestsTab(
            repo: _FakeRepo(items: []),
            onSetAvailability: () => opened = true))));
    await tester.pumpAndSettle();
    expect(find.text('No support requests yet'), findsOneWidget);
    await tester.tap(find.text('Set Availability'));
    expect(opened, isTrue);
  });

  testWidgets(
      'request details: pending shows accept/decline; accepted can complete',
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_host(
        PeerRequestDetailPage(repo: repo, request: _item('r1', 'PENDING'))));
    await tester.pumpAndSettle();
    expect(find.text('Support Request Details'), findsOneWidget);
    expect(find.text('Waiting'), findsOneWidget);
    expect(find.text('Age Group'), findsOneWidget);
    expect(find.text('About the Request'), findsOneWidget);
    await tester
        .ensureVisible(find.byKey(const ValueKey('peer-detail-accept')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-detail-accept')));
    await tester.pumpAndSettle();
    expect(repo.decisions, ['accept:r1']);
    expect(find.byKey(const ValueKey('peer-detail-call')), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-detail-chat')), findsOneWidget);
    // Let the "accepted" snackbar leave before tapping near the bottom.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('mark-complete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mark-complete')));
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(repo.decisions, ['accept:r1', 'complete:r1']);
  });

  testWidgets(
      'a missed session reads Missed; the peer refers through select, reason, confirm',
      (tester) async {
    _phone(tester, height: 3400);
    final repo = _FakeRepo();
    await tester.pumpWidget(_host(PeerRequestDetailPage(
        repo: repo,
        request:
            _item('r3', 'ACCEPTED', chat: 'c3', missedAt: DateTime.now()))));
    await tester.pumpAndSettle();
    expect(find.text('Missed'), findsOneWidget);
    expect(find.textContaining('This session was missed'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-referred')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('peer-detail-refer')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-detail-refer')));
    await tester.pumpAndSettle();

    // 1. Select a doctor: Continue stays off until one is chosen.
    expect(find.text('Refer to a Doctor'), findsOneWidget);
    expect(find.text('HIV Care'), findsWidgets);
    // Two hours from now: from 10 PM on, that is tomorrow.
    final day = peerDayLabel(DateTime.now().add(const Duration(hours: 2)));
    expect(find.textContaining('Next available: $day'), findsOneWidget);
    final continueButton = find.descendant(
        of: find.byKey(const ValueKey('referral-continue')),
        matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(continueButton).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('referral-doctor-d1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('referral-continue')));
    await tester.pumpAndSettle();

    // 2. The reason is required (at least 10 characters).
    expect(find.text('Referral Details'), findsOneWidget);
    final review = find.descendant(
        of: find.byKey(const ValueKey('referral-review')),
        matching: find.byType(FilledButton));
    await tester.enterText(
        find.byKey(const ValueKey('referral-reason')), 'too short');
    await tester.pump();
    expect(tester.widget<FilledButton>(review).onPressed, isNull);
    const reason = 'Persistent symptoms, needs medical assessment.';
    await tester.enterText(
        find.byKey(const ValueKey('referral-reason')), reason);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('referral-review')));
    await tester.pumpAndSettle();

    // 3. Confirm shows the doctor and the reason; nothing sent yet.
    expect(find.text('Confirm Referral'), findsOneWidget);
    expect(find.text(reason), findsOneWidget);
    expect(repo.referrals, isEmpty);
    await tester.tap(find.byKey(const ValueKey('referral-send')));
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(repo.referrals, ['c3:d1:$reason']);
    expect(find.text('Referral sent to Amina M. It is in your chat.'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('peer-referred')), findsOneWidget);
    expect(find.text('Refer to Another Doctor'), findsOneWidget);
  });

  testWidgets('a pending request cannot be referred', (tester) async {
    _phone(tester);
    await tester.pumpWidget(_host(PeerRequestDetailPage(
        repo: _FakeRepo(), request: _item('r1', 'PENDING'))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('peer-detail-refer')), findsNothing);
  });

  testWidgets('schedule: presets set the range and create 10-minute slots',
      (tester) async {
    _phone(tester, height: 3400);
    final repo = _FakeRepo();
    await tester.pumpWidget(
        _host(Scaffold(body: PeerScheduleTab(repo: repo, clock: _early))));
    await tester.pumpAndSettle();
    // 8:00-10:00 by default: 12 slots.
    expect(find.text('Create 12 Slots'), findsOneWidget);
    // The preview strip is gone (product owner, 2026-11-15).
    expect(find.textContaining('Preview ('), findsNothing);
    expect(find.byKey(const ValueKey('peer-preview-8:0')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('peer-preset-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-preset-1')));
    await tester.pumpAndSettle();
    expect(find.text('Create 6 Slots'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('peer-slots-create')));
    await tester.pumpAndSettle();
    expect(repo.created, hasLength(6));
    expect(repo.created.first.hour, 8);
    expect(repo.created.last.minute, 50);
  });

  // 2026-12-27 is a Sunday, the first day of its week.
  for (var d = 27; d < 34; d++) {
    final day = kenyaWallTime(2026, 12, d, 6, 0);
    testWidgets(
        'schedule: a tap keeps the page where it is, ${peerWeekdays[day.weekday - 1]}',
        (tester) async {
      _phone(tester, height: 1800);
      final repo = _FakeRepo();
      await tester.pumpWidget(
          _host(Scaffold(body: PeerScheduleTab(repo: repo, clock: () => day))));
      await tester.pumpAndSettle();
      final page = tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .firstWhere((s) => s.position.axis == Axis.vertical)
          .position;
      await tester.drag(find.byType(ListView).first, const Offset(0, -2000));
      await tester.pumpAndSettle();
      final before = page.pixels;
      expect(before, greaterThan(100));
      await tester.tap(find.byKey(const ValueKey('peer-preset-1')));
      await tester.pumpAndSettle();
      expect(page.pixels, before);
      await tester.tap(find.byKey(const ValueKey('peer-slots-create')));
      await tester.pumpAndSettle();
      expect(repo.created, hasLength(6));
    });
  }

  // Edge cases 2027-01-02, EC-45.
  testWidgets('schedule: left open past midnight it goes on to the new day',
      (tester) async {
    _phone(tester, height: 1800);
    var now = kenyaWallTime(2027, 1, 1, 23, 59);
    await tester.pumpWidget(_host(
        Scaffold(body: PeerScheduleTab(repo: _FakeRepo(), clock: () => now))));
    await tester.pumpAndSettle();
    expect(find.text('Fri, 1 Jan 2027'), findsOneWidget);
    expect(find.text('Create 12 Slots'), findsNothing);

    now = kenyaWallTime(2027, 1, 2, 0, 0);
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();
    expect(find.text('Sat, 2 Jan 2027'), findsOneWidget);
    expect(find.text('Create 12 Slots'), findsOneWidget);

    // Another day that was chosen stays.
    await tester.tap(find.byTooltip('Next week'));
    await tester.pumpAndSettle();
    now = kenyaWallTime(2027, 1, 3, 0, 0);
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();
    expect(find.text('Sat, 9 Jan 2027'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('schedule: a closed time menu lays out only the chosen time',
      (tester) async {
    _phone(tester, height: 3400);
    await tester.pumpWidget(_host(
        Scaffold(body: PeerScheduleTab(repo: _FakeRepo(), clock: _early))));
    await tester.pumpAndSettle();
    final start = find.byKey(const ValueKey('peer-start-time'));
    final end = find.byKey(const ValueKey('peer-end-time'));
    // Laid out for nothing, 144 + 97 times took most of the page's opening.
    for (final (menu, time) in [(start, '8:00 AM'), (end, '10:00 AM')]) {
      final texts = find.descendant(
          of: menu,
          matching: find.byType(Text, skipOffstage: false),
          skipOffstage: false);
      expect(texts, findsOneWidget);
      expect(tester.widget<Text>(texts).data, time);
      expect(tester.getCenter(texts).dy,
          moreOrLessEquals(tester.getCenter(menu).dy, epsilon: 1));
      expect(tester.getTopLeft(texts).dx, tester.getTopLeft(menu).dx);
    }

    // Open, the times around it are there to choose; the end moves along.
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(find.text('7:50 AM'), findsOneWidget);
    await tester.tap(find.text('7:20 AM').last);
    await tester.pumpAndSettle();
    expect(find.descendant(of: start, matching: find.text('7:20 AM')),
        findsOneWidget);
    expect(find.descendant(of: end, matching: find.text('9:20 AM')),
        findsOneWidget);
    expect(find.text('Create 12 Slots'), findsOneWidget);

    await tester.tap(end);
    await tester.pumpAndSettle();
    await tester.tap(find.text('9:00 AM').last);
    await tester.pumpAndSettle();
    expect(find.text('Create 10 Slots'), findsOneWidget);
  });

  testWidgets('schedule: an existing slot is skipped and Clear empties it',
      (tester) async {
    _phone(tester, height: 3400);
    final repo = _FakeRepo();
    await tester.pumpWidget(
        _host(Scaffold(body: PeerScheduleTab(repo: repo, clock: _early))));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('peer-preset-3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-preset-3')));
    await tester.pumpAndSettle();
    // 8:00-11:00 is 18 starts; 10:00 and 10:10 already exist.
    expect(find.text('Create 16 Slots'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('peer-slots-clear')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-slots-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('peer-no-slots-hint')), findsOneWidget);
  });

  testWidgets('a request says how long is left, then that it was not answered',
      (tester) async {
    _phone(tester, height: 3400);
    final now = DateTime.now();
    final repo = _FakeRepo(items: [
      _item('r1', 'PENDING',
          start: now.add(const Duration(hours: 3, minutes: 5, seconds: 30))),
      _item('r2', 'EXPIRED',
          name: 'Neema K.', start: now.subtract(const Duration(hours: 1))),
      // The list is older than its start time.
      _item('r3', 'PENDING',
          name: 'Zuri O.', start: now.subtract(const Duration(minutes: 1))),
    ]);
    await tester.pumpWidget(_app(repo));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-tab-Requests')));
    await tester.pumpAndSettle();
    expect(find.text('3 h 5 min left to reply'), findsOneWidget);
    expect(find.text('Neema K.'), findsNothing);
    expect(find.text('Zuri O.'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('peer-pill-All Requests')));
    await tester.pumpAndSettle();
    expect(find.text('Not answered'), findsNWidgets(2));
    expect(find.byKey(const ValueKey('accept-r2')), findsNothing);
    expect(find.byKey(const ValueKey('accept-r3')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('peer-request-r2')));
    await tester.pumpAndSettle();
    expect(find.textContaining('start time came before a reply'), findsOne);
    expect(find.byKey(const ValueKey('peer-detail-accept')), findsNothing);
  });

  testWidgets('my schedule lists slots with names and a summary',
      (tester) async {
    _phone(tester, height: 3400);
    // Slots are Kenyan times, wherever the phone is.
    final day = peerDay(_early());
    final booked = day.add(const Duration(hours: 10, minutes: 10));
    final repo = _FakeRepo(items: [
      PeerInboxItem(
          id: 'r9',
          patientName: 'Amina M.',
          start: booked,
          end: booked.add(const Duration(minutes: 10)),
          supportType: 'CHAT',
          topic: 't',
          status: 'ACCEPTED'),
    ]);
    await tester.pumpWidget(_host(Scaffold(
        body: PeerScheduleTab(repo: repo, initialMode: 1, clock: _early))));
    await tester.pumpAndSettle();
    expect(find.text('Your Schedule'), findsOneWidget);
    expect(find.text('Booked by Amina M.'), findsOneWidget);
    expect(find.text('Open for booking'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-remove-s-open')), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-remove-s-booked')), findsNothing);
    expect(find.text('Total Slots'), findsOneWidget);
  });

  testWidgets('chats list shows unread and an empty state', (tester) async {
    _phone(tester);
    await tester.pumpWidget(_host(Scaffold(
        body: PeerChatsTab(repo: _FakeRepo(), onViewRequests: () {}))));
    await tester.pumpAndSettle();
    expect(find.text('Your peer support conversations'), findsOneWidget);
    expect(find.text('Neema K.'), findsOneWidget);
    expect(find.text('That would be great.'), findsOneWidget);

    await tester.pumpWidget(_host(Scaffold(
        body: PeerChatsTab(
            key: UniqueKey(),
            repo: _FakeRepo(chatList: []),
            onViewRequests: () {}))));
    await tester.pumpAndSettle();
    expect(find.text('No conversations yet'), findsOneWidget);
    expect(find.text('View Requests'), findsOneWidget);
  });

  testWidgets('coming back to Chats shows the last list while it reloads',
      (tester) async {
    _phone(tester);
    final repo = _SlowRepo();
    final seen = PeerSeen();
    Widget chats(Key key) => _host(Scaffold(
        body: PeerChatsTab(
            key: key, repo: repo, onViewRequests: () {}, seen: seen)));
    await tester.pumpWidget(chats(const ValueKey(1)));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('Neema K.'), findsOneWidget);

    repo.gate = Completer<void>();
    await tester.pumpWidget(chats(const ValueKey(2)));
    expect(find.text('Neema K.'), findsOneWidget, reason: 'on the first frame');
    expect(find.byType(Skeleton), findsNothing);
    repo.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Neema K.'), findsOneWidget);
  });

  testWidgets('chat: own messages right with ticks; send text and a photo',
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_host(PeerChatPage(
        repo: repo,
        chatId: 'c2',
        requestId: 'r2',
        name: 'Neema K.',
        status: 'ACCEPTED',
        pickImage: (_) async =>
            (Uint8List.fromList([1, 2, 3]), 'image/jpeg'))));
    await tester.pumpAndSettle();
    expect(find.text('Peer support conversation active.'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-chat-call')), findsOneWidget);
    expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
    Alignment alignOf(String id) => tester
        .widget<Align>(find
            .ancestor(
                of: find.byKey(ValueKey('peer-message-$id')),
                matching: find.byType(Align))
            .last)
        .alignment as Alignment;
    expect(alignOf('m1'), Alignment.centerLeft);
    expect(alignOf('m2'), Alignment.centerRight);
    expect(find.bySemanticsLabel('Send message'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('peer-message-input')), 'See you then');
    await tester.tap(find.byKey(const ValueKey('peer-send')));
    await tester.pumpAndSettle();
    expect(repo.sent, ['See you then']);

    await tester.tap(find.byKey(const ValueKey('peer-attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-attach-gallery')));
    await tester.pumpAndSettle();
    expect(repo.images, ['image/jpeg:3']);
    expect(find.byKey(const ValueKey('peer-view-image-m4')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'notifications: grouped, unread, and a pending request can be viewed',
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo();
    final notes = _FakeNotifications([
      // Just now: also right after midnight it is today's.
      _notice('n1', 'PEER_REQUEST_NEW', 'PEER_REQUEST', 'r1',
          ago: Duration.zero),
      _notice('n2', 'NEW_CHAT_MESSAGE', 'PEER_CHAT', 'c2',
          ago: const Duration(days: 1)),
    ]);
    await tester.pumpWidget(
        _host(PeerNotificationsPage(repo: repo, notifications: notes)));
    await tester.pumpAndSettle();
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-notice-unread-n1')), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-notice-view-n1')), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-notice-decline-n2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('peer-notice-view-n1')));
    await tester.pumpAndSettle();
    expect(notes.read, ['n1']);
    expect(find.text('Support Request Details'), findsOneWidget);
  });

  // Bug audit Care H4 (2026-12-22): Peer Navigators had only the in-app
  // list; nothing checked for new notifications to show on the phone.
  testWidgets('the peer app keeps checking for new notifications',
      (tester) async {
    _phone(tester);
    // The poll runs while the app is in front.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final notes = _FakeNotifications(const []);
    await tester
        .pumpWidget(_host(PeerApp(repo: _FakeRepo(), notifications: notes)));
    await tester.pumpAndSettle();
    final first = notes.unreadChecks;
    await tester.pump(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(notes.unreadChecks, greaterThan(first),
        reason: 'checks again while signed in');
    // Leaving the peer app stops the checks.
    await tester.pumpWidget(const SizedBox());
    final after = notes.unreadChecks;
    await tester.pump(const Duration(minutes: 3));
    expect(notes.unreadChecks, after);
  });

  testWidgets('notifications: empty state', (tester) async {
    _phone(tester);
    await tester.pumpWidget(_host(PeerNotificationsPage(
        repo: _FakeRepo(), notifications: _FakeNotifications(const []))));
    await tester.pumpAndSettle();
    expect(find.text('No notifications yet'), findsOneWidget);
  });

  testWidgets('profile: edit about, manage slots and sign out are there',
      (tester) async {
    _phone(tester);
    final repo = _FakeRepo();
    var managed = false;
    await tester.pumpWidget(_host(Scaffold(
        body: PeerProfileTab(
            repo: repo,
            profile: await repo.profile(),
            onManageSlots: () => managed = true))));
    await tester.pumpAndSettle();
    expect(find.text('My Profile'), findsOneWidget);
    expect(find.text('Approved'), findsOneWidget);
    expect(find.text('Kisumu'), findsOneWidget);
    // Location is picked from Kisumu or Nairobi only.
    await tester.tap(find.byKey(const ValueKey('peer-profile-location')));
    await tester.pumpAndSettle();
    expect(find.byType(RadioListTile<String>), findsNWidgets(2));
    expect(find.byKey(const ValueKey('peer-county-Kisumu')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('peer-county-Nairobi')));
    await tester.pumpAndSettle();
    expect(repo.profileValue.county, 'Nairobi');
    expect(find.text('Nairobi'), findsOneWidget);
    // The facility is required: an empty value is not saved.
    final facilityBefore = repo.profileValue.organization;
    await tester.tap(find.byKey(const ValueKey('peer-profile-organization')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('peer-profile-edit-field')), '   ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Enter your facility or organization.'), findsOneWidget);
    expect(repo.profileValue.organization, facilityBefore);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-profile-edit-about')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('peer-profile-edit-field')), 'I listen.');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('I listen.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('peer-profile-manage-slots')));
    expect(managed, isTrue);
    // Google Play: privacy documents and account deletion inside the app.
    final scroller = find.byType(Scrollable).first;
    final legal = find.byKey(const ValueKey('peer-profile-legal'));
    await tester.scrollUntilVisible(legal, 200, scrollable: scroller);
    await tester.tap(legal);
    await tester.pumpAndSettle();
    expect(find.text('Legal & privacy'), findsOneWidget);
    expect(find.text('Peer Navigator Privacy Notice'), findsOneWidget);
    expect(find.byKey(const ValueKey('care-delete-account')), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final signOut = find.byKey(const ValueKey('peer-sign-out'));
    await tester.scrollUntilVisible(signOut, 200, scrollable: scroller);
    expect(signOut, findsOneWidget);
  });

  // Motion (product owner, 2026-12-24): at rest every screen is as before.
  for (final still in [false, true]) {
    testWidgets(
        'requests: closing the banner leaves no gap'
        '${still ? ' (animations off)' : ''}', (tester) async {
      _phone(tester);
      await tester.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: still),
              child: child!),
          home: Scaffold(
              body: PeerRequestsTab(
                  repo: _FakeRepo(), onSetAvailability: () {}))));
      await tester.pumpAndSettle();
      double gap() =>
          tester.getTopLeft(find.byKey(const ValueKey('peer-request-r1'))).dy -
          tester
              .getBottomLeft(find.byKey(const ValueKey('peer-pill-Pending')))
              .dy;
      final close = find.byKey(const ValueKey('peer-requests-banner-close'));
      expect(gap(), greaterThan(60));
      await tester.tap(close);
      await tester.pump();
      expect(close, findsNothing, reason: 'its text goes at once');
      await tester.pumpAndSettle();
      expect(gap(), moreOrLessEquals(14));
    });
  }

  testWidgets('requests: typing in the search does not replay the entrance',
      (tester) async {
    _phone(tester);
    await tester.pumpWidget(_host(Scaffold(
        body: PeerRequestsTab(repo: _FakeRepo(), onSetAvailability: () {}))));
    await tester.pumpAndSettle();
    // How far below its place the entrance still holds the card.
    double below() => tester
        .widget<Transform>(find
            .descendant(
                of: find
                    .ancestor(
                        of: find.text('Amina M.'),
                        matching: find.byType(Appear))
                    .first,
                matching: find.byType(Transform))
            .first)
        .transform
        .getTranslation()
        .y;
    await tester.tap(find.byKey(const ValueKey('peer-requests-search')));
    await tester.pump();
    expect(below(), 0);
    await tester.enterText(
        find.byKey(const ValueKey('peer-requests-query')), 'amina');
    await tester.pump();
    expect(below(), 0);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peer-pill-All Requests')));
    await tester.pump();
    expect(below(), greaterThan(0), reason: 'another tab comes in as new');
    await tester.pumpAndSettle();
    expect(below(), 0);
  });

  testWidgets(
      'requests: placeholders on the first load; an answered request is not '
      'left on screen while the list reloads', (tester) async {
    _phone(tester);
    final repo = _SlowRepo()..gate = Completer<void>();
    await tester.pumpWidget(_host(
        Scaffold(body: PeerRequestsTab(repo: repo, onSetAvailability: () {}))));
    await tester.pump();
    expect(find.byType(Skeleton), findsOneWidget);
    repo.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(Skeleton), findsNothing);

    repo.gate = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('accept-r1')));
    await tester.pump();
    await tester.pump();
    expect(repo.decisions, ['accept:r1']);
    expect(find.byKey(const ValueKey('accept-r1')), findsNothing);
    expect(find.byType(Skeleton), findsNothing);
    expect(find.byType(SuccessTick), findsOneWidget);
    repo.gate!.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('home: the counts stay while they are refreshed, then change',
      (tester) async {
    _phone(tester);
    final repo = _SlowRepo();
    await tester.pumpWidget(_app(repo));
    await tester.pumpAndSettle();
    Finder pending(String count) => find.descendant(
        of: find.byKey(const ValueKey('peer-kpi-1')),
        matching: find.text(count));
    expect(pending('1'), findsOneWidget);
    repo.items.add(_item('r3', 'PENDING'));
    repo.gate = Completer<void>();
    unawaited(tester
        .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
        .show());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(pending('1'), findsOneWidget);
    repo.gate!.complete();
    await tester.pumpAndSettle();
    expect(pending('2'), findsOneWidget);
    expect(pending('1'), findsNothing);
  });

  testWidgets('chat: only a message that comes in while it is open slides in',
      (tester) async {
    _phone(tester);
    await tester.pumpWidget(_host(PeerChatPage(
        repo: _FakeRepo(),
        chatId: 'c2',
        requestId: 'r2',
        name: 'Neema K.',
        status: 'ACCEPTED')));
    await tester.pumpAndSettle();
    // Opened for the first time, the thread glides in as one piece (product
    // owner, 2026-12-26); its messages have no entrance of their own.
    expect(
        find.ancestor(
            of: find.byType(CustomScrollView), matching: find.byType(Appear)),
        findsOneWidget);
    final inThread = find.descendant(
        of: find.byType(CustomScrollView), matching: find.byType(Appear));
    expect(inThread, findsNothing);
    Finder entrance(String id) => find.ancestor(
        of: find.byKey(ValueKey('peer-message-$id')), matching: inThread);
    expect(entrance('m1'), findsNothing);
    expect(entrance('m2'), findsNothing);
    await tester.enterText(
        find.byKey(const ValueKey('peer-message-input')), 'See you then');
    await tester.tap(find.byKey(const ValueKey('peer-send')));
    await tester.pumpAndSettle();
    expect(entrance('m3'), findsOneWidget);
    expect(entrance('m2'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('sign-up shows the three peer documents and requires agreement',
      (tester) async {
    _phone(tester, height: 4000);
    await tester.pumpWidget(_host(PeerRegistrationPage(repo: _FakeRepo())));
    await tester.pumpAndSettle();
    await _toWork(tester);
    expect(find.text('Peer Navigator Terms'), findsOneWidget);
    expect(find.text('Peer Navigator Privacy Notice'), findsOneWidget);
    expect(
        find.text(
            'Peer Navigator Confidentiality, Conduct & Safeguarding Agreement'),
        findsOneWidget);
  });

  testWidgets(
      'sign-up: each peer document pops up its text with the website links '
      'under it, and no website links sit outside the pop-ups', (tester) async {
    _phone(tester, height: 4000);
    final opened = <String>[];
    await tester.pumpWidget(_host(PeerRegistrationPage(
        repo: _FakeRepo(), onOpenPage: (p) => opened.add(p.path))));
    await tester.pumpAndSettle();
    await _toWork(tester);
    expect(find.textContaining('afyamkononi.app'), findsNothing);
    expect(find.textContaining('By registering you agree'), findsNothing);
    const cases = [
      ('Peer Navigator Terms', ['afyamkononi.app/peer-terms']),
      (
        'Peer Navigator Privacy Notice',
        [
          'afyamkononi.app/peer-navigator-privacy',
          'afyamkononi.app/data-retention'
        ]
      ),
      (
        'Peer Navigator Confidentiality, Conduct & Safeguarding Agreement',
        ['afyamkononi.app/peer-terms#conduct-safeguarding']
      ),
    ];
    for (final (title, urls) in cases) {
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final body =
          find.descendant(of: dialog, matching: find.text('Text of $title'));
      expect(body, findsOneWidget);
      for (final url in urls) {
        final link = find.descendant(of: dialog, matching: find.text(url));
        expect(link, findsOneWidget);
        expect(tester.getTopLeft(link).dy,
            greaterThan(tester.getTopLeft(body).dy));
      }
      await tester
          .tap(find.descendant(of: dialog, matching: find.text(urls.first)));
      await tester.pump();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    }
    expect(opened, [
      '/peer-terms',
      '/peer-navigator-privacy',
      '/peer-terms#conduct-safeguarding'
    ]);
  });

  // Edge cases 2027-01-01, EC-14: documents missing at the start stayed
  // missing, and "try again" never asked for them again.
  testWidgets('sign-up: documents that did not load are asked for again',
      (tester) async {
    _phone(tester, height: 4000);
    final repo = _FakeRepo()..documentsFail = 3;
    await tester.pumpWidget(_host(PeerRegistrationPage(repo: repo)));
    await tester.pumpAndSettle();
    await _toWork(tester);
    expect(find.text('The documents could not be loaded.'), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).onChanged, isNull,
        reason: 'nothing to agree to yet');
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('The documents could not be loaded.'), findsOneWidget);
    await tester.tap(find.text('Register as Peer Navigator').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Check your connection and try again'),
        findsOneWidget);

    // The connection is back: the same button brings them.
    await tester.tap(find.text('Register as Peer Navigator').last);
    await tester.pumpAndSettle();
    expect(find.text('Peer Navigator Terms'), findsOneWidget);
    expect(find.text('The documents could not be loaded.'), findsNothing);
    expect(find.text('Select your location.'), findsOneWidget);
    expect(repo.registrations, isEmpty);
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('every doctor can be found for a referral, in parts',
      (tester) async {
    _phone(tester, height: 2400);
    final repo = _FakeRepo()
      ..doctors = [
        for (var i = 0; i < 60; i++)
          ReferralDoctor(
              id: 'd$i',
              name: 'Dr. Number $i',
              specialty: i == 59 ? 'Dermatology' : 'HIV Care')
      ];
    await tester.pumpWidget(_host(
        PeerReferralFlow(repo: repo, chatId: 'c3', patientName: 'Amina')));
    await tester.pumpAndSettle();
    expect(repo.doctorsAsked, [('', null, 25, 0)]);
    // The last doctor's specialty is offered before they are loaded.
    await tester.ensureVisible(find.text('Dermatology'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dermatology'));
    await tester.pumpAndSettle();
    expect(repo.doctorsAsked.last, ('', 'Dermatology', 25, 0));
    expect(find.byKey(const ValueKey('referral-doctor-d59')), findsOneWidget);
    expect(find.byKey(const ValueKey('referral-doctor-d0')), findsNothing);

    await tester.ensureVisible(find.text('All Doctors'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All Doctors'));
    await tester.pumpAndSettle();
    final last = find.byKey(const ValueKey('referral-doctor-d59'));
    for (var i = 0; i < 40 && last.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -600));
      await tester.pumpAndSettle();
    }
    expect(last, findsOneWidget);
    expect(repo.doctorsAsked.last, ('', null, 25, 50));
  });

  testWidgets('sign-up location offers Kisumu and Nairobi only',
      (tester) async {
    _phone(tester, height: 4000);
    await tester.pumpWidget(_host(PeerRegistrationPage(repo: _FakeRepo())));
    await tester.pumpAndSettle();
    await _toWork(tester);
    await tester.tap(find.text('Select your location (required)'));
    await tester.pumpAndSettle();
    final items = find.byType(DropdownMenuItem<String>);
    expect(
        tester
            .widgetList<DropdownMenuItem<String>>(items)
            .map((i) => i.value)
            .toSet(),
        {'Kisumu', 'Nairobi'});
    expect(find.text('Siaya'), findsNothing);
  });

  testWidgets('sign-up requires a facility, then registers with it',
      (tester) async {
    _phone(tester, height: 4000);
    final repo = _FakeRepo();
    await tester.pumpWidget(_host(PeerRegistrationPage(repo: repo)));
    await tester.pumpAndSettle();
    expect(find.textContaining('(Optional)', findRichText: true), findsNothing);
    await _toWork(tester);
    final fields = find.byType(TextField);
    await tester.tap(find.text('Select your location (required)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nairobi').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.tap(find.text('Register as Peer Navigator').last);
    await tester.pumpAndSettle();
    expect(find.text('Enter your facility or organization.'), findsOneWidget);
    expect(repo.registrations, isEmpty);

    await tester.enterText(fields.at(0), 'Mbagathi Hospital');
    await tester.tap(find.text('Register as Peer Navigator').last);
    await tester.pumpAndSettle();
    expect(repo.registrations, [
      {
        'county': 'Nairobi',
        'organization': 'Mbagathi Hospital',
        // 15 of this month, 2001: what chooseBirthDate chose.
        'date_of_birth': '2001-${'${DateTime.now().month}'.padLeft(2, '0')}-15'
      }
    ]);
  });

  // Product owner (2026-12-23 and 2027-01-02): three screens like the Patient
  // sign-up, the profile picture first. A problem on the account step keeps
  // the form there, and Back from step 3 keeps what was typed.
  testWidgets('sign-up: three screens, and Back keeps what was typed',
      (tester) async {
    _phone(tester, height: 4000);
    await tester.pumpWidget(_host(PeerRegistrationPage(repo: _FakeRepo())));
    await tester.pumpAndSettle();
    expect(find.text('Step 1 of 3'), findsOneWidget);
    expect(find.text("Let's start with your profile picture"), findsOneWidget);
    await skipPhoto(tester);
    expect(find.text('Step 2 of 3'), findsOneWidget);
    expect(find.text("Let's get started"), findsOneWidget);
    expect(find.text('Peer Navigator Terms'), findsNothing);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Enter your full name.'), findsOneWidget);
    await tester.enterText(
        find.widgetWithText(TextField, 'Full name').first, 'coolboy76');
    await tester.ensureVisible(find.text('Continue').last);
    await tester.tap(find.text('Continue').last);
    await tester.pumpAndSettle();
    expect(
        find.text(
            'Use letters for the name, without numbers or signs like @ or _.'),
        findsOneWidget);
    expect(tester.getBottomLeft(find.textContaining('Use letters for')).dy,
        lessThan(tester.getTopLeft(find.byType(AfyaPrimaryButton)).dy),
        reason: 'above the button, where it is seen');
    expect(find.text('Step 2 of 3'), findsOneWidget);

    await _toWork(tester);
    expect(find.text('Step 3 of 3'), findsOneWidget);
    expect(find.text('Almost there!'), findsOneWidget);
    expect(find.text('Peer Navigator Terms'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Step 2 of 3'), findsOneWidget);
    expect(find.text('Neema Kamau'), findsOneWidget);
    expect(
        find.descendant(
            of: birthDateField, matching: find.textContaining(' 2001')),
        findsOneWidget);
  });
}

/// Fills the account step with valid values and opens step 3.
Future<void> _toWork(WidgetTester tester) async {
  await skipPhoto(tester);
  final fields = find.byType(TextField);
  await tester.enterText(fields.at(0), 'Neema Kamau');
  await tester.enterText(fields.at(1), 'neema@example.test');
  await tester.enterText(fields.at(2), '0712345678');
  await chooseBirthDate(tester);
  await tester.enterText(fields.at(4), 'Abcdefg1!');
  await tester.enterText(fields.at(5), 'Abcdefg1!');
  await tester.tap(find.text('Continue'));
  await tester.pumpAndSettle();
}
