import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/afya_auth_widgets.dart';
import 'package:hellodoctor_mobile/core/widgets/birth_date_picker.dart';
import 'package:hellodoctor_mobile/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile/features/auth/doctor_registration_page.dart';
import 'package:hellodoctor_mobile/features/auth/welcome_pages.dart';
import 'package:hellodoctor_mobile/features/peer/peer_repository.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

import 'skip_photo.dart';

/// The "Date of birth" field of either sign-up form.
final birthDateField = find.byWidgetPredicate(
    (w) => w is AfyaAuthField && w.semanticLabel == 'Date of birth');

/// Opens the calendar from the field and chooses the [day] of this month in
/// [year].
Future<void> chooseBirthDate(WidgetTester tester,
    {int year = 2001, int day = 15}) async {
  await _open(tester, birthDateField);
  final years = find.descendant(
      of: find.byType(YearPicker), matching: find.byType(Scrollable));
  tester.state<ScrollableState>(years).position.jumpTo(0);
  await tester.pump();
  await tester.scrollUntilVisible(find.text('$year'), 120, scrollable: years);
  await tester.pumpAndSettle();
  await tester.tap(find.text('$year'));
  await tester.pumpAndSettle();
  await _open(tester, find.text('$day'));
  await _open(tester, find.text('OK'));
  // Asked when it is today's day and month.
  final right = find.text('Yes, that is right');
  if (right.evaluate().isNotEmpty) await _open(tester, right);
}

/// Taps [target], scrolled into sight first.
Future<void> _open(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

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

/// Serves the legal documents and records each registration, which it refuses
/// for the date of birth when [refuse] is set, as the server does.
class _Server implements HttpClientAdapter {
  bool refuse = false;
  final registrations = <(String, Map<String, dynamic>)>[];

  static const refusal =
      'You must be at least 18 years old to register. Check your date of birth.';

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    ResponseBody json(Object body, [int status = 200]) =>
        ResponseBody.fromBytes(utf8.encode(jsonEncode(body)), status, headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
    if (options.path.endsWith('/legal/documents')) {
      return json({
        'success': true,
        'data': [
          for (final type in [
            'DOCTOR_TERMS',
            'PRIVACY_NOTICE',
            'PEER_TERMS',
            'PEER_PRIVACY_NOTICE',
            'PEER_CONDUCT_SAFEGUARDING'
          ])
            {
              'document_type': type,
              'version': '1.0',
              'title': type,
              'body': 'Text',
              'required': true
            }
        ]
      });
    }
    registrations
        .add((options.path, Map<String, dynamic>.from(options.data as Map)));
    if (refuse) {
      return json({
        'success': false,
        'error': {
          'code': 'VALIDATION_FAILED',
          'message': refusal,
          'details': [
            {'field': 'date_of_birth', 'issue': 'INVALID_DATE_OF_BIRTH'}
          ]
        }
      }, 422);
    }
    return json({
      'success': true,
      'data': {'doctor_id': 'd1'}
    }, 201);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  final today = DateUtils.dateOnly(DateTime.now());
  const missing = 'Select your date of birth.';
  const tooYoung = 'You must be at least 18 years old to register.';

  // The app's own letters: the test font is wider than any phone shows.
  setUpAll(() => (FontLoader('Plus Jakarta Sans')
        ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf')))
      .load());

  group('18 years, counted by month and day', () {
    String? on(String born, DateTime now) => birthDateProblem(born, now: now);

    test('from the birthday itself, not the day before', () {
      expect(on('2008-12-26', DateTime(2026, 12, 26, 0, 1)), isNull);
      expect(on('2008-12-27', DateTime(2026, 12, 26, 23, 59)), tooYoung);
      expect(on('2008-12-27', DateTime(2026, 12, 27)), isNull);
      // A later day of an earlier month, and the other way round.
      expect(on('2009-01-01', DateTime(2026, 12, 31)), tooYoung);
      expect(on('2008-11-30', DateTime(2026, 12)), isNull);
      expect(on('1960-01-01', DateTime(2026, 12, 26)), isNull);
    });

    test('born on 29 February: 18 on 1 March', () {
      expect(on('2008-02-29', DateTime(2026, 2, 28)), tooYoung);
      expect(on('2008-02-29', DateTime(2026, 3)), isNull);
    });

    test('nothing chosen', () => expect(on('', today), missing));
  });

  test('the date for the server and for people', () {
    expect(birthDateText(DateTime(2001, 6, 5)), '2001-06-05');
    expect(birthDateWords(DateTime(2001, 6, 15)), '15 June 2001');
  });

  for (final peer in [false, true]) {
    group(peer ? 'Peer Navigator sign-up' : 'Doctor sign-up', () {
      late _Server server;

      Future<void> pump(WidgetTester tester,
          {Size size = const Size(411, 1900)}) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        server = _Server();
        final api = ApiClient(
            dio: Dio()..httpClientAdapter = server, tokenStore: _MemoryStore());
        final auth = AuthCubit(api);
        addTearDown(auth.close);
        await tester.pumpWidget(MaterialApp(
            theme: DoctorTokens.theme(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
                builder: (context) => TextButton(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                            builder: (_) => peer
                                ? PeerRegistrationPage(
                                    repo: PeerRepository(api))
                                : RegistrationPage(auth: auth))),
                    child: const Text('open')))));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await skipPhoto(tester);
      }

      String shown(WidgetTester tester) =>
          tester.widget<AfyaAuthField>(birthDateField).controller.text;

      DatePickerDialog calendar(WidgetTester tester) =>
          tester.widget(find.byType(DatePickerDialog));

      /// Everything on step 2 except the date of birth.
      Future<void> fillAccount(WidgetTester tester) async {
        final fields = find.byType(TextField);
        for (final (i, text) in [
          (0, 'Neema Kamau'),
          (1, 'neema@example.test'),
          (2, '0712345678'),
          (4, 'Abcdefg1!'),
          (5, 'Abcdefg1!'),
        ]) {
          await tester.enterText(fields.at(i), text);
        }
      }

      Future<void> next(WidgetTester tester) =>
          _open(tester, find.text('Continue'));

      /// Step 3 filled in and sent.
      Future<void> send(WidgetTester tester) async {
        final fields = find.byType(TextField);
        for (final (i, text) in (peer
                ? ['Siaya Hospital']
                : [
                    'A12345',
                    'HIV Care',
                    '7',
                    'MBChB',
                    'Kilimani Road',
                    'Kenyatta Hospital'
                  ])
            .indexed) {
          await tester.enterText(fields.at(i), text);
        }
        await tester.tap(find.byType(DropdownButtonFormField<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text(peer ? 'Siaya' : 'Nairobi').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(Checkbox));
        await tester.pump();
        await _open(
            tester,
            find
                .text(peer
                    ? 'Register as Peer Navigator'
                    : 'Create Doctor Account')
                .last);
      }

      testWidgets('the field sits right after the phone number',
          (tester) async {
        await pump(tester);
        final fields = tester
            .widgetList<AfyaAuthField>(find.byType(AfyaAuthField))
            .toList();
        expect([
          for (final f in fields) f.hint.toLowerCase()
        ], [
          'full name',
          'email address',
          'phone number',
          'select your date of birth',
          'password',
          'confirm password'
        ]);
        // Marked as required exactly when the fields around it are.
        expect(fields[3].requiredMark, fields[2].requiredMark);
        expect(tester.getSize(birthDateField),
            tester.getSize(find.byType(AfyaAuthField).at(2)));
      });

      testWidgets(
          'the calendar opens on today with the years first, and today is '
          'no answer', (tester) async {
        await pump(tester);
        await _open(tester, birthDateField);
        expect(calendar(tester).initialDate, today);
        expect(calendar(tester).lastDate, today);
        expect(find.byType(YearPicker), findsOneWidget);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(shown(tester), isEmpty);
        expect(find.text(missing), findsOneWidget);

        await _open(tester, birthDateField);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(shown(tester), isEmpty);

        await chooseBirthDate(tester);
        final chosen = DateTime(2001, today.month, 15);
        expect(shown(tester), birthDateWords(chosen));
        expect(find.text(missing), findsNothing);

        await _open(tester, birthDateField);
        expect(calendar(tester).initialDate, chosen);
        expect(find.byType(YearPicker), findsNothing);
      });

      // A year alone kept today's day and month, and was sent as the date of
      // birth (product owner, 2026-12-27).
      testWidgets("a year alone is not taken as today's date", (tester) async {
        await pump(tester);
        await _open(tester, birthDateField);
        await tester.scrollUntilVisible(find.text('2000'), -120,
            scrollable: find.descendant(
                of: find.byType(YearPicker),
                matching: find.byType(Scrollable)));
        await tester.pumpAndSettle();
        await _open(tester, find.text('2000'));
        await _open(tester, find.text('OK'));
        final kept = DateTime(2000, today.month, today.day);
        expect(find.text('Born on ${birthDateWords(kept)}?'), findsOneWidget);
        expect(shown(tester), isEmpty);

        await _open(tester, find.text('Choose again'));
        expect(calendar(tester).initialDate, kept);
        final day = today.day == 9 ? 10 : 9;
        await _open(tester, find.text('$day'));
        await _open(tester, find.text('OK'));
        expect(shown(tester), birthDateWords(DateTime(2000, today.month, day)));
      });

      testWidgets('without a date, step 3 does not open', (tester) async {
        await pump(tester);
        await fillAccount(tester);
        await next(tester);
        expect(find.text(missing), findsOneWidget);
        expect(find.text('Step 2 of 3'), findsOneWidget);
        expect(server.registrations, isEmpty);
      });

      testWidgets('17 years old: refused, nothing sent', (tester) async {
        await pump(tester);
        await fillAccount(tester);
        await chooseBirthDate(tester, year: today.year - 17, day: 1);
        await next(tester);
        expect(find.text(tooYoung), findsOneWidget);
        expect(find.text('Step 2 of 3'), findsOneWidget);
        expect(server.registrations, isEmpty);
      });

      testWidgets('18 today: accepted, and the date is sent', (tester) async {
        // 29 February has no birthday 18 years ago; 28 February has.
        final day = today.month == 2 && today.day == 29 ? 28 : today.day;
        await pump(tester);
        await fillAccount(tester);
        await chooseBirthDate(tester, year: today.year - 18, day: day);
        await next(tester);
        expect(find.text('Step 3 of 3'), findsOneWidget);
        await send(tester);
        final (path, body) = server.registrations.single;
        expect(
            path, endsWith(peer ? '/auth/peer/register' : '/doctor/register'));
        expect(body['date_of_birth'],
            birthDateText(DateTime(today.year - 18, today.month, day)));
        expect(find.byType(AfyaReviewStatusView), findsOneWidget);
      });

      testWidgets(
          "the server's refusal is shown, and the date is still there on "
          'step 2', (tester) async {
        await pump(tester);
        await fillAccount(tester);
        await chooseBirthDate(tester);
        await next(tester);
        server.refuse = true;
        await send(tester);
        expect(server.registrations, hasLength(1));
        expect(find.text(_Server.refusal), findsOneWidget);
        expect(find.byType(AfyaReviewStatusView), findsNothing);

        await _open(tester, find.byTooltip('Back'));
        expect(find.text('Step 2 of 3'), findsOneWidget);
        final chosen = DateTime(2001, today.month, 15);
        expect(shown(tester), birthDateWords(chosen));
        await _open(tester, birthDateField);
        expect(calendar(tester).initialDate, chosen);
      });

      testWidgets('never opens the keyboard', (tester) async {
        await pump(tester);
        await tester.showKeyboard(find.byType(TextField).at(2));
        expect(tester.testTextInput.isVisible, isTrue);
        // The way TalkBack opens it, which leaves the focus where it was.
        tester.widget<AfyaAuthField>(birthDateField).onTap!();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isFalse);

        await tester.showKeyboard(find.byType(TextField).at(2));
        await chooseBirthDate(tester);
        expect(tester.testTextInput.isVisible, isFalse);

        // "Next" on the phone number's keyboard comes to this field.
        tester
            .widget<EditableText>(find.descendant(
                of: birthDateField, matching: find.byType(EditableText)))
            .focusNode
            .requestFocus();
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isFalse);
      });

      testWidgets('TalkBack reads a button with its name and the chosen date',
          (tester) async {
        final handle = tester.ensureSemantics();
        await pump(tester);
        expect(
            tester.getSemantics(birthDateField),
            matchesSemantics(
                label: 'Date of birth',
                hint: 'Select your date of birth',
                isButton: true,
                hasTapAction: true));
        tester.semantics.tap(find.semantics.byLabel('Date of birth'));
        await tester.pumpAndSettle();
        expect(find.byType(DatePickerDialog), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        await chooseBirthDate(tester);
        expect(
            tester.getSemantics(birthDateField),
            matchesSemantics(
                label: 'Date of birth',
                value: birthDateWords(DateTime(2001, today.month, 15)),
                isButton: true,
                hasTapAction: true));
        handle.dispose();
      });

      for (final scale in [1.0, 2.0]) {
        testWidgets('fits 320x568 with letters x$scale', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearAllTestValues);
          await pump(tester, size: const Size(320, 568));

          void inside(Finder text) {
            final box = tester.getRect(birthDateField);
            final line = tester.getRect(text);
            expect(line.top, greaterThanOrEqualTo(box.top));
            expect(line.bottom, lessThanOrEqualTo(box.bottom));
            expect(line.right, lessThanOrEqualTo(box.right));
          }

          await tester.scrollUntilVisible(birthDateField, 100,
              scrollable: find.byType(Scrollable).first);
          await tester.ensureVisible(birthDateField);
          await tester.pumpAndSettle();
          inside(find.textContaining('Select your date', findRichText: true));
          await chooseBirthDate(tester);
          inside(find.descendant(
              of: birthDateField, matching: find.byType(EditableText)));
          // All of it can be read: the year is not cut off at the end.
          final text = tester.state<ScrollableState>(find.descendant(
              of: birthDateField, matching: find.byType(Scrollable)));
          expect(text.position.maxScrollExtent, 0);
          expect(tester.takeException(), isNull);
        });
      }
    });
  }
}
