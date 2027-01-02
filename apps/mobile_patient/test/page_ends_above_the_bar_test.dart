import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/locale_controller.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/afya_bottom_nav.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_center_page.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_settings_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/blogs/blogs_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/education_topics.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/topic_articles_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_directory_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/module_screens.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_pages.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/accessibility_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/qna/qna_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/qna/qna_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminders_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/vault/vault_repository.dart';
import 'package:provider/provider.dart';

import 'fake_server.dart';
import 'patient_discovery_qna_correction_test.dart' show MemoryTokens, host;
import 'reminders_test.dart' show FakeScheduler, MemoryReminderStore, reminder;

/// Scrolls the page to its end and says where its last card, text, icon or
/// button stops.
Future<double> endOfPage(WidgetTester tester) async {
  final list = find
      .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down)
      .first;
  final position = tester.state<ScrollableState>(list).position;
  // The page is longer than the phone, or this would prove nothing.
  expect(position.maxScrollExtent, greaterThan(0));
  // A list learns its length on the way down.
  for (var i = 0; i < 5; i++) {
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
  }
  final content = find.descendant(
      of: list,
      matching: find.byWidgetPredicate((w) =>
          w is RichText ||
          w is ButtonStyleButton ||
          w is Icon ||
          w is DecoratedBox));
  return [
    for (final e in content.evaluate())
      if (e.renderObject case final RenderBox box when box.hasSize)
        box.localToGlobal(Offset(0, box.size.height)).dy
  ].reduce((a, b) => a > b ? a : b);
}

/// The end of every page with the bottom bar can be scrolled out from under
/// it. The product owner could not reach "Request support" (2026-12-25): the
/// pages asked for the bar's height from outside the frame that knows it, and
/// the earlier test only looked at an example, not at the pages.
void main() {
  // The app's own letters: the test font is wider than any phone shows.
  setUpAll(() => (FontLoader('Plus Jakarta Sans')
        ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
      .load());

  final nav = PatientShellNav(
      openServices: () {},
      openMessages: () {},
      openProfile: () {},
      select: (_) {});
  final start = DateTime.now().toUtc().add(const Duration(days: 1));

  FakeServer server() => FakeServer()
    ..answers.addAll({
      '/peers': {
        'total': 6,
        'county': null,
        'peers': [
          for (var i = 0; i < 6; i++)
            {'id': 'p$i', 'full_name': 'Peer $i', 'county': 'Nairobi'}
        ]
      },
      '/peers/p1/slots': [
        for (var i = 0; i < 4; i++)
          {
            'id': 's$i',
            'start_time': start.add(Duration(hours: i)).toIso8601String(),
            'end_time':
                start.add(Duration(hours: i, minutes: 10)).toIso8601String(),
          }
      ],
      '/peer-requests': const [],
      '/facilities': [
        for (var i = 0; i < 6; i++)
          {
            'id': 'f$i',
            'name': 'Clinic $i',
            'description': 'Youth-friendly HIV testing.',
            'county': 'Siaya',
            'location_text': 'Siaya town',
            'services': const [],
            'youth_friendly': true,
            'opening_hours': const {},
            'status': const {'state': 'OPEN', 'today': 'MON'},
          }
      ],
      '/notifications': [
        for (var i = 0; i < 8; i++)
          {
            'id': 'n$i',
            'user_id': 'me',
            'type': 'SYSTEM',
            'title': 'Notice $i',
            'body': 'Something to know.',
            'created_at':
                start.subtract(const Duration(days: 1)).toIso8601String(),
            'delivery_status': 'SENT',
          }
      ],
      '/notifications/unread-count': const {'unread_count': 0},
      '/notifications/preferences': const {
        'operational_enabled': true,
        'quiet_hours_enabled': true,
      },
      '/articles': const [],
      '/patients/me/qna/questions': const [],
      '/patients/me/documents': const [],
    });

  final pages = <String, Widget Function(FakeServer, FamilyProfilesCubit)>{
    'HIV prevention': (s, _) =>
        EducationHubPage(nav: nav, repo: BlogsRepository(s.api)),
    'a topic': (s, _) => TopicArticlesPage(
        topic: EducationTopic.hivBasics,
        repo: BlogsRepository(s.api),
        nav: nav),
    'HIV support chat': (s, family) => SupportChatPage(
        nav: nav, repo: QnaRepository(s.api), familyProfilesCubit: family),
    'peer open questions': (s, family) => SupportChatPage(
        nav: nav,
        repo: QnaRepository(s.api),
        familyProfilesCubit: family,
        channel: QnaChannel.peer),
    'Peer Navigator': (s, _) => PeerNavigatorPage(
        nav: nav,
        repo: PatientPeerRepository(s.api),
        bookingRepo: BookingRepository(s.api)),
    'choose a peer': (s, _) => PeerNavigatorListPage(
        repo: PatientPeerRepository(s.api),
        nav: nav,
        bookingRepo: BookingRepository(s.api)),
    'book peer support': (s, _) => BookPeerSupportPage(
        repo: PatientPeerRepository(s.api),
        bookingRepo: BookingRepository(s.api),
        nav: nav,
        peer: const PeerNavigatorDto(
            id: 'p1', fullName: 'Joy Atieno', county: 'Nairobi')),
    'peer request sent': (s, _) => PeerRequestSentPage(
        nav: nav,
        request: PatientPeerRequestDto(
            id: 'r1',
            peerId: 'p1',
            peerName: 'Joy Atieno',
            start: start,
            end: start.add(const Duration(minutes: 10)),
            supportType: 'CHAT',
            topic: 'Staying on track',
            status: 'PENDING'),
        peerName: 'Joy Atieno'),
    'Health Records': (s, family) => HealthRecordsHubPage(
        nav: nav, repo: VaultRepository(s.api), familyProfilesCubit: family),
    'video consultation': (s, _) =>
        VideoConsultationPage(nav: nav, onFindDoctor: (_) {}, onHistory: () {}),
    'Privacy & Security': (s, _) => PrivacySecurityPage(nav: nav),
    'Facilities': (s, _) =>
        FacilityDirectoryPage(repo: FacilityRepository(s.api), nav: nav),
    'Reminders': (s, _) {
      final store = MemoryReminderStore()
        ..data['u'] = [
          for (var i = 0; i < 6; i++)
            reminder('r$i', DateTime.now().add(Duration(days: i + 1)))
        ];
      return RemindersPage(
          nav: nav, userId: 'u', store: store, scheduler: FakeScheduler());
    },
  };

  for (final MapEntry(key: name, value: page) in pages.entries) {
    for (final language in ['en', 'sw']) {
      testWidgets('$name ($language)', (tester) async {
        tester.view.physicalSize = const Size(360, 480);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        addTearDown(tester.view.reset);
        final s = server();
        final family = FamilyProfilesCubit(FamilyProfilesRepository(s.api));
        addTearDown(family.close);
        final home = HomeCubit(HomeRepository(s.api));
        addTearDown(home.close);
        await tester.pumpWidget(BlocProvider.value(
            value: home, child: host(page(s, family), language: language)));
        await tester.pumpAndSettle();

        final end = await endOfPage(tester);
        expect(
            end,
            lessThanOrEqualTo(
                tester.getRect(find.byType(PatientBottomNav)).top),
            reason: 'The end of the page stays under the bar.');
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('no word of the support types breaks in two', (tester) async {
    tester.view.physicalSize = const Size(360, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = server();
    await tester.pumpWidget(host(
        BookPeerSupportPage(
            repo: PatientPeerRepository(s.api),
            bookingRepo: BookingRepository(s.api),
            nav: nav,
            peer: const PeerNavigatorDto(
                id: 'p1', fullName: 'Joy Atieno', county: 'Nairobi')),
        language: 'sw'));
    await tester.pumpAndSettle();
    for (final (type, label) in const [
      ('CHAT', 'Msaada kwa Mazungumzo'),
      ('CALL', 'Msaada kwa Sauti/Video'),
    ]) {
      await tester.tap(find.byKey(ValueKey('support-$type')));
      await tester.pumpAndSettle();
      final words = tester.renderObject<RenderParagraph>(find.descendant(
          of: find.text(label), matching: find.byType(RichText)));
      expect(words.getMinIntrinsicWidth(double.infinity),
          lessThanOrEqualTo(words.size.width));
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  /// Pages without the bar end above Android's own buttons.
  final plain = <String, Widget Function(FakeServer)>{
    'Notifications': (s) => NotificationCenterPage(
        cubit: NotificationCubit(NotificationRepository(s.api))),
    'notification settings': (s) => ChangeNotifierProvider(
        create: (_) => LocaleController(MemoryTokens()),
        child: NotificationSettingsPage(repo: NotificationRepository(s.api))),
    'accessibility': (_) => const AccessibilityPage(),
  };
  for (final MapEntry(key: name, value: page) in plain.entries) {
    testWidgets('without the bar: $name', (tester) async {
      tester.view.physicalSize = const Size(360, 400);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
      addTearDown(tester.view.reset);
      final s = server();
      await tester.pumpWidget(host(page(s)));
      await tester.pumpAndSettle();
      final end = await endOfPage(tester);
      expect(end, lessThanOrEqualTo(400 - 48));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
