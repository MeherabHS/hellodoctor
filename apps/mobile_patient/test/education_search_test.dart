import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/blogs/blogs_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/blogs/blogs_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/education_topics.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/education_widgets.dart';
import 'package:hellodoctor_mobile_patient/features/patient/education/topic_articles_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/module_screens.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

class _Tokens implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

BlogArticleDto _piece(int n, String title,
        {String? topic, bool video = false, bool quiz = false}) =>
    BlogArticleDto.fromJson({
      'id': '0000000$n-0000-4000-8000-000000000000',
      'title': title,
      'summary': '',
      'body': 'Text',
      'article_type': 'ADMIN',
      'status': 'PUBLISHED',
      'published_at': '2026-12-01T08:00:00Z',
      if (topic != null) 'topic_key': topic,
      if (video) 'video_url': 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      if (quiz) 'standalone_quiz': true,
      if (quiz)
        'quiz': {
          'schema_version': 1,
          'included': true,
          'revision_id': '0000000$n-0000-4000-8000-000000000001',
          'question_count': 5
        },
    });

/// Searches as the server does and keeps what it was asked for.
class _Repo extends BlogsRepository {
  _Repo()
      : super(ApiClient(
            dio: Dio(BaseOptions(baseUrl: 'http://127.0.0.1:1/api/v1')),
            tokenStore: _Tokens()));
  final rows = [
    _piece(1, 'What PrEP is', topic: 'PREP'),
    _piece(2, 'Condoms, step by step', topic: 'CONDOMS'),
    _piece(3, 'The first month on PrEP', topic: 'PREP'),
    _piece(4, 'PrEP in two minutes', video: true),
    _piece(5, 'A first test', video: true),
    _piece(6, 'PrEP quiz', quiz: true),
    _piece(7, 'Condom quiz', quiz: true),
  ];
  final asked = <(String, String)>[];

  /// Answers wait for these, by the words searched for.
  final hold = <String, Completer<void>>{};
  bool failing = false;

  @override
  Future<BlogPage> discover(
      {String search = '',
      String language = 'en',
      BlogCursor? cursor,
      int limit = 20,
      String? topic,
      bool videos = false,
      bool standaloneQuizzes = false}) async {
    final kind = standaloneQuizzes
        ? 'quiz'
        : videos
            ? 'video'
            : 'article';
    asked.add((kind, search));
    await hold[search]?.future;
    if (failing) throw const ApiException(503, 'Service unavailable');
    return BlogPage(
        rows
            .where((a) =>
                (a.standaloneQuiz
                        ? 'quiz'
                        : a.isVideo
                            ? 'video'
                            : 'article') ==
                    kind &&
                (topic == null || a.topicKey == topic) &&
                a.title.toLowerCase().contains(search.toLowerCase()))
            .toList(),
        null);
  }

  @override
  Future<List<int>> cover(String id) async => throw StateError('no cover');
}

const _nav = PatientShellNav(
    openServices: _noop, openMessages: _noop, openProfile: _noop, select: _sel);
void _noop() {}
void _sel(int _) {}

Widget _host(Widget child, {String language = 'en'}) => MaterialApp(
    locale: Locale(language),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: child);

Future<void> _type(WidgetTester tester, String words) async {
  await tester.enterText(find.byType(TextField), words);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the words stay while the tab changes, each tab finds its own',
      (tester) async {
    final repo = _Repo();
    await tester.pumpWidget(_host(EducationHubPage(nav: _nav, repo: repo)));
    await tester.pumpAndSettle();
    expect(find.text('Search articles…'), findsOneWidget);
    expect(find.text('HIV Basics'), findsOneWidget);

    await _type(tester, ' prep ');
    expect(find.text('HIV Basics'), findsNothing);
    expect(find.text('What PrEP is'), findsOneWidget);
    expect(find.text('The first month on PrEP'), findsOneWidget);
    expect(find.text('Condoms, step by step'), findsNothing);
    expect(repo.asked, [('article', 'prep')]);

    await tester.tap(find.text('Videos'));
    await tester.pumpAndSettle();
    expect(find.text('PrEP in two minutes'), findsOneWidget);
    expect(find.text('A first test'), findsNothing);
    await tester.tap(find.text('Quizzes'));
    await tester.pumpAndSettle();
    expect(find.text('PrEP quiz'), findsOneWidget);
    expect(find.text('Condom quiz'), findsNothing);
    expect(repo.asked.every((a) => a.$2 == 'prep'), isTrue);

    // There is no audio to search.
    await tester.tap(find.text('Audio'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.text('Learn'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(find.text('HIV Basics'), findsOneWidget);
  });

  testWidgets('nothing found says so, in the language of the app',
      (tester) async {
    final repo = _Repo();
    await tester.pumpWidget(
        _host(EducationHubPage(nav: _nav, repo: repo), language: 'sw'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Video'));
    await tester.pumpAndSettle();
    await _type(tester, 'malaria');
    expect(find.text('Hakuna kilichopatikana kwa “malaria”'), findsOneWidget);
    expect(find.text('Bado hakuna video'), findsNothing);
    await _type(tester, '');
    expect(find.text('A first test'), findsOneWidget);
  });

  for (final language in ['en', 'sw']) {
    testWidgets('fits a small phone with large text in $language',
        (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await tester.pumpWidget(_host(EducationHubPage(nav: _nav, repo: _Repo()),
          language: language));
      await tester.pumpAndSettle();
      await _type(tester, 'prep');
      expect(tester.takeException(), isNull);
      for (final tab
          in language == 'en' ? ['Videos', 'Quizzes'] : ['Video', 'Maswali']) {
        await tester.ensureVisible(find.text(tab));
        await tester.tap(find.text(tab));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: tab);
      }
      await _type(tester, 'a very long search that finds nothing at all');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a topic is searched on its own', (tester) async {
    final repo = _Repo();
    await tester.pumpWidget(_host(
        TopicArticlesPage(topic: EducationTopic.prep, repo: repo, nav: _nav)));
    await tester.pumpAndSettle();
    expect(find.text('Articles (2)'), findsOneWidget);
    await _type(tester, 'month');
    expect(find.text('Articles (1)'), findsOneWidget);
    expect(find.text('The first month on PrEP'), findsOneWidget);
    await _type(tester, 'condom');
    expect(find.text('Nothing found for “condom”'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('a topic without articles has no search box', (tester) async {
    await tester.pumpWidget(_host(TopicArticlesPage(
        topic: EducationTopic.stigma, repo: _Repo(), nav: _nav)));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });

  /// Waits for what is expected, not for a fixed time: a busy computer is late.
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  test('one request for a word, and a late answer never replaces a newer one',
      () async {
    final repo = _Repo();
    final feed = EduFeedController(repo);
    addTearDown(feed.dispose);
    await feed.load(language: 'en');
    for (final words in ['c', 'co', 'con']) {
      feed.search(words, language: 'en');
    }
    expect(feed.loading, isTrue);
    expect(feed.items, isEmpty);
    repo.hold['con'] = Completer();
    await until(() => repo.asked.length > 1);
    expect(repo.asked, [('article', ''), ('article', 'con')]);

    feed.search('prep', language: 'en');
    await until(() => feed.items.isNotEmpty);
    expect(feed.items.length, 2);
    repo.hold['con']!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(feed.items.length, 2);
    expect((feed.loading, feed.failed), (false, false));
  });

  test('a search that fails can be tried again', () async {
    final repo = _Repo()..failing = true;
    final feed = EduFeedController(repo)..query = 'prep';
    addTearDown(feed.dispose);
    await feed.load(language: 'en');
    expect((feed.failed, feed.loading), (true, false));
    repo.failing = false;
    await feed.load(language: 'en');
    expect((feed.failed, feed.items.length), (false, 2));
  });
}
