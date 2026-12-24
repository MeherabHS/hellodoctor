// Risky buttons are held, not tapped, and the harder the decision is to undo
// the longer the hold (product owner, 2026-12-24).
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/locale_controller.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/hold_to_confirm.dart';
import 'package:hellodoctor_mobile_patient/features/auth/auth_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/booking_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/patient_profile_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_photo_avatar.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminders_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/video/agora_call_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

import 'core/video/call_controller_test.dart' show FakeAgoraEngine;
import 'hold.dart';
import 'reminders_test.dart' show FakeScheduler, MemoryReminderStore, reminder;

class _NoStore implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

ApiClient _api() => ApiClient(dio: Dio(), tokenStore: _NoStore());

Widget _host(Widget home, {Locale? locale, double text = 1}) => MaterialApp(
    theme: PatientTokens.theme(),
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)),
        child: child!),
    home: home);

Future<List<String>> _button(WidgetTester tester, HoldTime time) async {
  final done = <String>[];
  await tester.pumpWidget(_host(Scaffold(
      body: Center(
          child: HoldToConfirm(
              label: 'Hold to delete',
              icon: Icons.delete_outline,
              time: time,
              onConfirmed: () => done.add('done'))))));
  return done;
}

/// Opens the question from a page and collects the answers.
Future<List<bool>> _question(WidgetTester tester,
    {Locale? locale, double text = 1, Size size = const Size(360, 640)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final answers = <bool>[];
  await tester.pumpWidget(_host(
      Builder(
          builder: (c) => TextButton(
              onPressed: () async {
                final l = AppLocalizations.of(c);
                answers.add(await confirmByHold(c,
                    title: l.dataRightsDeleteTitle,
                    message: l.dataRightsDeletionNote,
                    holdLabel: l.dataRightsDeleteHold,
                    keepLabel: l.reminderCancel,
                    icon: Icons.delete_forever_outlined,
                    time: HoldTime.long));
              },
              child: const Text('ask'))),
      locale: locale,
      text: text));
  return answers;
}

void main() {
  test('the harder it is to undo, the longer the hold', () {
    expect(HoldTime.short.duration, lessThan(HoldTime.medium.duration));
    expect(HoldTime.medium.duration, lessThan(HoldTime.long.duration));
  });

  for (final still in [false, true]) {
    for (final time in HoldTime.values) {
      testWidgets(
          '${time.name}: acts once, only after its full time '
          '(remove animations: $still)', (tester) async {
        if (still) removeAnimations(tester);
        final done = await _button(tester, time);

        await holdFor(tester, const Duration(milliseconds: 60)); // a tap
        await tester.pump(const Duration(milliseconds: 300));
        expect(done, isEmpty);
        expect(find.text('Keep holding until it fills'), findsNWidgets(2));
        await tester.pump(const Duration(seconds: 3));
        expect(find.text('Hold to delete'), findsNWidgets(2),
            reason: 'the hint goes away again');

        await holdFor(
            tester, time.duration - const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 300));
        expect(done, isEmpty, reason: 'let go just before it was full');

        await holdToConfirm(tester);
        expect(done, ['done']);
      });
    }
  }

  testWidgets('a drifting thumb keeps holding; sliding off lets go',
      (tester) async {
    final done = await _button(tester, HoldTime.long);
    final centre = tester.getCenter(find.byType(HoldArea));
    var finger = await tester.startGesture(centre);
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await finger.moveBy(const Offset(6, 5));
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(done, ['done']);
    await finger.up();
    await tester.pumpAndSettle();

    finger = await tester.startGesture(centre);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await finger.moveBy(const Offset(0, 200));
    await tester.pump(const Duration(seconds: 4));
    await finger.up();
    await tester.pump(const Duration(seconds: 4));
    expect(done, ['done']);
  });

  testWidgets('a second finger does not restart or finish a hold',
      (tester) async {
    final done = await _button(tester, HoldTime.medium);
    final centre = tester.getCenter(find.byType(HoldArea));
    final first = await tester.startGesture(centre);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    final second = await tester.startGesture(centre + const Offset(20, 0));
    await first.up();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(done, isEmpty);
    await second.up();
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a screen reader user can act with a double tap', (tester) async {
    final handle = tester.ensureSemantics();
    final done = await _button(tester, HoldTime.long);
    tester.semantics.tap(find.semantics.byLabel('Hold to delete'));
    await tester.pumpAndSettle();
    expect(done, ['done']);
    handle.dispose();
  });

  testWidgets('the question: held is yes; cancel, outside and back are no',
      (tester) async {
    final answers = await _question(tester);
    Future<void> ask() async {
      await tester.tap(find.text('ask'));
      await tester.pumpAndSettle();
    }

    await ask();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await ask();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await ask();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(answers, [false, false, false]);

    // A thumb that drifts down does not drag the sheet closed.
    await ask();
    final finger =
        await tester.startGesture(tester.getCenter(find.byType(HoldArea)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    await finger.moveBy(const Offset(0, 24));
    await tester.pump(const Duration(milliseconds: 1600));
    await finger.up();
    await tester.pumpAndSettle();
    expect(answers, [false, false, false, true]);
  });

  for (final locale in const [Locale('en'), Locale('sw')]) {
    testWidgets('fits a small phone with large text in $locale',
        (tester) async {
      await _question(tester,
          locale: locale, text: 2, size: const Size(320, 568));
      await tester.tap(find.text('ask'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(const ValueKey('hold-cancel')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  test('the words read on the empty and on the filled button', () {
    double contrast(Color a, Color b) {
      final (x, y) = (a.computeLuminance(), b.computeLuminance());
      return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
    }

    expect(contrast(PatientTokens.danger, PatientTokens.dangerLight),
        greaterThanOrEqualTo(4.5));
    expect(contrast(Colors.white, PatientTokens.danger),
        greaterThanOrEqualTo(4.5));
  });

  group('a video call', () {
    late FakeAgoraEngine engine;
    late List<String> events;

    Future<void> call(WidgetTester tester,
        {bool connect = true, FakeAgoraEngine? on}) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      engine = on ?? FakeAgoraEngine();
      events = [];
      final repo = BookingRepository(_api());
      await tester.pumpWidget(_host(Builder(
          builder: (home) => Scaffold(
              body: TextButton(
                  onPressed: () => Navigator.of(home).push(MaterialPageRoute(
                      builder: (waiting) => Scaffold(
                          body: TextButton(
                              onPressed: () => Navigator.of(waiting)
                                  .push(MaterialPageRoute(
                                      builder: (_) => AgoraCallPage(
                                          appointmentId: 'a1',
                                          repo: repo,
                                          engine: engine,
                                          requestPermissions: () async => true,
                                          loadChat: () async =>
                                              const Text('chat'),
                                          // A peer call sends no telemetry.
                                          loadToken: () async =>
                                              const RtcSessionDto(
                                                  channelName: 'c',
                                                  appId: 'a',
                                                  token: 't',
                                                  uid: 1,
                                                  expiresInSeconds: 3600))))
                                  .then((_) => events.add('left')),
                              child: const Text('join'))))),
                  child: const Text('open'))))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('join'));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      if (connect) {
        engine.simulateJoinSuccess();
        await tester.pump();
      }
    }

    final leave = find.byKey(const ValueKey('call-leave'));

    testWidgets('a tap on the red button only says to hold', (tester) async {
      await call(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Hold to leave'), findsNothing);
      await tester.tap(leave);
      await tester.pump();
      expect(find.text('Hold to leave'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('Hold to leave'), findsNothing);
      expect(engine.released, isFalse);
      expect(events, isEmpty);
    });

    // Hanging up can take a moment; holding again meanwhile must not also
    // close the waiting room.
    testWidgets('held twice, it still leaves only the call', (tester) async {
      await call(tester, on: _SlowEngine());
      await holdFor(tester, HoldTime.short.duration);
      expect(events, isEmpty);
      await holdFor(tester, HoldTime.short.duration);
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(engine.released, isTrue);
      expect(events, ['left']);
      expect(find.text('join'), findsOneWidget,
          reason: 'the waiting room stays open');
    });

    testWidgets('the back button asks first during a live call',
        (tester) async {
      await call(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Leave the call?'), findsOneWidget);
      await tester.tap(find.text('Stay in the call'));
      await tester.pumpAndSettle();
      expect(engine.released, isFalse);
      expect(events, isEmpty);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final sheet = find.descendant(
          of: find.byKey(const ValueKey('hold-to-confirm')),
          matching: find.byType(HoldArea));
      final finger = await tester.startGesture(tester.getCenter(sheet));
      await tester.pump();
      await tester.pump(HoldTime.short.duration);
      await tester.pump(const Duration(milliseconds: 16));
      await finger.up();
      await tester.pumpAndSettle();
      expect(engine.released, isTrue);
      expect(events, ['left']);
    });

    testWidgets('before it connects, back leaves without a question',
        (tester) async {
      await call(tester, connect: false);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Leave the call?'), findsNothing);
      expect(events, ['left']);
    });
  });

  testWidgets('a reminder is deleted only when held', (tester) async {
    tester.view.physicalSize = const Size(411, 923);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = MemoryReminderStore()
      ..data['user-a'] = [reminder('r1', DateTime(2026, 11, 13, 10, 5))];
    final scheduler = FakeScheduler();
    await tester.pumpWidget(_host(RemindersPage(
        nav: PatientShellNav(
            openServices: () {},
            openMessages: () {},
            openProfile: () {},
            select: (_) {}),
        userId: 'user-a',
        store: store,
        scheduler: scheduler,
        clock: () => DateTime(2026, 11, 13, 10))));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(HoldArea));
    await tester.pump(const Duration(seconds: 4));
    expect(store.data['user-a'], hasLength(1));
    await holdToConfirm(tester);
    expect(store.data['user-a'], isEmpty);
    expect(scheduler.cancelled, contains('r1'));
  });

  testWidgets('Log Out is held, and says the reminders stop', (tester) async {
    tester.view.physicalSize = const Size(411, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://sample.invalid/api/v1'))
          ..httpClientAdapter = _ProfileServer(),
        tokenStore: _NoStore());
    addTearDown(api.dispose);
    final auth = _Auth(api);
    await tester.pumpWidget(ChangeNotifierProvider(
        create: (_) => LocaleController(_NoStore()),
        child: MultiBlocProvider(providers: [
          BlocProvider<AuthCubit>(create: (_) => auth),
          BlocProvider(create: (_) => ProfileCubit(ProfileRepository(api))),
          BlocProvider(
              create: (_) =>
                  FamilyProfilesCubit(FamilyProfilesRepository(api))),
        ], child: _host(const PatientProfilePage()))));
    await tester.pumpAndSettle();
    Future<void> ask() async {
      await tester.ensureVisible(find.text('Log Out'));
      await tester.tap(find.text('Log Out'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Your reminders'), findsOneWidget);
    }

    await ask();
    await tester.tap(find.text('Stay signed in'));
    await tester.pumpAndSettle();
    expect(auth.outs, 0);
    await ask();
    await holdToConfirm(tester);
    expect(auth.outs, 1);
  });

  testWidgets('the profile photo is removed only when held', (tester) async {
    final repo = _PhotoRepo();
    await tester.pumpWidget(BlocProvider<ProfileCubit>(
        create: (_) => ProfileCubit(repo)..emit(ProfileState(photoBytes: _png)),
        child:
            _host(const Scaffold(body: Center(child: ProfilePhotoAvatar())))));
    await tester.pump();
    await tester.tap(find.byType(ProfilePhotoAvatar));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove photo'));
    await tester.pumpAndSettle();
    expect(find.text('Remove your photo?'), findsOneWidget);
    await tester.tap(find.byType(HoldArea));
    await tester.pump(const Duration(seconds: 4));
    expect(repo.removed, 0);
    await holdToConfirm(tester);
    expect(repo.removed, 1);
  });
}

class _SlowEngine extends FakeAgoraEngine {
  @override
  Future<void> release() async {
    await Future<void>.delayed(const Duration(seconds: 1));
    await super.release();
  }
}

class _Auth extends AuthCubit {
  _Auth(super.api);
  int outs = 0;
  @override
  Future<void> logout() async => outs++;
}

/// A signed-in patient; every other read is an empty list.
class _ProfileServer implements HttpClientAdapter {
  static const _me = {
    'id': 'p1',
    'user_id': 'u1',
    'full_name': 'Amina Wanjiru',
  };
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final path = options.uri.path;
    if (path.endsWith('photo')) return ResponseBody.fromString('{}', 404);
    final body = path.endsWith('/patients/me')
        ? _me
        : path.endsWith('/profiles')
            ? const [_me]
            : const <Object>[];
    return ResponseBody.fromString(
        jsonEncode({'success': true, 'data': body}), 200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
  }

  @override
  void close({bool force = false}) {}
}

final Uint8List _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY'
    '42YAAAAASUVORK5CYII=');

class _PhotoRepo extends ProfileRepository {
  _PhotoRepo() : super(_api());
  int removed = 0;
  @override
  Future<Uint8List?> fetchPhotoBytes({String? profileId}) async => null;
  @override
  Future<void> deletePhoto({String? profileId}) async => removed++;
}
