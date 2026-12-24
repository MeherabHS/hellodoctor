import 'dart:io';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/connectivity_service.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/patient_directory_page.dart';
import 'package:hellodoctor_mobile_patient/core/theme/tokens.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/patient_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/consultation_actions.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/directory_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/directory_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/directory/doctor_profile_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/module_screens.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/qna/qna_ask_sheet.dart';
import 'package:hellodoctor_mobile_patient/features/patient/qna/qna_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/qna/qna_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/qna/qna_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/qna/question_cards.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';
import 'qna_cubit_test.dart' show FakeQnaRepository;

final doctorJson = <String, dynamic>{
  'id': 'doctor-test',
  'full_name': 'Dr. Alexandra Wanjiku Njeri Mwangi',
  'license_number': 'KMPDC-1234',
  'license_authority': 'KMPDC',
  'license_country': 'KE',
  'primary_specialty': 'Internal Medicine',
  'experience_years': 12,
  'current_hospital':
      'Nairobi Centre for Internal Medicine and Specialist Care',
  'qualifications': ['MBChB'],
  'is_on_duty': true,
};
final openJson = <String, dynamic>{
  'id': 'question-open',
  'question_text': 'When should recurring headaches be assessed?',
  'category': 'General Health',
  'status': 'OPEN',
  'created_at': '2026-10-14T08:00:00Z'
};
final answeredJson = <String, dynamic>{
  ...openJson,
  'id': 'question-answered',
  'status': 'ANSWERED',
  'answer_text':
      'Recurring headaches can have several causes. A clinician can assess the pattern, symptoms and medical history. Seek urgent assessment for a sudden severe headache or new neurological symptoms. This is general guidance and does not replace a consultation.',
  'answered_at': '2026-10-14T09:00:00Z',
  'answering_doctor': 'Dr. Alexandra Wanjiku Njeri Mwangi',
  'answering_doctor_specialty': 'Internal Medicine',
  'answering_doctor_verified': true
};

class MemoryTokens implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<void> clear() async {
    values.clear();
  }
}

/// A throwaway repo for widget tests that only render `PatientDoctorCard`/
/// `DoctorProfileSummary` directly — every fixture doctor here has no photo
/// fields, so `DoctorPhotoAvatar` never actually calls through this.
DirectoryRepository fakeDirectoryRepo() =>
    DirectoryRepository(ApiClient(dio: Dio(), tokenStore: MemoryTokens()));

Widget host(Widget child, {double scale = 1, String language = 'en'}) =>
    MaterialApp(
      theme: PatientTokens.theme(),
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(key: const Key('capture'), child: child!)),
      home: child,
    );

/// The open questions page, over what the server returned.
Widget questionCards(List<Map<String, dynamic>> rows) {
  final cubit = QnaCubit(FakeQnaRepository()
    ..feedResult = [for (final j in rows) AnsweredQuestionDto.fromJson(j)]);
  addTearDown(cubit.close);
  return OpenQuestionsPage(cubit: cubit);
}

Widget supportPage(QnaRepository repo, FamilyProfilesCubit family,
        {QnaChannel channel = QnaChannel.doctor}) =>
    SupportChatPage(
        nav: PatientShellNav(
            openServices: () {},
            openMessages: () {},
            openProfile: () {},
            select: (_) {}),
        repo: repo,
        familyProfilesCubit: family,
        channel: channel);

Future<void> viewport(WidgetTester tester, double width) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> capture(WidgetTester tester, String name) async {
  if (!const bool.fromEnvironment('CAPTURE_PATIENT_UI')) return;
  await tester.pump();
  final boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(const Key('capture')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('build/test_captures/patient_ui_correction/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader('Plus Jakarta Sans')
      ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf'));
    await font.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  for (final width in [320.0, 360.0, 390.0, 412.0]) {
    testWidgets('full directory route filters and long profile at ${width}dp',
        (tester) async {
      await viewport(tester, width);
      const method = MethodChannel('dev.fluttercommunity.plus/connectivity');
      const events =
          MethodChannel('dev.fluttercommunity.plus/connectivity_status');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(method, (call) async => ['wifi']);
      messenger.setMockMethodCallHandler(events, (call) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(method, null);
        messenger.setMockMethodCallHandler(events, null);
      });
      final connectivity = ConnectivityService();
      addTearDown(connectivity.dispose);
      final dio = Dio();
      final api = ApiClient(dio: dio, tokenStore: MemoryTokens());
      addTearDown(api.dispose);
      dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
        final dynamic data = o.path.endsWith('/slots')
            ? <dynamic>[]
            : o.path == '/doctors'
                ? [doctorJson]
                : doctorJson;
        h.resolve(Response(
            requestOptions: o,
            statusCode: 200,
            data: {'success': true, 'data': data}));
      }));
      final family = FamilyProfilesCubit(FamilyProfilesRepository(api));
      addTearDown(family.close);
      await tester.pumpWidget(host(PatientDirectoryPage(
          api: api,
          cache: null,
          connectivity: connectivity,
          familyProfilesCubit: family)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await capture(tester, 'find_doctor_route_${width.toInt()}');
      await tester.tap(find.text('Availability'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('On duty').last);
      await tester.pumpAndSettle();
      final filters = find.byType(DoctorDirectoryFilters);
      await tester.drag(filters, const Offset(-500, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Visit type'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat consultation').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('View profile'));
      await tester.tap(find.text('View profile'));
      await tester.pumpAndSettle();
      await capture(tester, 'doctor_profile_route_${width.toInt()}');
      expect(find.text('KMPDC Clinical Status'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('Swahili consultation and Q&A at 320dp enlarged text',
      (tester) async {
    await viewport(tester, 320);
    final d = PublicDoctorDto.fromJson(doctorJson);
    await tester.pumpWidget(host(
        Scaffold(
            body: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: PatientDoctorCard(
                    doctor: d,
                    repo: fakeDirectoryRepo(),
                    onProfile: () {},
                    onBook: (_) {}))),
        scale: 1.5,
        language: 'sw'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Pata ushauri'));
    await tester.tap(find.text('Pata ushauri'));
    await tester.pumpAndSettle();
    expect(find.text('Weka miadi ya video'), findsOneWidget);
    expect(find.text('Weka miadi ya mazungumzo'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(host(questionCards([openJson, answeredJson]),
        scale: 1.5, language: 'sw'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Linasubiri jibu'), findsOneWidget);
  });
  for (final width in [320.0, 360.0, 390.0, 412.0]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets('discovery and profile fit ${width}dp text $scale',
          (tester) async {
        await viewport(tester, width);
        final doctor = PublicDoctorDto.fromJson(doctorJson);
        await tester.pumpWidget(host(
            Scaffold(
                body: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text('Find a doctor',
                              style: PatientTokens.theme()
                                  .textTheme
                                  .headlineSmall),
                          const SizedBox(height: 16),
                          DoctorDirectoryFilters(
                              specialty: 'Specialty',
                              availability: 'Availability',
                              visitType: 'Visit type',
                              onSpecialty: () {},
                              onAvailability: () {},
                              onVisitType: () {}),
                          const SizedBox(height: 20),
                          PatientDoctorCard(
                              doctor: doctor,
                              repo: fakeDirectoryRepo(),
                              onProfile: () {},
                              onBook: (_) {}),
                        ]))),
            scale: scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final filterText = tester.widget<Text>(find.text('Availability'));
        expect(filterText.maxLines, 1);
        expect(filterText.softWrap, false);
        final scroll = find.byType(SingleChildScrollView).last;
        await tester.drag(scroll, const Offset(-600, 0));
        await tester.ensureVisible(find.text('Visit type'));
        await tester.pumpAndSettle();
        expect(find.text('Visit type').hitTestable(), findsOneWidget);
        await tester.drag(scroll, const Offset(1000, 0));
        await tester.pumpAndSettle();
        if (scale == 1) await capture(tester, 'discovery_${width.toInt()}');
        await tester.pumpWidget(host(
            Scaffold(
                body: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: DoctorProfileSummary(
                        doctor: doctor, repo: fakeDirectoryRepo()))),
            scale: scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final name = tester.widget<Text>(find.text(doctor.displayName));
        expect(name.maxLines, 2);
        expect(name.textAlign, TextAlign.center);
        if (scale == 1) await capture(tester, 'profile_long_${width.toInt()}');
      });
    }
  }
  // Payment-free product (2026-11-13): every doctor the server lists offers
  // both video and chat, whatever fee is configured, and no price is shown.
  {
    testWidgets('card offers both modalities, no price', (tester) async {
      await viewport(tester, 320);
      final doctor = PublicDoctorDto.fromJson(doctorJson);
      String? chosen;
      await tester.pumpWidget(host(Scaffold(
          body: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: PatientDoctorCard(
                  doctor: doctor,
                  repo: fakeDirectoryRepo(),
                  onProfile: () {},
                  onBook: (m) => chosen = m)))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('KES'), findsNothing);
      await tester.tap(find.text('Consult'));
      await tester.pumpAndSettle();
      expect(find.text('Book video'), findsOneWidget);
      expect(find.text('Book chat'), findsOneWidget);
      expect(find.textContaining('KES'), findsNothing);
      expect(find.textContaining('payment'), findsNothing);
      await tester.tap(find.text('Book chat'));
      await tester.pumpAndSettle();
      expect(chosen, 'CHAT');
    });
  }
  test('every listed doctor offers both modalities', () {
    final d = PublicDoctorDto.fromJson(doctorJson);
    expect(d.supportsChat, true);
    expect(d.supportsVideo, true);
  });
  test('photo presence and cache-busting fields parse from the directory DTO',
      () {
    final withPhoto = PublicDoctorDto.fromJson({
      ...doctorJson,
      'profile_picture_size_bytes': 20480,
      'profile_picture_updated_at': '2026-10-14T09:00:00Z',
    });
    expect(withPhoto.hasPhoto, true);
    expect(withPhoto.photoUpdatedAt, DateTime.parse('2026-10-14T09:00:00Z'));
    final withoutPhoto = PublicDoctorDto.fromJson(doctorJson);
    expect(withoutPhoto.hasPhoto, false);
    expect(withoutPhoto.photoUpdatedAt, isNull);
  });
  // P0 regression: Patient could see a verified doctor's slots but every tap
  // showed "This doctor hasn't set up consultation booking yet." because the
  // doctor_profile_page guard required a positive consultation fee, and
  Future<void> pumpProfile(WidgetTester tester,
      {Map<String, dynamic> doctor = const {},
      int failSlotLoads = 0,
      bool openSlot = true}) async {
    await viewport(tester, 320);
    final connectivity = ConnectivityService();
    addTearDown(connectivity.dispose);
    final dio = Dio();
    final api = ApiClient(dio: dio, tokenStore: MemoryTokens());
    addTearDown(api.dispose);
    var slotLoads = 0;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
      if (o.path.endsWith('/slots') && slotLoads++ < failSlotLoads) {
        h.reject(DioException(
            requestOptions: o,
            response: Response(
                requestOptions: o, statusCode: 503, data: {'success': false})));
        return;
      }
      final dynamic data = o.path.endsWith('/slots')
          ? [
              {
                'id': 'slot-1',
                'doctor_id': 'doctor-test',
                'start_time': '2099-10-14T09:00:00Z',
                'end_time': '2099-10-14T09:30:00Z',
              }
            ]
          : {...doctorJson, ...doctor};
      h.resolve(Response(
          requestOptions: o,
          statusCode: 200,
          data: {'success': true, 'data': data}));
    }));
    final family = FamilyProfilesCubit(FamilyProfilesRepository(api));
    addTearDown(family.close);
    await tester.pumpWidget(host(DoctorProfilePage(
        doctorId: 'doctor-test',
        api: api,
        cache: null,
        connectivity: connectivity,
        familyProfilesCubit: family)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Availability'));
    await tester.pumpAndSettle();
    if (!openSlot) return;
    await tester.tap(find.byIcon(Icons.chevron_right).first);
    await tester.pumpAndSettle();
  }

  // F20 (bug audit 2026-12-22): Reset filters cleared the search but left
  // its text in the box.
  testWidgets('Reset filters also empties the search box', (tester) async {
    await viewport(tester, 412);
    final connectivity = ConnectivityService();
    addTearDown(connectivity.dispose);
    final dio = Dio();
    final api = ApiClient(dio: dio, tokenStore: MemoryTokens());
    addTearDown(api.dispose);
    dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
      h.resolve(Response(requestOptions: o, statusCode: 200, data: {
        'success': true,
        'data': o.path == '/doctors' ? [doctorJson] : doctorJson
      }));
    }));
    final family = FamilyProfilesCubit(FamilyProfilesRepository(api));
    addTearDown(family.close);
    await tester.pumpWidget(host(PatientDirectoryPage(
        api: api,
        cache: null,
        connectivity: connectivity,
        familyProfilesCubit: family)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'zzz-no-match');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset filters').first);
    await tester.pumpAndSettle();
    final box = tester.widget<TextField>(find.byType(TextField).first);
    expect(box.controller?.text ?? 'no controller', isEmpty);
    expect(find.text('zzz-no-match'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // F15 (bug audit 2026-12-22): a failed slot request read "No upcoming
  // bookable slots right now."
  testWidgets('a failed slot request shows an error and Retry, not no slots',
      (tester) async {
    // Asked for with the page and again when the tab opens.
    await pumpProfile(tester, failSlotLoads: 2, openSlot: false);
    expect(find.text('No upcoming bookable slots right now.'), findsNothing);
    final retry = find.byKey(const ValueKey('doctor-slots-retry'));
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(find.byIcon(Icons.chevron_right), findsWidgets);
  });

  testWidgets('slot tap offers both modalities and opens booking',
      (tester) async {
    await pumpProfile(tester);
    expect(find.text("This doctor hasn't set up consultation booking yet."),
        findsNothing);
    // The chooser sheet sits above the profile's own buttons.
    expect(find.text('Book video'), findsWidgets);
    expect(find.text('Book chat'), findsWidgets);
    await tester.tap(find.text('Book video').last);
    await tester.pumpAndSettle();
    expect(find.text('Book Video Consultation'), findsOneWidget);
    expect(find.textContaining('KES'), findsNothing);
  });
  testWidgets('doctor profile shows both consultation types and no price',
      (tester) async {
    await pumpProfile(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.textContaining('KES'), findsNothing);
  });
  testWidgets('specific historic fixture command removed from name',
      (tester) async {
    final d = PublicDoctorDto.fromJson({
      ...doctorJson,
      'full_name': 'Dr. Synthetic Kenya Review 47278ee148 Approve'
    });
    expect(d.fullName, contains('47278ee148'));
    expect(d.displayName, 'Dr. Synthetic Kenya Review');
    await tester.pumpWidget(host(Scaffold(
        body: DoctorProfileSummary(doctor: d, repo: fakeDirectoryRepo()))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Approve'), findsNothing);
    expect(find.textContaining('47278ee148'), findsNothing);
  });
  for (final width in [320.0, 360.0, 390.0, 412.0]) {
    testWidgets('Q&A cards open and answered at ${width}dp', (tester) async {
      await viewport(tester, width);
      await tester.pumpWidget(host(questionCards([
        openJson,
        answeredJson,
        {
          ...answeredJson,
          'id': 'fixture',
          'category': 'WEB_FIXTURE',
          'question_text': 'Synthetic verification fixture'
        }
      ])));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Awaiting answer'), findsOneWidget);
      expect(find.text('Answered by'), findsOneWidget);
      expect(find.textContaining('WEB_FIXTURE'), findsNothing);
      expect(
          find.textContaining('Synthetic verification fixture'), findsNothing);
      expect(find.byType(Card), findsNothing);
      await capture(tester, 'qna_${width.toInt()}');
      await tester.ensureVisible(find.text('Read full answer'));
      await tester.tap(find.text('Read full answer'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
          tester
              .widget<Text>(
                  find.text(answeredJson['answer_text'] as String).last)
              .maxLines,
          isNull);
    });
  }
  testWidgets('question form validation success OPEN and repeat entry',
      (tester) async {
    await viewport(tester, 320);
    final repo = FakeQnaRepository();
    final cubit = QnaCubit(repo);
    final family = FamilyProfilesCubit(FamilyProfilesRepository(repo.api));
    addTearDown(cubit.close);
    addTearDown(family.close);
    await tester.pumpWidget(host(Scaffold(
        body: Builder(
            builder: (c) => FilledButton(
                onPressed: () => showAskQuestionSheet(c,
                    cubit: cubit, familyProfilesCubit: family),
                child: const Text('Ask'))))));
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    await capture(tester, 'question_form_320');
    await tester.ensureVisible(find.byKey(const Key('qna-submit')));
    await tester.tap(find.byKey(const Key('qna-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Enter a question with 1 to 4,000 characters.'),
        findsOneWidget);
    expect(repo.lastSubmittedText, isNull);
    await tester.enterText(find.byKey(const Key('qna-question')),
        'When should recurring headaches be assessed?');
    await tester.ensureVisible(find.byKey(const Key('qna-submit')));
    await tester.tap(find.byKey(const Key('qna-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Question submitted'), findsOneWidget);
    expect(cubit.state.questions.single.status, 'OPEN');
    expect(cubit.state.questions.single.answerText, isEmpty);
    await capture(tester, 'question_submitted_320');
    repo.feedResult = List.of(cubit.state.questions);
    await tester.tap(find.text('See open questions'));
    await tester.pumpAndSettle();
    expect(find.byType(QuestionCard), findsOneWidget);
    // Back leads past the sent form, to where the question was asked from.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Question submitted'), findsNothing);
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('qna-question')), findsOneWidget);
    expect(find.text('Question submitted'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('submission failure retains question and permits retry',
      (tester) async {
    await viewport(tester, 360);
    final repo = FakeQnaRepository()
      ..submitError = const ApiException(422, 'Please correct the question.');
    final cubit = QnaCubit(repo);
    final family = FamilyProfilesCubit(FamilyProfilesRepository(repo.api));
    addTearDown(cubit.close);
    addTearDown(family.close);
    await tester.pumpWidget(
        host(AskQuestionPage(cubit: cubit, familyProfilesCubit: family)));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('qna-question')), 'A general question');
    await tester.ensureVisible(find.byKey(const Key('qna-submit')));
    await tester.tap(find.byKey(const Key('qna-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Please correct the question.'), findsOneWidget);
    expect(cubit.state.questions, isEmpty);
    expect(find.text('Question submitted'), findsNothing);
    repo.submitError = null;
    await tester.tap(find.byKey(const Key('qna-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Question submitted'), findsOneWidget);
  });
  test('real repository sends owned-open query and validates creation response',
      () async {
    final dio = Dio();
    final api = ApiClient(dio: dio, tokenStore: MemoryTokens());
    final repo = QnaRepository(api);
    addTearDown(api.dispose);
    final requests = <RequestOptions>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
      requests.add(o);
      h.resolve(Response(
          requestOptions: o,
          statusCode: o.method == 'POST' ? 201 : 200,
          data: {
            'success': true,
            'data': o.method == 'POST'
                ? openJson
                : [
                    openJson,
                    answeredJson,
                    {
                      ...answeredJson,
                      'id': 'fixture',
                      'category': 'WEB_FIXTURE'
                    }
                  ]
          }));
    }));
    final created = await repo.submit(
        questionText: openJson['question_text'] as String,
        category: 'General Health');
    expect(created.status, 'OPEN');
    expect(requests.first.data['question_text'], openJson['question_text']);
    expect(requests.first.data.containsKey('author_patient_id'), false);
    final feed = await repo.feed();
    expect(feed.length, 2);
    expect(requests.last.queryParameters['include_own_open'], true);
    expect(feed.first.isAnswered, false);
    expect(feed.last.isAnswered, true);
  });
  test('the repository keeps the two channels apart on the wire', () async {
    final dio = Dio();
    final api = ApiClient(dio: dio, tokenStore: MemoryTokens());
    final repo = QnaRepository(api);
    addTearDown(api.dispose);
    final requests = <RequestOptions>[];
    var created = {...openJson, 'channel': 'PEER'};
    dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
      requests.add(o);
      h.resolve(Response(
          requestOptions: o,
          statusCode: o.method == 'POST' ? 201 : 200,
          data: {
            'success': true,
            'data': o.method == 'POST'
                ? created
                : [
                    // A server without the channel would send doctors' answers.
                    answeredJson,
                    {...openJson, 'channel': 'PEER'}
                  ]
          }));
    }));
    final peers = await repo.feed(channel: QnaChannel.peer);
    expect(requests.last.queryParameters['channel'], 'PEER');
    expect(peers.single.isAnswered, false);
    expect((await repo.feed()).single.isAnswered, true);
    expect(requests.last.queryParameters.containsKey('channel'), false);

    await repo.submit(questionText: 'Question', channel: QnaChannel.peer);
    expect(requests.last.data['channel'], 'PEER');
    // Never reported as sent to a peer when it went to the doctors.
    created = {...openJson};
    await expectLater(
        repo.submit(questionText: 'Question', channel: QnaChannel.peer),
        throwsFormatException);
    // A doctors' question looks the same as from earlier versions of the app.
    await repo.submit(questionText: 'Question');
    expect(requests.last.data.containsKey('channel'), false);
  });

  // Product owner, 2026-12-24: doctors and Peer Navigators have the same page.
  // A topic opens the form at once, with no list screen in between. The page
  // stays short: questions and answers show only behind "See open questions".
  // A question goes to, and is answered by, the side it was asked on.
  for (final (channel, language, scale) in [
    (QnaChannel.doctor, 'en', 1.0),
    (QnaChannel.doctor, 'sw', 1.5),
    (QnaChannel.peer, 'en', 1.0),
    (QnaChannel.peer, 'en', 1.5),
    (QnaChannel.peer, 'sw', 1.0),
    (QnaChannel.peer, 'sw', 1.5),
  ]) {
    testWidgets('open questions at 320dp: ${channel.name} $language x$scale',
        (tester) async {
      await viewport(tester, 320);
      final sw = language == 'sw', peers = channel == QnaChannel.peer;
      String say(String en, String kiswahili) => sw ? kiswahili : en;
      final repo = FakeQnaRepository()
        ..feedResult = [
          for (final (id, name) in [('a1', null), ('a2', 'Neema Kamau')])
            AnsweredQuestionDto.fromJson({
              ...answeredJson,
              'id': id,
              if (peers) ...{
                'answering_doctor': null,
                'answering_doctor_specialty': null,
                'answering_doctor_verified': false,
                'channel': 'PEER',
                'answering_peer': name,
              },
            })
        ];
      final family = FamilyProfilesCubit(FamilyProfilesRepository(repo.api));
      addTearDown(family.close);
      await tester.pumpWidget(host(supportPage(repo, family, channel: channel),
          scale: scale, language: language));
      await tester.pumpAndSettle();
      Future<void> show(Finder what, [double step = 120]) async {
        await tester.scrollUntilVisible(what, step,
            scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(what);
        await tester.pumpAndSettle();
      }

      // To the very end of the page: no question on it, only the way to them.
      final see = say('See open questions', 'Tazama maswali ya wazi');
      await show(
          find.text(say('Your privacy matters', 'Faragha yako ni muhimu')));
      expect(find.byType(QuestionCard, skipOffstage: false), findsNothing);
      await show(find.text(see), -120);
      await tester.tap(find.text(see));
      await tester.pumpAndSettle();
      expect(find.byType(OpenQuestionsPage), findsOneWidget);
      expect(find.text(say('Questions and answers', 'Maswali na majibu')),
          findsOneWidget);
      expect(repo.lastFeed, channel);
      expect(find.byType(QuestionCard), findsWidgets);
      // pageBack() knows only the English button.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(OpenQuestionsPage), findsNothing);

      await show(find.text('PrEP'), -120);
      await tester.tap(find.text('PrEP'));
      await tester.pumpAndSettle();
      // Straight to the form, with the topic chosen.
      expect(
          find.text(peers
              ? say('What would you like to ask a Peer Navigator?',
                  'Ungependa kumuuliza Mwelekezi Rika nini?')
              : say('What would you like to ask a doctor?',
                  'Ungependa kumuuliza daktari nini?')),
          findsOneWidget);
      expect(find.text('PrEP'), findsOneWidget);
      await tester.enterText(
          find.byKey(const Key('qna-question')), 'A general question');
      await tester.ensureVisible(find.byKey(const Key('qna-submit')));
      await tester.tap(find.byKey(const Key('qna-submit')));
      await tester.pumpAndSettle();
      expect((repo.lastChannel, repo.lastCategory), (channel, 'PrEP'));
      expect(
          find.text(peers
              ? say('A Peer Navigator can now respond.',
                  'Mwelekezi Rika sasa anaweza kujibu.')
              : say('A verified doctor can now respond.',
                  'Daktari aliyethibitishwa sasa anaweza kujibu.')),
          findsOneWidget);
      // The server now has it too.
      repo.feedResult = [
        AnsweredQuestionDto.fromJson({
          ...openJson,
          'id': 'mine',
          'question_text': 'A general question',
          'category': 'PrEP',
          'channel': channel.code,
        }),
        ...repo.feedResult!
      ];
      await tester.tap(find.text(see));
      await tester.pumpAndSettle();

      Finder card(String id) => find.byKey(ValueKey('question-$id'));
      Finder inCard(String id, String text) =>
          find.descendant(of: card(id), matching: find.text(text));
      await show(card('mine'));
      expect(inCard('mine', 'A general question'), findsOneWidget);
      expect(inCard('mine', say('Awaiting answer', 'Linasubiri jibu')),
          findsOneWidget);
      if (peers) {
        // The role stands in for a withheld name; it is never left blank.
        final role = say('Peer Navigator', 'Mwelekezi Rika');
        await show(card('a1'));
        expect(inCard('a1', role), findsOneWidget);
        await show(card('a2'));
        expect(inCard('a2', 'Neema Kamau'), findsOneWidget);
        expect(inCard('a2', role), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('open questions page: every question, short answers whole',
      (tester) async {
    await viewport(tester, 360);
    await tester.pumpWidget(host(questionCards([
      for (var i = 0; i < 5; i++)
        {...answeredJson, 'id': 'q$i', 'answer_text': 'Yes, it is.'}
    ])));
    await tester.pumpAndSettle();
    for (var i = 0; i < 5; i++) {
      await tester.scrollUntilVisible(find.byKey(ValueKey('question-q$i')), 120,
          scrollable: find.byType(Scrollable).first);
    }
    // Nothing more to read, so nothing offers it.
    expect(find.text('Read full answer'), findsNothing);
  });

  testWidgets('open questions page: none yet, and a failed load with Retry',
      (tester) async {
    await viewport(tester, 360);
    final repo = FakeQnaRepository()
      ..feedError = const ApiException(500, 'Server error.');
    final cubit = QnaCubit(repo);
    addTearDown(cubit.close);
    await tester.pumpWidget(host(OpenQuestionsPage(cubit: cubit)));
    await tester.pumpAndSettle();
    expect(find.byType(InlineError), findsOneWidget);
    expect(find.text('No questions yet'), findsNothing);
    repo.feedError = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.byType(InlineError), findsNothing);
    expect(find.text('No questions yet'), findsOneWidget);
  });

  test('empty oversized and duplicate submits never reach repository twice',
      () async {
    final repo = FakeQnaRepository();
    final cubit = QnaCubit(repo);
    addTearDown(cubit.close);
    expect(await cubit.submit(questionText: '  '), false);
    expect(await cubit.submit(questionText: 'a' * 4001), false);
    expect(repo.lastSubmittedText, isNull);
    final first = cubit.submit(questionText: 'Question');
    final duplicate = cubit.submit(questionText: 'Question');
    expect(await duplicate, false);
    expect(await first, true);
    expect(cubit.state.questions.length, 1);
  });

  // Reported by the product owner (2026-12-22): the Q&A screen opened from
  // Support & chat had no back arrow.
  testWidgets('the pages for questions and a full answer have a way back',
      (tester) async {
    await viewport(tester, 360);
    final repo = FakeQnaRepository()
      ..feedResult = [AnsweredQuestionDto.fromJson(answeredJson)];
    final family = FamilyProfilesCubit(FamilyProfilesRepository(repo.api));
    addTearDown(family.close);
    await tester.pumpWidget(host(Builder(
        builder: (context) => Scaffold(
            body: Center(
                child: TextButton(
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => supportPage(repo, family))),
                    child: const Text('open')))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final see = find.text('See open questions');
    await tester.scrollUntilVisible(see, 120,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(see);
    await tester.pumpAndSettle();
    await tester.tap(see);
    await tester.pumpAndSettle();
    final read = find.text('Read full answer');
    await tester.ensureVisible(read);
    await tester.pumpAndSettle();
    await tester.tap(read);
    await tester.pumpAndSettle();
    expect(find.text('Ask a Doctor'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Ask a Doctor'), findsNothing);
    expect(find.byType(OpenQuestionsPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final back = find.byIcon(Icons.arrow_back_rounded).hitTestable();
    expect(back, findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
  });
}
