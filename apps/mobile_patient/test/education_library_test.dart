import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/cache/encrypted_file_store.dart';
import 'package:hellodoctor_mobile_patient/core/cache/first_preparation.dart';
import 'package:hellodoctor_mobile_patient/core/cache/saved_content.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/blogs/blog_detail_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/blogs/blogs_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/blogs/blogs_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/education_library.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/education_tabs.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/education_topics.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/topic_articles_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'fake_server.dart';

class _Tokens implements TokenStore {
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

String _id(int n) => '00000000-0000-4000-8000-${'$n'.padLeft(12, '0')}';

Map<String, dynamic> _article(int n,
        {String topic = 'PREP', String? video, bool quiz = false}) =>
    {
      'id': _id(n),
      'article_type': 'ADMIN',
      'status': 'PUBLISHED',
      'title': 'Article $n',
      'title_sw': 'Makala $n',
      'body': n == 7 ? 'Take it with food.' : 'Text of article $n.',
      'body_sw': 'Maandishi ya makala $n.',
      'published_at': '2026-12-01T09:00:00Z',
      'topic_key': topic,
      'video_url': video,
      'standalone_quiz': quiz,
      if (quiz)
        'quiz': {
          'schema_version': 1,
          'included': true,
          'revision_id': _id(900 + n),
          'question_count': 3
        },
    };

/// HIV Prevention & Sexual Health Education opens without internet (product
/// owner, 2027-01-01).
void main() {
  late Directory phone;
  late _Tokens tokens;
  late FakeServer server;
  late BlogsRepository repo;
  late List<Map<String, dynamic>> articles;
  final pause = FirstPreparation.pause;

  EncryptedFileStore store() => EncryptedFileStore(tokens,
      folder: 'education_library',
      keyName: 'key',
      maxTotalBytes: 1 << 20,
      directory: () async => Directory('${phone.path}/library'));

  setUp(() {
    FirstPreparation.pause = Duration.zero;
    phone = Directory.systemTemp.createTempSync('education');
    tokens = _Tokens();
    articles = [
      for (var n = 1; n <= 70; n++)
        _article(n, topic: n.isEven ? 'PREP' : 'CONDOMS')
    ];
    server = FakeServer();
    server.answers['GET /articles'] = (Map<String, dynamic> q) {
      if (q['kind'] == 'video') {
        return [
          _article(101, video: 'https://www.youtube.com/watch?v=abcdefghijk')
        ];
      }
      if (q['kind'] == 'quiz') return [_article(102, quiz: true)];
      final from = q['before_id'] == null
          ? 0
          : articles.indexWhere((a) => a['id'] == q['before_id']) + 1;
      return articles
          .where((a) => q['topic'] == null || a['topic_key'] == q['topic'])
          .skip(from)
          .take(q['limit'] as int)
          .toList();
    };
    server.nextCursor = (q, rows) => rows is List && rows.length == q['limit']
        ? {
            'before_time': '2026-12-01T09:00:00Z',
            'before_id': (rows.last as Map)['id']
          }
        : null;
    repo = BlogsRepository(server.api);
    EducationLibrary.library.store = store();
  });

  tearDown(() async {
    FirstPreparation.pause = pause;
    EducationLibrary.library.clock = DateTime.now;
    EducationLibrary.library.store = null;
    await SavedContent.clear();
    try {
      phone.deleteSync(recursive: true);
    } on FileSystemException {/* Windows may still hold it */}
  });

  test('everything published is there without a connection, also later on',
      () async {
    expect(await EducationLibrary.refresh(repo), isTrue);
    expect(server.asked, List.filled(4, 'GET /articles'),
        reason: '70 articles in two pages, the videos and the quizzes');

    // The app is opened again, without internet, and no page was ever open.
    EducationLibrary.library.store = store();
    await EducationLibrary.library.read;
    server.lost = true;
    final all = await repo.discover(limit: 20);
    expect((all.saved, all.items.length, all.next), (true, 70, null));
    expect((await repo.discover(topic: 'PREP')).items.map((a) => a.title).first,
        'Article 2');
    expect((await repo.discover(videos: true)).items.single.isVideo, isTrue);
    expect(
        (await repo.discover(standaloneQuizzes: true))
            .items
            .single
            .standaloneQuiz,
        isTrue);
    expect((await repo.discover(search: 'WITH food')).items.single.title,
        'Article 7');
    expect(
        (await repo.discover(search: 'maandishi ya makala 12', language: 'sw'))
            .items
            .single
            .titleSw,
        'Makala 12');
    expect(repo.savedDetail(_id(33))?.body, 'Text of article 33.');
  });

  test('a list half read goes on where it stopped', () async {
    await EducationLibrary.refresh(repo);
    final first = await repo.discover(limit: 20);
    expect((first.saved, first.items.length), (false, 20));
    server.lost = true;
    final rest = await repo.discover(limit: 20, cursor: first.next);
    expect(rest.items.map((a) => a.title).first, 'Article 21');
    expect(rest.items.length, 50);
  });

  test(
      'a corrected or withdrawn article is corrected or gone after the next '
      'refresh, which is not sooner than a day', () async {
    await EducationLibrary.refresh(repo);
    // Read today, so the page's own copy is there as well.
    server.answers['GET /articles/${_id(1)}'] = articles[0];
    await repo.detail(_id(1));
    await repo.discover(topic: 'CONDOMS');
    articles.removeAt(0);
    articles[0] = {...articles[0], 'body': 'Corrected.'};
    final asked = server.asked.length;
    expect(await EducationLibrary.refresh(repo), isFalse);
    expect(server.asked.length, asked);

    EducationLibrary.library.clock =
        () => DateTime.now().add(const Duration(hours: 25));
    expect(await EducationLibrary.refresh(repo), isTrue);
    expect(repo.savedDetail(_id(1)), isNull);
    expect(repo.savedDetail(_id(2))?.body, 'Corrected.');
    expect(
        repo
            .savedPage(language: 'en', limit: 20, topic: 'CONDOMS')!
            .items
            .map((a) => a.id),
        isNot(contains(_id(1))));
  });

  test('a refresh that breaks off changes nothing', () async {
    await EducationLibrary.refresh(repo);
    EducationLibrary.library.clock =
        () => DateTime.now().add(const Duration(hours: 25));
    articles = [];
    final good =
        server.answers['GET /articles'] as Function(Map<String, dynamic>);
    server.answers['GET /articles'] =
        (Map<String, dynamic> q) => q['kind'] == 'quiz' ? 503 : good(q);
    expect(await EducationLibrary.refresh(repo), isFalse);
    expect(EducationLibrary.page(language: 'en')!.items.length, 70);
  });

  test('sign-out leaves nothing, also of a refresh still under way', () async {
    await EducationLibrary.refresh(repo);
    expect(File('${phone.path}/library').parent.listSync(), isNotEmpty);
    EducationLibrary.library.clock =
        () => DateTime.now().add(const Duration(hours: 25));
    server.slow();
    final late = EducationLibrary.refresh(repo);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await EducationLibrary.library.clear();
    server.go();
    expect(await late, isFalse);
    expect(EducationLibrary.library.ready.value, isFalse);
    final folder = Directory('${phone.path}/library');
    expect(folder.existsSync() ? folder.listSync() : const [], isEmpty);
    EducationLibrary.library.store = store();
    await EducationLibrary.library.read;
    expect(EducationLibrary.library.ready.value, isFalse);
  });

  test('only a missing answer is replaced, never a refusal', () async {
    await EducationLibrary.refresh(repo);
    for (final refused in [401, 403, 404, 429]) {
      server.answers['GET /articles'] = refused;
      await expectLater(repo.discover(), throwsA(isA<ApiException>()));
    }
    server.answers['GET /articles'] = 503;
    expect((await repo.discover()).saved, isTrue);
  });

  Future<void> show(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => EducationLibrary.refresh(repo));
    server.lost = true;
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: page));
    await tester.pumpAndSettle();
  }

  const copy = 'You are offline. This is the copy saved on your phone.';

  testWidgets('a topic and its article can be read, and it says what it is',
      (tester) async {
    await show(
        tester,
        TopicArticlesPage(
            topic: EducationTopic.prep,
            repo: repo,
            nav: PatientShellNav(
                openServices: () {},
                openMessages: () {},
                openProfile: () {},
                select: (_) {})));
    expect(find.text('Articles (35)'), findsOneWidget);
    expect(find.text(copy), findsOneWidget);
    await tester.tap(find.text('Article 2'));
    await tester.pumpAndSettle();
    expect(find.byType(BlogDetailPage), findsOneWidget);
    expect(find.text('Text of article 2.'), findsOneWidget);

    // The connection is back: the list is the server's again.
    await tester.pageBack();
    await tester.pumpAndSettle();
    server.lost = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text(copy), findsNothing);
  });

  testWidgets('all articles and the search', (tester) async {
    await show(tester, BlogsPage(repo: repo));
    expect(find.text('Article 1'), findsOneWidget);
    expect(find.text(copy), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'with food');
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.text('Article 7'), findsOneWidget);
    expect(find.text('Article 1'), findsNothing);
  });

  testWidgets('a video is listed, and says that it needs the internet',
      (tester) async {
    await show(
        tester,
        Scaffold(
            body: SingleChildScrollView(
                child: EduTabFeed(kind: EduTabKind.videos, repo: repo))));
    await tester.tap(find.text('Article 101'));
    await tester.pump();
    expect(find.text('This service needs an internet connection.'),
        findsOneWidget);
  });
}
