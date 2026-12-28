import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/l10n/doctor_locale.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/network/screen_refresh.dart';
import 'package:hellodoctor_mobile/core/theme/care_theme.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/time/kenya_time.dart';
import 'package:hellodoctor_mobile/core/widgets/pill_bottom_nav.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/articles_page.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/home/consultation_pages.dart';
import 'package:hellodoctor_mobile/features/home/home_pages.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_center_page.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_pages.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';
import 'package:hellodoctor_mobile/features/settings/notification_settings_page.dart';
import 'package:hellodoctor_mobile/features/settings/settings_pages.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

import 'fake_server.dart';

class _Store implements TokenStore {
  final _values = <String, String>{};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async => _values[key] = value;
  @override
  Future<void> delete(String key) async => _values.remove(key);
  @override
  Future<void> clear() async => _values.clear();
}

/// The end of every page can be scrolled out from under the bottom bar, and
/// from under Android's own buttons on pages without the bar (product owner,
/// 2026-12-25: the last controls could not be reached).
const _screen = Size(360, 640), _buttons = 48.0;

String _today(int h, int m) {
  final now = kenyaTime(DateTime.now());
  return DateTime.utc(now.year, now.month, now.day, h - 3, m).toIso8601String();
}

/// Always ahead: an unanswered request closes when its time comes.
String _ahead(int hours, [int minutes = 0]) => DateTime.now()
    .toUtc()
    .add(Duration(hours: hours, minutes: minutes))
    .toIso8601String();

String _part(Map<String, Object> m) =>
    base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');

FakeServer _doctorServer() => FakeServer()
  ..answers.addAll({
    '/doctor/profile': const {
      'user_id': 'sample-doctor-user',
      'full_name': 'Dr. Grace Otieno',
      'license_number': 'A12345',
      'primary_specialty': 'General Practice',
      'professional_verification_status': 'VERIFIED',
      'qualifications': ['MBChB'],
    },
    '/doctor/duty': const {'is_on_duty': true},
    '/doctor/appointments': [
      for (var i = 0; i < 8; i++)
        {
          'id': 'a$i',
          'appointment_number': 'AFY-$i',
          'patient_id': 'p$i',
          'patient_display_name': 'Patient $i',
          'modality': i.isEven ? 'VIDEO' : 'CHAT',
          'status': i < 4 ? 'COMPLETED' : 'CONFIRMED',
          'start_time': _today(9 + i, 0),
          'end_time': _today(9 + i, 10),
          if (i < 4) 'completed_at': _today(9 + i, 9),
          if (i < 4) 'clinical_outcome': 'COMPLETED_NO_RX',
          'chief_complaint': 'General health check',
          'conversation_id': 'c$i',
          'chat_expires_at': _today(20, 0),
          'queue_actionable': i >= 4,
        }
    ],
    '/doctor/slots': [
      for (var i = 0; i < 8; i++)
        {
          'id': 's$i',
          'status': 'AVAILABLE',
          'bookable': true,
          'start_time': _today(9 + i, 30),
          'end_time': _today(9 + i, 40),
        }
    ],
    '/doctor/qna/questions': [
      for (var i = 0; i < 5; i++)
        {
          'id': 'q$i',
          'question_text': 'How often should I get tested?',
          'status': 'OPEN',
          'category': 'General',
          'created_at': _today(1, i),
        }
    ],
    '/doctor/chats': [
      for (var i = 0; i < 8; i++)
        {
          'id': 'c$i',
          'appointment_id': 'a$i',
          'patient_id': 'p$i',
          'patient_display_name': 'Patient $i',
          'last_message_at': _today(9, i),
          'expires_at':
              DateTime.now().add(const Duration(hours: 5)).toIso8601String(),
          'is_locked': false,
          'modality': 'CHAT',
        }
    ],
    '/doctor/appointments/a6/summary': {
      'chief_complaint': 'General health check',
      'clinical_notes': 'I would like advice on staying active. ' * 12,
      'documents': const <Object>[],
      'prescriptions': const <Object>[],
    },
    '/doctor/articles': const [],
    '/notifications': _notices,
    '/notifications/unread-count': const {'unread_count': 0},
  });

final _notices = [
  for (var i = 0; i < 8; i++)
    {
      'id': 'n$i',
      'user_id': 'me',
      'type': 'SYSTEM',
      'title': 'Notice $i',
      'body': 'Something to know.',
      'created_at': _today(1, i),
      'delivery_status': 'SENT',
    }
];

FakeServer _peerServer() => FakeServer(tokens: {
      'access_token': '${_part({'alg': 'none'})}.'
          '${_part({'role': 'PEER', 'user_id': 'me'})}.x'
    })
      ..answers.addAll({
        '/peer/profile': const {
          'id': 'peer-1',
          'full_name': 'Grace Wanjiku',
          'county': 'Kisumu',
          'approval_status': 'APPROVED',
        },
        '/peer/requests': [
          for (var i = 0; i < 8; i++)
            {
              'id': 'r$i',
              'patient_display_name': 'Patient $i',
              'patient_age_range': '20-24',
              'start_time': _ahead(1 + i),
              'end_time': _ahead(1 + i, 10),
              'support_type': 'CHAT',
              'topic': 'Staying on track',
              'status': 'PENDING',
            }
        ],
        '/peer-chats': [
          for (var i = 0; i < 8; i++)
            {
              'id': 'c$i',
              'request_id': 'r$i',
              'counterpart_name': 'Patient $i',
              'support_type': 'CHAT',
              'request_status': 'ACCEPTED',
              'start_time': _today(9, 0),
              'last_message': 'Hello',
              'last_message_at': _today(9, i),
              'unread_count': 0,
            }
        ],
        '/peer/slots': const [],
        '/peer/qna/questions': [
          for (var i = 0; i < 5; i++)
            {
              'id': 'q$i',
              'question_text': 'How do you remember your medicine?',
              'status': 'OPEN',
              'created_at': _today(1, i),
            }
        ],
        '/notifications': _notices,
        '/notifications/unread-count': const {'unread_count': 0},
      });

Future<ApiClient> _open(WidgetTester tester, {required bool peer}) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 24, bottom: _buttons);
  tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: _buttons);
  addTearDown(tester.view.reset);
  final server = peer ? _peerServer() : _doctorServer();
  final api = server.api;
  final appearance = CareThemeController(_Store());
  await tester.pumpWidget(CareThemeScope(
      controller: appearance,
      child: DoctorLocaleScope(
          controller: DoctorLocaleController(_Store()),
          child: MultiBlocProvider(
              providers: [
                BlocProvider<AuthCubit>(create: (_) => AuthCubit(api)),
                BlocProvider<DoctorCubit>(
                    create: (_) => DoctorCubit(DoctorRepository(api))),
                BlocProvider<NotificationCubit>(
                    create: (_) =>
                        NotificationCubit(NotificationRepository(api))),
              ],
              child: MaterialApp(
                  theme:
                      peer ? DoctorTokens.theme() : DoctorTokens.doctorTheme(),
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  navigatorObservers: [screenRouteObserver],
                  home: peer
                      ? PeerApp(repo: PeerRepository(api))
                      : const DoctorShell())))));
  await _settle(tester);
  return api;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Scrolls the longest list on the page to its end and says where its last
/// card, text, icon or button stops. Null when the page fits without scrolling.
Future<double?> _end(WidgetTester tester) async {
  final lists = find
      .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down)
      .hitTestable(at: Alignment.topCenter);
  Element? longest;
  var most = 0.0;
  for (final e in lists.evaluate()) {
    final p = ((e as StatefulElement).state as ScrollableState).position;
    if (p.hasContentDimensions && p.maxScrollExtent > most) {
      most = p.maxScrollExtent;
      longest = e;
    }
  }
  if (longest == null) return null;
  final state = (longest as StatefulElement).state as ScrollableState;
  // A list learns its length on the way down.
  for (var i = 0; i < 6; i++) {
    state.position.jumpTo(state.position.maxScrollExtent);
    await tester.pump(const Duration(milliseconds: 100));
  }
  await _settle(tester);
  return [
    for (final e in find
        .descendant(
            of: find.byElementPredicate((e) => e == longest),
            matching: find.byWidgetPredicate((w) =>
                w is RichText ||
                w is ButtonStyleButton ||
                w is Icon ||
                w is DecoratedBox))
        .evaluate())
      if (e.renderObject case final RenderBox box
          when box.hasSize && box.size.height > 0)
        box.localToGlobal(Offset(0, box.size.height)).dy
  ].reduce((a, b) => a > b ? a : b);
}

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(minutes: 2));
}

void main() {
  // The app's own letters: the test font is wider than any phone shows.
  setUpAll(() => (FontLoader('Plus Jakarta Sans')
        ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
      .load());

  for (final (peer, tabs) in const [
    (false, ['Home', 'Appointments', 'Chats', 'History', 'More']),
    (true, ['Home', 'Requests', 'Schedule', 'Chats', 'Profile']),
  ]) {
    for (final (i, tab) in tabs.indexed) {
      testWidgets('${peer ? 'peer' : 'doctor'} tab: $tab', (tester) async {
        await _open(tester, peer: peer);
        final bar = find.byType(PillBottomNav);
        await tester.tap(
            find.descendant(of: bar, matching: find.byType(Tooltip)).at(i));
        await _settle(tester);
        // The page slides behind the bar instead of stopping above it.
        expect(
            find
                .byWidgetPredicate((w) =>
                    w is Scrollable && w.axisDirection == AxisDirection.down)
                .evaluate()
                .map((e) => tester.getRect(find.byWidget(e.widget)).bottom),
            contains(_screen.height));
        final end = await _end(tester);
        expect(end, isNotNull, reason: 'Nothing to scroll proves nothing.');
        expect(end, lessThanOrEqualTo(tester.getRect(bar).top));
        await _finish(tester);
      });
    }
  }

  final pages = <String, (bool, Widget Function(ApiClient))>{
    'the schedule': (false, (_) => const SchedulePage()),
    'Notifications': (false, (_) => const NotificationCenterPage()),
    'open questions': (false, (_) => const QnaPage()),
    'Prescriptions': (false, (_) => const ScannerPage()),
    'patient details': (
      false,
      (_) => const PatientDetailsPage(appointmentId: 'a6')
    ),
    'the waiting room': (
      false,
      (_) => const WaitingRoomPage(appointmentId: 'a6')
    ),
    'past consultations': (false, (_) => const ConsultationHistoryPage()),
    'My Profile': (false, (_) => const MyProfilePage()),
    'My Articles': (false, (api) => DoctorArticlesPage(api: api)),
    'notification settings': (false, (_) => const NotificationSettingsPage()),
    'Security': (false, (_) => const SecuritySettingsPage()),
    'peer Notifications': (
      true,
      (api) => PeerNotificationsPage(
          repo: PeerRepository(api), notifications: NotificationRepository(api))
    ),
    'peer open questions': (
      true,
      (api) => PeerQuestionsPage(repo: PeerRepository(api))
    ),
  };
  for (final MapEntry(key: name, value: (peer, page)) in pages.entries) {
    testWidgets('page: $name', (tester) async {
      final api = await _open(tester, peer: peer);
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(MaterialPageRoute<void>(builder: (_) => page(api)));
      await _settle(tester);
      final end = await _end(tester);
      debugPrint('$name ends at $end');
      if (end != null) {
        expect(end, lessThanOrEqualTo(_screen.height - _buttons));
      }
      expect(tester.takeException(), isNull);
      await _finish(tester);
    });
  }
}
