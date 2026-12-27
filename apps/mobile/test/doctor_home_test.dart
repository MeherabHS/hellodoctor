import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/app.dart';
import 'package:hellodoctor_mobile/core/l10n/doctor_locale.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/network/screen_refresh.dart';
import 'package:hellodoctor_mobile/core/theme/care_glass.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/glass.dart';
import 'package:hellodoctor_mobile/core/widgets/kenyan_ring.dart';
import 'package:hellodoctor_mobile/core/widgets/pill_bottom_nav.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/features/home/home_pages.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile/features/notifications/notification_repository.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

import 'fake_server.dart';

/// Pictures of the screen go here when set.
final _out = Platform.environment['SNAPSHOT_DIR'];

class _NoStore implements TokenStore {
  const _NoStore();
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

/// The doctor's Home as the product owner chose it on 2026-12-26: four
/// numbers told apart by colour, My Appointments in green, and the app's own
/// pictures, all the same size.
void main() {
  setUpAll(() async {
    await (FontLoader('Plus Jakarta Sans')
          ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  Map<String, Object?> visit(String id, String status, Duration from) => {
        'id': id,
        'appointment_number': 'AFY-$id',
        'patient_id': 'p-$id',
        'patient_display_name': 'Patient $id',
        'modality': 'CHAT',
        'status': status,
        'start_time': DateTime.now().toUtc().add(from).toIso8601String(),
        'end_time': DateTime.now()
            .toUtc()
            .add(from + const Duration(minutes: 10))
            .toIso8601String(),
      };

  Future<void> open(WidgetTester tester,
      {required Size size, double scale = 1, bool dark = false}) async {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 56, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 56, bottom: 48);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final server = FakeServer()
      ..answers.addAll({
        '/doctor/profile': const {
          'user_id': 'me',
          'full_name': 'Dr. Grace Otieno',
          'license_number': 'A12345',
          'primary_specialty': 'General Practice',
          'professional_verification_status': 'VERIFIED',
          'qualifications': ['MBChB'],
        },
        '/doctor/duty': const {'is_on_duty': true},
        '/doctor/appointments': [
          visit('1', 'IN_CONSULTATION', Duration.zero),
          visit('2', 'CONFIRMED', const Duration(days: 1)),
          visit('3', 'CONFIRMED', const Duration(days: 2)),
          visit('4', 'CONFIRMED', const Duration(days: 3)),
        ],
        '/doctor/slots': const [],
        '/doctor/qna/questions': [
          for (final id in ['q1', 'q2'])
            {
              'id': id,
              'question_text': 'Is it safe to take PrEP every day?',
              'status': 'OPEN',
              'category': 'General',
              'created_at': '2026-12-26T09:00:00Z',
            }
        ],
        '/doctor/articles': const [],
        '/doctor/chats': const [],
        '/chat/unread': const {
          'conversations': [
            {
              'conversation_id': 'c1',
              'appointment_id': 'a-c1',
              'unread_count': 2
            }
          ]
        },
        '/notifications': const [],
        '/notifications/unread-count': const {'unread_count': 0},
      });
    final api = server.api;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    });
    await tester.pumpWidget(DoctorLocaleScope(
        controller: DoctorLocaleController(const _NoStore()),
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
                theme: dark
                    ? DoctorTokens.doctorDarkTheme()
                    : DoctorTokens.doctorTheme(),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                navigatorObservers: [screenRouteObserver],
                home: const DoctorShell()))));
    Future<void> wait() async {
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await wait();
    for (final element in find.byType(Image).evaluate().toList()) {
      final image = (element.widget as Image).image;
      await tester.runAsync(() => precacheImage(image, element));
    }
    await wait();
  }

  Future<void> picture(WidgetTester tester, String name) async {
    if (_out == null) return;
    final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
    final bytes = await tester.runAsync(() async {
      final image = await layer.toImage(Offset.zero & tester.view.physicalSize);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return data!.buffer.asUint8List();
    });
    File('$_out/$name.png').writeAsBytesSync(bytes!);
    // Requests that went on meanwhile finish.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  final home = find.byType(HomePage);
  Finder inHome(Finder finder) => find.descendant(of: home, matching: finder);

  for (final (name, size, scale, dark) in [
    ('light', const Size(411, 1000), 1.0, false),
    ('dark', const Size(411, 1000), 1.0, true),
    ('small', const Size(320, 1000), 1.0, false),
    ('large-text', const Size(360, 1600), 2.0, false),
  ]) {
    testWidgets('doctor Home, $name', (tester) async {
      debugDisableShadows = false;
      try {
        await open(tester, size: size, scale: scale, dark: dark);
        await picture(tester, 'doctor-home-$name');
      } finally {
        debugDisableShadows = true;
      }
      expect(tester.takeException(), isNull);

      // Four numbers, each on its own colour.
      final numbers = {
        for (final label in ['Today', 'Upcoming', 'In Progress', 'Completed'])
          label: tester.widget<GlassCard>(find
              .ancestor(
                  of: inHome(find.text(label)),
                  matching: find.byType(GlassCard))
              .first)
      };
      expect(numbers.values.map((c) => c.tint).toSet(), hasLength(4));
      expect(numbers.values.map((c) => c.line).toSet(), hasLength(4));
      // And of one size.
      expect({
        for (final card in numbers.values)
          tester.getSize(find.byWidget(card)).height.round()
      }, hasLength(1));

      // The words read on every one of them, ring included.
      final context = tester.element(home);
      final glass = context.glass;
      double contrast(Color a, Color b) {
        final x = a.computeLuminance(), y = b.computeLuminance();
        return ((x > y ? x : y) + .05) / ((x > y ? y : x) + .05);
      }

      for (final MapEntry(key: label, value: card) in numbers.entries) {
        final base = Color.alphaBlend(card.tint!, glass.card);
        final behind = Color.alphaBlend(glass.ring, glass.page);
        for (final face in [
          Color.alphaBlend(base, behind),
          Color.alphaBlend(Color.alphaBlend(glass.cardHighlight, base), behind),
        ]) {
          final ink = tester.widget<Text>(inHome(find.text(label))).style!;
          expect(contrast(ink.color!, face), greaterThanOrEqualTo(7),
              reason: label);
        }
      }

      // One size for every picture.
      final pictures = inHome(find.byType(CareTileArt));
      expect(pictures.evaluate().length, greaterThanOrEqualTo(4));
      expect(pictures.evaluate().map((e) => e.size).toSet(),
          {const Size.square(CareTileArt.size)});

      // Nothing is cut off, and no word is split over two lines.
      for (final p in tester
          .renderObjectList<RenderParagraph>(inHome(find.byType(RichText)))) {
        final words = p.text.toPlainText();
        expect(p.didExceedMaxLines, isFalse, reason: 'cut off: "$words"');
        for (final word in RegExp(r'\w+').allMatches(words)) {
          final lines = p
              .getBoxesForSelection(
                  TextSelection(baseOffset: word.start, extentOffset: word.end))
              .map((box) => box.top.round())
              .toSet();
          expect(lines, hasLength(1),
              reason: 'split: "${word[0]}" in "$words"');
        }
      }
    });
  }

  testWidgets('My Appointments stands out and opens the Appointments tab',
      (tester) async {
    await open(tester, size: const Size(411, 1000));
    GlassCard row(String title) => tester.widget(find
        .ancestor(
            of: inHome(find.text(title)), matching: find.byType(GlassCard))
        .first);
    final glass = tester.element(home).glass;
    expect(row('My Appointments').tint, glass.selected);
    expect(row('My Appointments').line, glass.selectedLine);
    for (final other in [
      'Open questions',
      'Chat Consultations',
      'Availability',
      'Consultation History'
    ]) {
      expect(row(other).tint, isNull, reason: other);
    }
    // The pattern stays behind the page: none is drawn inside the cards.
    expect(
        inHome(find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is KenyanRingPainter)),
        findsNothing);

    await tester.tap(inHome(find.text('My Appointments')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.widget<PillBottomNav>(find.byType(PillBottomNav)).selected,
        DoctorShell.appointments);
  });
}
