// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../../core/widgets/stale_note.dart';
import '../../../core/network/keep_fresh.dart';

import '../../../l10n/app_localizations.dart';
import '../blogs/blog_detail_page.dart';
import '../blogs/blogs_repository.dart';
import 'education_topics.dart';
import 'education_widgets.dart';

/// Hub tab content for Videos (published YouTube entries) and Quizzes, each
/// with its empty state. Quizzes lists standalone quizzes (Admin Quiz Manager)
/// first, then published articles that include a quiz. All from the server.
/// Articles are what a search on the Learn tab finds, in every topic.
enum EduTabKind { articles, videos, quizzes }

class EduTabFeed extends StatefulWidget {
  const EduTabFeed(
      {super.key, required this.kind, required this.repo, this.query = ''});
  final EduTabKind kind;
  final BlogsRepository repo;

  /// The words in the page's search box.
  final String query;
  @override
  State<EduTabFeed> createState() => _EduTabFeedState();
}

class _EduTabFeedState extends State<EduTabFeed> {
  late final EduFeedController _feed =
      EduFeedController(widget.repo, videos: widget.kind == EduTabKind.videos);

  /// Quizzes tab only: quizzes that are not attached to an article.
  late final EduFeedController? _standalone = widget.kind == EduTabKind.quizzes
      ? EduFeedController(widget.repo, standaloneQuizzes: true)
      : null;
  String? _language;

  @override
  void initState() {
    super.initState();
    _feed.query = widget.query.trim();
    _standalone?.query = widget.query.trim();
  }

  @override
  void didUpdateWidget(EduTabFeed old) {
    super.didUpdateWidget(old);
    _feed.search(widget.query, language: _language!);
    _standalone?.search(widget.query, language: _language!);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final language = Localizations.localeOf(context).languageCode;
    if (language != _language) {
      _language = language;
      _feed.load(language: language);
      _standalone?.load(language: language);
    }
  }

  @override
  void dispose() {
    _feed.dispose();
    _standalone?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final videos = widget.kind == EduTabKind.videos;
    final standalone = _standalone;
    return KeepFresh(
        refresh: () async {
          final language = _language!;
          await _feed.refresh(language);
          await standalone?.refresh(language);
        },
        child: ListenableBuilder(
          listenable:
              Listenable.merge([_feed, if (standalone != null) standalone]),
          builder: (context, _) {
            final waiting = (_feed.loading && !_feed.loaded) ||
                (standalone != null &&
                    standalone.loading &&
                    !standalone.loaded);
            final items = switch (widget.kind) {
              EduTabKind.articles => _feed.items,
              EduTabKind.videos => _feed.items.where((a) => a.isVideo).toList(),
              EduTabKind.quizzes => [
                  ...?standalone?.items.where((a) => a.quiz != null),
                  ..._feed.items.where((a) => a.quiz != null),
                ],
            };
            if (waiting && items.isEmpty) {
              return const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()));
            }
            if (_feed.failed && _feed.items.isEmpty) {
              return EduErrorPanel(onRetry: _retryFailed);
            }
            // Quizzes come from two requests; a failed standalone request is an
            // error, not "no quizzes" (bug audit F16).
            final standaloneFailed = standalone != null &&
                standalone.failed &&
                standalone.items.isEmpty;
            if (items.isEmpty && standaloneFailed) {
              return EduErrorPanel(onRetry: _retryFailed);
            }
            if (items.isEmpty && !_feed.hasMore && _feed.query.isNotEmpty) {
              return EduNothingFound(query: _feed.query);
            }
            if (items.isEmpty && !_feed.hasMore) {
              return videos
                  ? EduEmptyCard(
                      asset: 'assets/education/tab_empty_videos.webp',
                      color: const Color(0xFFEAF6FE),
                      title: l.eduNoVideosTitle,
                      body: l.eduNoVideosBody)
                  : EduEmptyCard(
                      asset: 'assets/education/tab_empty_quizzes.webp',
                      color: const Color(0xFFF1EDFE),
                      title: l.eduNoQuizzesTitle,
                      body: l.eduNoQuizzesBody);
            }
            return Column(children: [
              // Also when the list shown is the last one that loaded.
              if (standaloneFailed ||
                  _feed.failed ||
                  (standalone?.failed ?? false) ||
                  _feed.saved ||
                  (standalone?.saved ?? false))
                StaleNote(
                    key: const ValueKey('edu-quizzes-partial'),
                    error: l.eduLoadError,
                    saved: !_feed.failed && !(standalone?.failed ?? false),
                    onRetry: _retryFailed),
              const Divider(height: 1, color: EduColors.divider),
              for (final a in items)
                if (videos)
                  EduVideoRow(
                      video: a,
                      repo: widget.repo,
                      offline: _feed.saved,
                      fallbackArt: _art(a.topicKey))
                else
                  EduArticleRow(
                      article: a,
                      repo: widget.repo,
                      fallbackArt: _art(a.topicKey),
                      trailingMeta: widget.kind == EduTabKind.articles
                          ? null
                          : Row(children: [
                              const Icon(Icons.quiz_outlined,
                                  size: 16, color: EduColors.meta),
                              const SizedBox(width: 5),
                              Flexible(
                                  child: Text(
                                      l.eduQuizQuestions(a.quiz!.questionCount),
                                      style: const TextStyle(
                                          fontSize: 12.5,
                                          color: EduColors.meta))),
                            ]),
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => BlogDetailPage(
                              articleId: a.id, repo: widget.repo)))),
              if (_feed.hasMore)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: OutlinedButton(
                      onPressed: _feed.loading
                          ? null
                          : () => _feed.load(language: _language!, more: true),
                      child: Text(l.eduLoadMore)),
                ),
            ]);
          },
        ));
  }

  /// Reloads whichever request failed or was answered from the phone.
  void _retryFailed() {
    for (final feed in [_feed, _standalone]) {
      if (feed != null && (feed.failed || feed.saved)) {
        feed.load(language: _language!);
      }
    }
  }

  String _art(String? topicKey) =>
      EducationTopic.fromApiKey(topicKey)?.thumbnail ?? 'topic_hiv_basics';
}

/// Audio has no content model yet; this is its honest empty state.
class EduAudioEmpty extends StatelessWidget {
  const EduAudioEmpty({super.key});
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return EduEmptyCard(
        asset: 'assets/education/tab_empty_audio.webp',
        color: const Color(0xFFFEECEF),
        title: l.eduNoAudioTitle,
        body: l.eduNoAudioBody);
  }
}
