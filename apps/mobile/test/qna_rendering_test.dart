import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/kenyan_ring.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'hold.dart';

const profile = ProfileDto(
    name: 'Synthetic Doctor',
    license: 'SYNTH-KE-REGISTRATION-1234567890',
    hospital: 'Synthetic Clinic',
    specialty: 'General',
    verificationStatus: 'VERIFIED',
    qualifications: []);
const question = QnaDto(
    id: 'q-long',
    question:
        'This is a long community question. It needs its full text visible, with no fixed card height or horizontal clipping. How should I seek appropriate care? This paragraph repeats to exercise small phone constraints and an expanded answer editor.',
    status: 'OPEN',
    category: 'General health and wellbeing');

Widget harness(DoctorState state,
        {double textScale = 1,
        DoctorCubit? cubit,
        Widget child = const QnaPage()}) =>
    BlocProvider.value(
        value: cubit ??
            (DoctorCubit(DoctorRepository(ApiClient(dio: Dio())))..emit(state)),
        child: MaterialApp(
            theme: DoctorTokens.doctorTheme(),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!),
            home: child));

class QnaRepository extends DoctorRepository {
  QnaRepository() : super(ApiClient(dio: Dio()));
  bool conflict = false, unavailable = false;
  List<QnaDto> rows = [question];
  @override
  Future<List<QnaDto>> questions({int limit = 25, int offset = 0}) async {
    if (unavailable) {
      throw const ApiException(503, 'Internal Redis error secret');
    }
    return rows;
  }

  @override
  Future<Json> answer(String id, String answerText) async {
    rows = [
      const QnaDto(
          id: 'q-long',
          question: 'An authoritative answered question',
          status: 'ANSWERED',
          answer: 'Authoritative community answer',
          answeringDoctor: 'Synthetic Doctor B')
    ];
    if (conflict) throw const ApiException(409, 'Already answered');
    return {};
  }
}

/// Every suggested answer, in its usual order.
const suggestions = [
  'How PrEP works',
  'Daily PrEP safety',
  'HIV testing',
  'PEP within 72 hours',
  'Undetectable (U=U)',
  'Missed a dose',
  'Condoms and STIs',
];

Future<void> openQuestion(WidgetTester tester, String text) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(harness(DoctorState(
      profile: profile,
      questions: [QnaDto(id: 'q-s', question: text, status: 'OPEN')])));
  await tester.pumpAndSettle();
}

/// The suggestions as shown, from left to right.
List<String> shownOrder(WidgetTester tester) {
  double left(String label) => tester.getTopLeft(find.text(label)).dx;
  return [...suggestions]..sort((a, b) => left(a).compareTo(left(b)));
}

Future<void> tapSuggestion(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

String answerText(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

void main() {
  // Render with the app's already-bundled font and Flutter's existing icons.
  setUpAll(() async {
    final text = FontLoader('Plus Jakarta Sans')
      ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf'));
    await text.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
  for (final width in [360.0, 390.0, 412.0, 480.0]) {
    testWidgets('Q&A long registration and accessible text at $width',
        (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(harness(
          const DoctorState(profile: profile, questions: [question]),
          textScale: 2));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text(question.question), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text(question.question), findsOneWidget);
      await tester.scrollUntilVisible(find.byType(FilledButton), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [360.0, 390.0, 412.0]) {
    testWidgets(
        'Q&A editor on the opened page remains reachable above keyboard at $width',
        (tester) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = QnaRepository();
      final cubit = DoctorCubit(repo)
        ..emit(const DoctorState(profile: profile, questions: [question]));
      addTearDown(cubit.close);
      await tester.pumpWidget(harness(cubit.state,
          cubit: cubit,
          child: Builder(
              builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () => showDoctorQna(context),
                      child: const Text('Open Q&A'))))));
      await tester.tap(find.text('Open Q&A'));
      await tester.pumpAndSettle();
      expect(find.text('Open Health Q&A Triage'), findsOneWidget);
      await tester.scrollUntilVisible(find.byType(TextField), 180,
          scrollable: find.byType(Scrollable).first);
      await tester.enterText(
          find.byType(TextField), 'General community health information');
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.byType(FilledButton), 100,
          scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(tester.getBottomRight(find.byType(FilledButton)).dy,
          lessThanOrEqualTo(544));
      expect(tester.takeException(), isNull);
      if (width == 390) {
        // With the page behind it: QnaPage itself is see-through.
        await expectLater(find.byType(KenyanRingBackdrop),
            matchesGoldenFile('goldens/qna-editor-keyboard.png'));
      }
      await tester.tap(find.byType(FilledButton));
      await holdToConfirm(tester);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
    });
  }

  testWidgets('409 refreshes only Q&A and renders authoritative answer',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = QnaRepository()..conflict = true;
    final cubit = DoctorCubit(repo)
      ..emit(const DoctorState(profile: profile, questions: [question]));
    addTearDown(cubit.close);
    await tester.pumpWidget(harness(cubit.state, cubit: cubit));
    await tester.scrollUntilVisible(find.byType(TextField), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.enterText(find.byType(TextField), 'Community advice');
    await tester.ensureVisible(find.byType(FilledButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(
        find.text('This question has already been answered.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.scrollUntilVisible(find.text('Answered'), -200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Answered'));
    await tester.pumpAndSettle();
    expect(find.text('Authoritative community answer'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('successful publication with failed refresh never reopens editor',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = QnaRepository()..unavailable = true;
    final cubit = DoctorCubit(repo)
      ..emit(const DoctorState(profile: profile, questions: [question]));
    addTearDown(cubit.close);
    await tester.pumpWidget(harness(cubit.state, cubit: cubit));
    await tester.scrollUntilVisible(find.byType(TextField), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.enterText(find.byType(TextField), 'Community information');
    await tester.ensureVisible(find.byType(FilledButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(find.text('Answer published.'), findsOneWidget);
    expect(find.byType(SuccessTick), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.text('Refresh answer'), findsOneWidget);
    expect(find.textContaining('Internal Redis'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  final states = <String, DoctorState>{
    'unanswered': const DoctorState(profile: profile, questions: [
      QnaDto(
          id: 'q-short',
          question: 'How can I keep a healthy daily routine?',
          status: 'OPEN',
          category: 'General')
    ]),
    'long-question': const DoctorState(profile: profile, questions: [question]),
    'answered': const DoctorState(profile: profile, questions: [
      QnaDto(
          id: 'q-a',
          question: 'How can I stay well?',
          status: 'ANSWERED',
          answer: 'General health information from a synthetic doctor.',
          answeringDoctor: 'Synthetic Doctor')
    ]),
    'loading': const DoctorState(profile: profile, loading: true),
    'empty': const DoctorState(profile: profile),
    'error': const DoctorState(
        profile: profile, error: 'Internal SQL exception secret'),
    'offline-cache': const DoctorState(
        profile: profile, offline: true, questions: [question]),
  };
  testWidgets(
      '409 with failed refresh closes stale editor and offers safe retry',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = QnaRepository()
      ..conflict = true
      ..unavailable = true;
    final cubit = DoctorCubit(repo)
      ..emit(const DoctorState(profile: profile, questions: [question]));
    addTearDown(cubit.close);
    await tester.pumpWidget(harness(cubit.state, cubit: cubit));
    await tester.scrollUntilVisible(find.byType(TextField), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.enterText(find.byType(TextField), 'Community information');
    await tester.ensureVisible(find.byType(FilledButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await holdToConfirm(tester);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    // Another doctor answered first: no success mark for this one.
    expect(find.byType(SuccessTick), findsNothing);
    expect(find.text('Refresh answer'), findsOneWidget);
    expect(find.textContaining('Internal Redis'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('suggestions that match the question come first', (tester) async {
    await openQuestion(tester, 'The condom broke last night. What can I do?');
    expect(shownOrder(tester), [
      'PEP within 72 hours',
      'Condoms and STIs',
      'How PrEP works',
      'Daily PrEP safety',
      'HIV testing',
      'Undetectable (U=U)',
      'Missed a dose',
    ]);
  });

  // PEP only works within 72 hours, so it leads whenever it fits.
  for (final urgent in [
    'I was raped last night. Should I start PrEP?',
    'Unprotected sex two days ago, when should I test?',
  ]) {
    testWidgets('PEP comes first: $urgent', (tester) async {
      await openQuestion(tester, urgent);
      expect(shownOrder(tester).first, 'PEP within 72 hours');
    });
  }

  testWidgets('the testing advice sends a recent exposure to PEP',
      (tester) async {
    await openQuestion(tester, 'How can I stay well?');
    await tapSuggestion(tester, 'HIV testing');
    expect(answerText(tester), contains('last 72 hours'));
    expect(answerText(tester), contains('PEP'));
  });

  testWidgets('a half-written answer survives a change of tab', (tester) async {
    await openQuestion(tester, 'How can I stay well?');
    await tester.enterText(find.byType(TextField), 'Half an answer');
    await tester.pump();
    final scroll = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Answered'), -200,
        scrollable: scroll);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Answered'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Unanswered'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byType(TextField), 200,
        scrollable: scroll);
    expect(answerText(tester), 'Half an answer');
  });

  testWidgets('suggestions match whole words only', (tester) async {
    // "latest", "contest" and "party" hold "late", "test" and "art".
    await openQuestion(tester, 'Is the latest contest at the party healthy?');
    expect(shownOrder(tester), suggestions);
  });

  testWidgets('a suggestion never replaces text the doctor typed',
      (tester) async {
    await openQuestion(tester, 'How can I stay well?');
    await tester.enterText(find.byType(TextField), 'Please visit our clinic.');
    await tapSuggestion(tester, 'HIV testing');
    final joined = answerText(tester);
    expect(joined,
        startsWith('Please visit our clinic.\n\nA test is the only way'));
    // A second tap adds nothing.
    await tapSuggestion(tester, 'HIV testing');
    expect(answerText(tester), joined);

    // An untouched suggestion gives way to the next one.
    await tester.enterText(find.byType(TextField), '');
    await tapSuggestion(tester, 'HIV testing');
    await tapSuggestion(tester, 'Missed a dose');
    expect(answerText(tester), startsWith('If you miss a dose'));
    expect(answerText(tester), isNot(contains('A test is the only way')));

    // One that does not fit whole is not added, and the doctor is told.
    final long = 'word ' * 380;
    await tester.enterText(find.byType(TextField), long);
    await tapSuggestion(tester, 'HIV testing');
    expect(answerText(tester), long);
    expect(find.text('${long.length}/2000'), findsOneWidget);
    expect(find.textContaining('does not fit'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no suggestion mentions ORS or Paracetamol', (tester) async {
    await openQuestion(tester, 'How can I stay well?');
    final texts = <String>{};
    for (final label in suggestions) {
      await tapSuggestion(tester, label);
      texts.add(answerText(tester));
    }
    expect(texts, hasLength(suggestions.length));
    final old = RegExp(r'\bORS\b|paracetamol', caseSensitive: false);
    for (final text in texts) {
      expect(old.hasMatch(text), isFalse, reason: text);
    }
  });

  for (final entry in states.entries) {
    testWidgets('Q&A ${entry.key} rendered state', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(harness(entry.value,
          child: const RepaintBoundary(
              key: ValueKey('qna-render'),
              child: KenyanRingBackdrop(child: QnaPage()))));
      // Lets the entrance finish; "loading" never settles.
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.byType(Skeleton),
          entry.key == 'loading' ? findsOneWidget : findsNothing);
      if (entry.key == 'answered') {
        await tester.tap(find.text('Answered'));
        await tester.pump();
        expect(
            find.textContaining('General health information'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 900));
      }
      expect(find.textContaining('Internal SQL'), findsNothing);
      expect(tester.takeException(), isNull);
      await expectLater(find.byKey(const ValueKey('qna-render')),
          matchesGoldenFile('goldens/qna-${entry.key}.png'));
    });
  }
}
