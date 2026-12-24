// Renders the Care app pictures (Doctor and Peer Navigator) used on
// https://afyamkononi.app (apps/afyamkononi-website/assets/app/doctor-*.png,
// peer-*.png and the three-phone mockup). The real signed-in shells and
// screens are pumped with invented sample content answered in-process:
// nothing reaches a server.
//
// Does nothing in a normal test run. .github/workflows/website-screenshots.yml
// sets:
//   WEBSITE_SHOTS   output folder
//   WEBSITE_FONTS   folder holding the fallback fonts Android itself uses
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/home/home_pages.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile/features/peer/peer_pages.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

final _out = Platform.environment['WEBSITE_SHOTS'];
final _fonts = Platform.environment['WEBSITE_FONTS'];

/// Android falls back to these for glyphs Plus Jakarta Sans does not have.
const _fallback = {
  'Noto Color Emoji': 'NotoColorEmoji.ttf',
  'Noto Sans Symbols': 'NotoSansSymbols-Regular.ttf',
  'Noto Sans Symbols 2': 'NotoSansSymbols2-Regular.ttf',
};

class _MemoryTokenStore implements TokenStore {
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

/// Today at [h]:[m] in Kenya, as the server sends it.
String _today(int h, int m) {
  final now = kenyaTime(DateTime.now());
  return DateTime.utc(now.year, now.month, now.day, h - 3, m).toIso8601String();
}

String _ago(Duration d) => DateTime.now().toUtc().subtract(d).toIso8601String();

// ---------------------------------------------------------------------------
// Doctor sample day. Invented people; no diagnosis, HIV status or treatment is
// attached to any name.
// ---------------------------------------------------------------------------

const _doctor = {
  'user_id': 'sample-doctor-user',
  'full_name': 'Dr. Grace Otieno',
  'license_number': 'A12345',
  'current_hospital': 'Sample Clinic',
  'primary_specialty': 'General Practice',
  'professional_verification_status': 'VERIFIED',
  'license_authority': 'KMPDC',
  'license_country': 'KE',
  'qualifications': ['MBChB'],
};

/// (id, name, video or chat, start hour, start minute)
const _bookings = [
  ('101', 'Faith Achieng', 'VIDEO', 9, 30),
  ('102', 'Amina Wanjiru', 'VIDEO', 10, 10),
  ('103', 'Peter Kamau', 'CHAT', 10, 30),
  ('104', 'Brian Mwangi', 'VIDEO', 14, 0),
];

List<Map<String, Object?>> _queue() => [
      for (final (id, name, modality, h, m) in _bookings)
        {
          'id': id,
          'appointment_number': 'AFY-$id',
          'patient_id': 'patient-$id',
          'patient_display_name': name,
          'modality': modality,
          'status': id == '101' ? 'COMPLETED' : 'CONFIRMED',
          'start_time': _today(h, m),
          'end_time': _today(h, m + 10),
          if (id == '101') 'completed_at': _today(h, m + 9),
          if (id == '101') 'clinical_outcome': 'COMPLETED_NO_RX',
          'chief_complaint': 'General health check',
          'conversation_id': 'chat-$id',
          'chat_expires_at': _today(h + 6, m),
          'chat_locked': id == '101',
          'queue_actionable': id != '101',
        },
    ];

List<Map<String, Object?>> _slots() => [
      for (final (id, name, _, h, m) in _bookings)
        {
          'id': 'slot-$id',
          'status': 'BOOKED',
          'bookable': false,
          'start_time': _today(h, m),
          'end_time': _today(h, m + 10),
          'appointment_id': id,
          'patient_display_name': name,
        },
      for (final (h, m, status) in const [
        (10, 20, 'AVAILABLE'),
        (10, 40, 'AVAILABLE'),
        (11, 0, 'AVAILABLE'),
        (12, 0, 'BLOCKED'),
      ])
        {
          'id': 'slot-$h-$m',
          'status': status,
          'bookable': status == 'AVAILABLE',
          'start_time': _today(h, m),
          'end_time': _today(h, m + 10),
        },
    ];

/// Anonymous community questions: they never carry a name.
List<Map<String, Object?>> _questions() => [
      {
        'id': 'q1',
        'question_text': 'Is it safe to take PrEP every day?',
        'status': 'OPEN',
        'category': 'General',
        'created_at': _ago(const Duration(hours: 1)),
      },
      {
        'id': 'q2',
        'question_text': 'How often should I get tested for HIV?',
        'status': 'OPEN',
        'category': 'General',
        'created_at': _ago(const Duration(hours: 3)),
      },
    ];

Object? _doctorRead(String path) => switch (path) {
      '/doctor/profile' => _doctor,
      '/doctor/duty' => const {'is_on_duty': true},
      '/doctor/appointments' => _queue(),
      '/doctor/slots' => _slots(),
      '/doctor/qna/questions' => _questions(),
      '/notifications/unread-count' => const {'unread_count': 0},
      _ when path.endsWith('/summary') => const {
          'chief_complaint': 'General health check',
          'clinical_notes':
              'I would like advice on eating well and staying active.',
          'documents': <Object>[],
          'prescriptions': <Object>[],
        },
      _ => null,
    };

// ---------------------------------------------------------------------------
// Peer Navigator sample day. A peer sees a first name and initial only.
// ---------------------------------------------------------------------------

Map<String, Object?> _request(String id, String name, String age, int h, int m,
        String type, String topic, String status) =>
    {
      'id': id,
      'patient_display_name': name,
      'patient_age_range': age,
      'start_time': _today(h, m),
      'end_time': _today(h, m + 10),
      'support_type': type,
      'topic': topic,
      'status': status,
      'conversation_id': status == 'ACCEPTED' ? 'peer-chat-1' : null,
    };

List<Map<String, Object?>> _peerRequests() => [
      _request('r1', 'Amina M.', '20-24', 11, 0, 'CHAT',
          'Staying on track with my health goals', 'PENDING'),
      _request('r2', 'Peter K.', '25-29', 14, 30, 'CALL',
          'Follow-up and motivation', 'PENDING'),
      _request('r3', 'Neema K.', '20-24', 10, 20, 'CHAT',
          'Building a daily routine', 'ACCEPTED'),
    ];

List<Map<String, Object?>> _peerMessages() => [
      for (final (id, sender, text, minute) in const [
        (
          'm1',
          'patient',
          "Hi! Thanks for accepting my request. I'd like to talk about staying on track with my health goals.",
          48
        ),
        (
          'm2',
          'me',
          "Hi! I'm glad you reached out. Let's talk about what's working for you and where you might need some support.",
          51
        ),
        (
          'm3',
          'patient',
          'That would be great. I sometimes find it hard to stay consistent.',
          55
        ),
      ])
        {
          'id': id,
          'conversation_id': 'peer-chat-1',
          'sender_id': sender,
          'content': text,
          'is_read': true,
          'sent_at': _today(9, minute),
          'attachment': null,
        },
    ];

Object? _peerRead(String path) => switch (path) {
      '/peer/profile' => const {
          'id': 'peer-1',
          'full_name': 'Grace Wanjiku',
          'county': 'Kisumu',
          'approval_status': 'APPROVED',
        },
      '/peer/requests' => _peerRequests(),
      '/peer-chats' => [
          {
            'id': 'peer-chat-1',
            'request_id': 'r3',
            'counterpart_name': 'Neema K.',
            'support_type': 'CHAT',
            'request_status': 'ACCEPTED',
            'start_time': _today(10, 20),
            'last_message':
                'That would be great. I sometimes find it hard to stay consistent.',
            'last_message_at': _today(9, 55),
            'unread_count': 1,
          },
        ],
      '/peer-chats/peer-chat-1/messages' => _peerMessages(),
      '/notifications/unread-count' => const {'unread_count': 1},
      _ => null,
    };

class _SampleAdapter implements HttpClientAdapter {
  _SampleAdapter(this.read);
  final Object? Function(String path) read;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final path = options.uri.path.replaceFirst('/api/v1', '');
    // No photos: avatars show initials, never a person's picture.
    if (path.endsWith('photo')) return _json(404, const {});
    // Lists page back until a page is empty.
    final paged = options.uri.queryParameters.keys
        .any((k) => k.startsWith('before') || k.startsWith('after'));
    final body = options.method != 'GET'
        ? const {}
        : (paged ? null : read(path)) ?? const <Object>[];
    return _json(200, {'success': true, 'data': body});
  }

  ResponseBody _json(int status, Object body) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      });

  @override
  void close({bool force = false}) {}
}

/// The signed-in Care app as lib/app.dart builds it, in the light theme.
Future<Widget> _app({required bool peer}) async {
  final store = _MemoryTokenStore();
  if (peer) {
    // Unsigned and used only to tell the peer's own messages apart.
    String part(Map<String, Object> m) =>
        base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
    await store.write(
        'access_token',
        '${part({'alg': 'none'})}.'
            '${part({'role': 'PEER', 'user_id': 'me'})}.sample');
  }
  final api = ApiClient(
      dio: Dio(BaseOptions(baseUrl: 'http://sample.invalid/api/v1'))
        ..httpClientAdapter = _SampleAdapter(peer ? _peerRead : _doctorRead),
      tokenStore: store);
  addTearDown(api.dispose);
  final appearance = CareThemeController(store);
  await appearance.choose(CareThemeChoice.light);
  // As lib/app.dart: the frosted page is the Doctor's only.
  final theme = peer ? DoctorTokens.theme() : DoctorTokens.doctorTheme();
  return CareThemeScope(
      controller: appearance,
      child: DoctorLocaleScope(
          controller: DoctorLocaleController(store),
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
                  debugShowCheckedModeBanner: false,
                  theme: theme.copyWith(
                      textTheme: theme.textTheme
                          .apply(fontFamilyFallback: _fallback.keys.toList())),
                  locale: const Locale('en'),
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  navigatorObservers: [screenRouteObserver],
                  home: peer
                      ? PeerApp(repo: PeerRepository(api))
                      : const DoctorShell()))));
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  for (final element in find.byType(Image).evaluate().toList()) {
    final image = (element.widget as Image).image;
    await tester.runAsync(() => precacheImage(image, element));
  }
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  await _settle(tester);
  final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
  final bytes = await tester.runAsync(() async {
    final image = await layer.toImage(Offset.zero & tester.view.physicalSize);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  File('$_out/$name.png').writeAsBytesSync(bytes!);
}

/// Shows the app on a phone screen of [pixels] at [width] logical pixels.
/// [top] and [bottom] are the phone's own status-bar and gesture areas, left
/// empty here.
Future<void> _open(WidgetTester tester, Size pixels, double width,
    {required bool peer, required double top, required double bottom}) async {
  final dpr = pixels.width / width;
  tester.view.physicalSize = pixels;
  tester.view.devicePixelRatio = dpr;
  tester.view.padding = FakeViewPadding(top: top * dpr, bottom: bottom * dpr);
  tester.view.viewPadding =
      FakeViewPadding(top: top * dpr, bottom: bottom * dpr);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(await _app(peer: peer));
}

Future<void> _tab(WidgetTester tester, int index) async {
  await tester.tap(find
      .descendant(
          of: find.byType(PillBottomNav), matching: find.byType(Tooltip))
      .at(index));
  await _settle(tester);
}

Future<void> _back(WidgetTester tester) async {
  tester.state<NavigatorState>(find.byType(Navigator).first).pop();
  await _settle(tester);
}

/// Unmounts the app and lets its pending requests and timers finish.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 2));
}

/// Tests draw flat shadows by default; the pictures need the real ones.
Future<void> _withShadows(Future<void> Function() body) async {
  debugDisableShadows = false;
  try {
    await body();
  } finally {
    debugDisableShadows = true;
  }
}

void main() {
  const phone = Size(1080, 2400);
  const mockup = Size(840, 2068);

  setUpAll(() async {
    if (_out == null) return;
    Directory(_out!).createSync(recursive: true);
    Future<void> load(String family, Future<ByteData> data) =>
        (FontLoader(family)..addFont(data)).load();
    await load('Plus Jakarta Sans',
        rootBundle.load('assets/fonts/PlusJakartaSans.ttf'));
    await load(
        'MaterialIcons', rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    for (final MapEntry(key: family, value: file) in _fallback.entries) {
      await load(
          family,
          File('$_fonts/$file')
              .readAsBytes()
              .then((b) => ByteData.sublistView(b)));
    }
  });

  testWidgets('Doctor website screens', (tester) async {
    await _withShadows(() async {
      await _open(tester, phone, 411, peer: false, top: 28, bottom: 16);
      await _shot(tester, 'doctor-01-home');
      await tester.tap(find.text('Open questions'));
      await _shot(tester, 'doctor-05-qna');
      await _back(tester);
      await _tab(tester, 1);
      await _shot(tester, 'doctor-02-appointments');
      await tester.tap(find.widgetWithText(AppointmentRow, 'Amina Wanjiru'));
      await _shot(tester, 'doctor-03-patient-details');
      await _back(tester);
      await tester.tap(find.byTooltip('Schedule'));
      await _shot(tester, 'doctor-04-availability');
      await _finish(tester);
    });
  }, skip: _out == null);

  testWidgets('Peer Navigator website screens', (tester) async {
    await _withShadows(() async {
      await _open(tester, phone, 411, peer: true, top: 28, bottom: 16);
      await _shot(tester, 'peer-01-home');
      await _tab(tester, 1);
      await _shot(tester, 'peer-02-requests');
      await _tab(tester, 2);
      // Tomorrow: this morning's default hours are already past.
      await tester.tap(find.text('Tue'));
      await _shot(tester, 'peer-03-schedule');
      await _tab(tester, 3);
      await tester.tap(find.byKey(const ValueKey('peer-chat-peer-chat-1')));
      await _shot(tester, 'peer-04-chat');
      await _finish(tester);
    });
  }, skip: _out == null);

  testWidgets('Care Homes for the three-phone mockup', (tester) async {
    await _withShadows(() async {
      for (final (peer, name) in const [
        (false, 'mockup-doctor'),
        (true, 'mockup-peer'),
      ]) {
        await _open(tester, mockup, 393, peer: peer, top: 56, bottom: 16);
        await _shot(tester, name);
        await _finish(tester);
      }
    });
  }, skip: _out == null);
}
