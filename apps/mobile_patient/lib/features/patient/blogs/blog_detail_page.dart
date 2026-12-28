// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/keep_fresh.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../l10n/app_localizations.dart';
import 'blogs_models.dart';
import 'blogs_repository.dart';
import 'article_content.dart';
import 'article_quiz_section.dart';
import '../education/education_topics.dart';
import '../education/education_widgets.dart';
import '../../../core/utils/initials.dart';
import '../../../core/widgets/appear.dart';

/// Existing article detail flow: Doctor plain text/references are preserved;
/// Admin content uses safe Markdown, localized metadata and authenticated covers.
class BlogDetailPage extends StatefulWidget {
  const BlogDetailPage(
      {super.key, required this.articleId, required this.repo});
  final String articleId;
  final BlogsRepository repo;

  @override
  State<BlogDetailPage> createState() => _BlogDetailPageState();
}

class _BlogDetailPageState extends State<BlogDetailPage> {
  late Future<BlogArticleDto> _future;

  /// The article as last read, on screen while it loads again.
  late BlogArticleDto? _known = widget.repo.savedDetail(widget.articleId);

  @override
  void initState() {
    super.initState();
    _future = widget.repo.detail(widget.articleId);
  }

  /// An edited article changes on the open page; one taken off the server
  /// leaves it. Nothing is rebuilt otherwise: a video or a quiz goes on.
  Future<void> _refresh() async {
    try {
      final article = await widget.repo.newer(widget.articleId);
      if (!mounted || article == null) return;
      setState(() {
        _known = article;
        _future = SynchronousFuture(article);
      });
    } on ApiException catch (e) {
      if (mounted && e.status == 404) {
        setState(() {
          _future = Future.error(e)..ignore();
        });
      }
    } catch (_) {/* the next time */}
  }

  /// Reader per the product owner's article designs (flows, right panel):
  /// the article title in the header, cover, large title, topic chip, read
  /// time and date, then the body with green section headings and tick
  /// bullets. Bookmark and Share are not shown: there is no bookmark store
  /// and articles need sign-in, so neither could work honestly yet.
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final language = Localizations.localeOf(context).languageCode;
    return FutureBuilder<BlogArticleDto>(
      future: _future,
      builder: (context, snapshot) {
        final article = snapshot.data ?? _known;
        return Scaffold(
          backgroundColor: PatientTokens.bg,
          body: SafeArea(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 16, 4),
                child: Row(children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    tooltip:
                        MaterialLocalizations.of(context).backButtonTooltip,
                    icon: const Icon(Icons.arrow_back_rounded,
                        size: 24, color: EduColors.heading),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                      child: Text(
                          article?.titleFor(language) ?? l10n.blogsTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 17,
                              height: 1.25,
                              fontWeight: FontWeight.w800,
                              color: EduColors.heading))),
                ]),
              ),
              Expanded(
                  child: KeepFresh(
                      refresh: _refresh,
                      child: Appear(
                          child: _body(context, snapshot, l10n, language)))),
            ]),
          ),
        );
      },
    );
  }

  Widget _body(BuildContext context, AsyncSnapshot<BlogArticleDto> snapshot,
      AppLocalizations l10n, String language) {
    final done = snapshot.connectionState == ConnectionState.done;
    final error = done ? snapshot.error : null;
    // Without a connection a saved article can still be read; one the server
    // no longer publishes cannot.
    if (error != null &&
        (_known == null || error is! ApiException || error.status != null)) {
      return ErrorPanel(l10n.blogsDetailLoadError,
          onRetry: () => setState(() {
                _future = widget.repo.detail(widget.articleId)..ignore();
              }));
    }
    final article = snapshot.data ?? _known;
    if (article == null) {
      return ListView(
        padding: const EdgeInsets.all(18),
        children: const [SkeletonBlock(height: 200)],
      );
    }
    final topic = EducationTopic.fromApiKey(article.topicKey);
    final chip = topic?.title(l10n) ?? article.categoryFor(language);
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 32),
      children: [
        if (article.hasCover)
          ArticleCover(
              articleId: article.id,
              mediaId: article.coverImageId!,
              repo: widget.repo),
        Text(article.titleFor(language),
            style: const TextStyle(
                fontSize: 26,
                height: 1.15,
                fontWeight: FontWeight.w800,
                color: EduColors.heading)),
        if (chip.isNotEmpty) ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                  color: EduColors.chipBg,
                  borderRadius: BorderRadius.circular(20)),
              child: Text(chip,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: EduColors.sectionGreen)),
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (article.standaloneQuiz && article.quiz != null)
          Row(children: [
            const Icon(Icons.quiz_outlined, size: 17, color: EduColors.meta),
            const SizedBox(width: 5),
            Text(l10n.eduQuizQuestions(article.quiz!.questionCount),
                style: const TextStyle(fontSize: 14, color: EduColors.meta)),
          ])
        else
          EduMetaRow(article: article, size: 14),
        if (!article.isAdmin) ...[
          const SizedBox(height: 10),
          Row(children: [
            CircleAvatar(
              radius: 14,
              backgroundColor: PatientTokens.primaryLight,
              child: Text(_initialsOf(article.authorName),
                  style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: PatientTokens.primaryDark)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text('${article.authorName} • ${article.specialty}',
                  style: const TextStyle(
                      fontSize: 12, color: PatientTokens.textSub)),
            ),
          ]),
        ],
        const Divider(height: 28, color: EduColors.divider),
        if (!article.isAdmin)
          Text(article.summaryFor(language),
              style: const TextStyle(
                  fontSize: 13,
                  fontStyle: FontStyle.italic,
                  color: PatientTokens.textSub,
                  height: 1.5)),
        if (article.contentFormat == 'markdown')
          ArticleMarkdown(body: article.bodyFor(language))
        else
          Text(article.bodyFor(language),
              style: const TextStyle(
                  fontSize: 14.5, color: EduColors.heading, height: 1.45)),
        if (article.referencesList.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(l10n.blogsReferences,
              style: const TextStyle(
                  fontWeight: FontWeight.w800, color: PatientTokens.text)),
          const SizedBox(height: 8),
          for (final ref in article.referencesList)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text('• $ref',
                  style: const TextStyle(
                      fontSize: 11.5, color: PatientTokens.textSub)),
            ),
        ],
        if (article.isAdmin && article.quiz != null) ...[
          const SizedBox(height: 24),
          ArticleQuizSection(
              key: ValueKey(article.quiz!.revisionId),
              articleId: article.id,
              publication: article.quiz!,
              repository: widget.repo.quizzes,
              standalone: article.standaloneQuiz,
              onRefreshArticle: () => setState(
                  () => _future = widget.repo.detail(widget.articleId))),
        ],
      ],
    );
  }

  String _initialsOf(String name) => nameInitials(name);
}
