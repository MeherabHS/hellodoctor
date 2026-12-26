// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/care_colors.dart';
import '../../core/theme/care_glass.dart';
import '../../core/widgets/refresh_line.dart';
import '../../core/widgets/doctor_widgets.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/motion.dart';
import 'articles_repository.dart';

Widget doctorArticleEditor(ApiClient api, DoctorArticle article) =>
    _ArticleEditor(repo: ArticlesRepository(api), initial: article);

void openDoctorArticleEditor(BuildContext context, ApiClient api) {
  Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => _ArticleEditor(repo: ArticlesRepository(api))));
}

class DoctorArticlesPage extends StatefulWidget {
  const DoctorArticlesPage({super.key, required this.api});
  final ApiClient api;
  @override
  State<DoctorArticlesPage> createState() => _ArticlesState();
}

class _ArticlesState extends State<DoctorArticlesPage> {
  late final repo = ArticlesRepository(widget.api);
  late List<DoctorArticle> rows = repo.saved ?? [];
  bool loading = true, more = false;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool append = false}) async {
    if (mounted) {
      setState(() {
        loading = true;
        error = null;
      });
    }
    try {
      final next = await repo.list(offset: append ? rows.length : 0);
      if (mounted) {
        setState(() {
          rows = append ? [...rows, ...next] : next;
          more = next.length == 20;
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => error = e.userMessage);
      }
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Articles are unavailable. Please retry.');
      }
    } finally {
      if (mounted) {
        setState(() => loading = false);
      }
    }
  }

  Future<void> open([DoctorArticle? article]) async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => _ArticleEditor(repo: repo, initial: article)));
    if (mounted) await load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('My Articles'), actions: [
        IconButton(
            onPressed: loading ? null : () => load(),
            icon: const Icon(Icons.refresh))
      ]),
      floatingActionButton: FloatingActionButton.extended(
          backgroundColor: context.care.primary,
          foregroundColor: Colors.white,
          onPressed: () => open(),
          icon: const Icon(Icons.edit_note),
          label: const Text('New article')),
      body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
          children: [
            Text(
                'Write educational content related to your specialty. Publish directly to the patient feed.',
                style: TextStyle(height: 1.4, color: context.care.slate)),
            SizedBox(
                height: 14,
                child: Center(
                    child:
                        RefreshLine(refreshing: loading && rows.isNotEmpty))),
            if (error != null) InlineError(error!, onRetry: () => load()),
            if (loading && rows.isEmpty)
              const Skeleton(padding: EdgeInsets.zero),
            if (!loading && rows.isEmpty && error == null)
              Appear(
                  child: GlassCard(
                      padding: const EdgeInsets.all(18),
                      child: Row(children: [
                        GlassIconTile(Icons.edit_note,
                            color: context.care.primaryInk),
                        const SizedBox(width: 14),
                        const Expanded(
                            child: Text(
                                'No articles yet. Create your first draft.')),
                      ]))),
            for (final (i, a) in rows.indexed)
              Appear(
                  key: ValueKey('article-${a.id}'),
                  index: i,
                  child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _ArticleRow(a, onTap: () => open(a)))),
            if (more)
              TextButton(
                  onPressed: loading ? null : () => load(append: true),
                  child: const Text('Load more')),
          ]));
}

/// One of the doctor's articles: title, status and summary.
class _ArticleRow extends StatelessWidget {
  const _ArticleRow(this.article, {required this.onTap});
  final DoctorArticle article;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final published = article.status == 'PUBLISHED';
    return GlassCard(
        onTap: onTap,
        radius: 18,
        padding: const EdgeInsets.all(14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          GlassIconTile(Icons.article_outlined, color: context.care.primaryInk),
          const SizedBox(width: 14),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(article.title,
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: context.care.navy)),
                const SizedBox(height: 6),
                StatusChip(article.status,
                    color: published ? null : context.glass.capsule,
                    textColor: published ? null : context.care.slate),
                const SizedBox(height: 6),
                Text(article.summary,
                    style: TextStyle(
                        fontSize: 13.5,
                        height: 1.35,
                        color: context.care.slate)),
              ])),
          const SizedBox(width: 6),
          Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Icon(Icons.chevron_right, color: context.care.navy)),
        ]));
  }
}

class _ArticleEditor extends StatefulWidget {
  const _ArticleEditor({required this.repo, this.initial});
  final ArticlesRepository repo;
  final DoctorArticle? initial;
  @override
  State<_ArticleEditor> createState() => _EditorState();
}

class _EditorState extends State<_ArticleEditor> {
  final form = GlobalKey<FormState>();
  final creationKey = articleCreationKey();
  late DoctorArticle? article = widget.initial;
  late final title = TextEditingController(text: article?.title);
  late final summary = TextEditingController(text: article?.summary);
  late final body = TextEditingController(text: article?.body);
  late final references =
      TextEditingController(text: article?.references.join('\n'));
  bool busy = false;
  String? error, notice;
  @override
  void dispose() {
    title.dispose();
    summary.dispose();
    body.dispose();
    references.dispose();
    super.dispose();
  }

  Future<void> save(bool publish) async {
    if (busy || !form.currentState!.validate()) return;
    final refs = references.text
        .split('\n')
        .map((r) => r.trim())
        .where((r) => r.isNotEmpty)
        .toList();
    if (refs.length > 10 || refs.any((r) => r.runes.length > 500)) {
      setState(
          () => error = 'Include at most 10 references of 1–500 characters.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
      notice = null;
    });
    try {
      final saved = await widget.repo
          .save(article: article, creationKey: creationKey, content: {
        'title': title.text.trim(),
        'summary': summary.text.trim(),
        'body': body.text.trim(),
        'references_list': refs
      });
      if (!mounted) return;
      setState(() => article = saved);
      if (publish) {
        final published = await widget.repo.transition(saved, publish: true);
        if (!mounted) return;
        setState(() => article = published);
      }
      if (mounted) {
        setState(() => notice = publish
            ? 'Published to the patient feed.'
            : article!.status == 'PUBLISHED'
                ? 'Published article updated.'
                : 'Draft saved.');
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => error = e.userMessage);
      }
    } catch (_) {
      if (mounted) {
        setState(() =>
            error = 'Could not save. Refresh the article before retrying.');
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  Future<void> reload() async {
    if (busy || article == null) return;
    setState(() {
      busy = true;
      error = null;
      notice = null;
    });
    try {
      final next = await widget.repo.get(article!.id);
      if (!mounted) return;
      setState(() {
        article = next;
        title.text = next.title;
        summary.text = next.summary;
        body.text = next.body;
        references.text = next.references.join('\n');
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => error = e.userMessage);
      }
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Unable to reload article.');
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  Future<void> archive() async {
    if (busy || article == null) return;
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('Archive article?'),
                content: const Text('It will leave the published feed.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: const Text('Archive'))
                ]));
    if (confirmed != true || !mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final next = await widget.repo.transition(article!, publish: false);
      if (mounted) {
        setState(() {
          article = next;
          notice = 'Article archived.';
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => error = e.userMessage);
      }
    } catch (_) {
      if (mounted) {
        setState(() =>
            error = 'Unable to archive article. Refresh before retrying.');
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  Widget field(String label, TextEditingController controller, int max,
          {int lines = 1}) =>
      Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: TextFormField(
              controller: controller,
              readOnly: busy || !(article?.editable ?? true),
              maxLength: max,
              minLines: lines,
              maxLines: lines + 4,
              decoration: InputDecoration(labelText: label),
              validator: (value) => value == null || value.trim().isEmpty
                  ? '$label is required.'
                  : value.trim().runes.length > max
                      ? '$label exceeds $max characters.'
                      : null));
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Article'), actions: [
        if (article != null)
          IconButton(
              onPressed: busy ? null : reload,
              tooltip: 'Reload latest',
              icon: const Icon(Icons.refresh))
      ]),
      body: Form(
          key: form,
          child: Appear(
              child: ListView(
// Clear of Android's own buttons.
                  padding: EdgeInsets.fromLTRB(
                      18, 18, 18, 18 + MediaQuery.paddingOf(context).bottom),
                  children: [
                Align(
                    alignment: Alignment.centerLeft,
                    child: StatusChip(
                        '${article?.status ?? 'DRAFT'}${article == null ? '' : ' · ${article!.specialty}'}')),
                const SizedBox(height: 16),
                field('Title', title, 160),
                field('Summary', summary, 600, lines: 3),
                field('Article', body, 30000, lines: 12),
                TextField(
                    controller: references,
                    readOnly: busy || !(article?.editable ?? true),
                    minLines: 2,
                    maxLines: 6,
                    decoration: const InputDecoration(
                        labelText: 'References (optional, one per line)')),
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: GlassCard(
                        radius: 16,
                        padding: const EdgeInsets.all(14),
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.info_outline,
                                  size: 20, color: context.care.primaryInk),
                              const SizedBox(width: 10),
                              Expanded(
                                  child: Text(
                                      'Use general educational content without identifiable patient information. Articles do not replace an individual consultation.',
                                      style: TextStyle(
                                          height: 1.4,
                                          color: context.care.slate))),
                            ]))),
                if (error != null)
                  Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                if (notice != null)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(children: [
                        SuccessTick(
                            key: ValueKey(notice),
                            size: 26,
                            color: context.care.primaryInk),
                        const SizedBox(width: 10),
                        Expanded(
                            child: Text(notice!,
                                style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: context.care.primaryInk))),
                      ])),
                if (busy) const LinearProgressIndicator(),
                if (article?.editable ?? true)
                  OutlinedButton(
                      onPressed: busy ? null : () => save(false),
                      child: Text(article?.status == 'PUBLISHED'
                          ? 'Update published article'
                          : 'Save draft')),
                if (article?.publishable ?? true)
                  FilledButton(
                      onPressed: busy ? null : () => save(true),
                      child: const Text('Publish')),
                if (article != null && article!.editable)
                  TextButton(
                      onPressed: busy ? null : archive,
                      child: const Text('Archive')),
              ]))));
}
