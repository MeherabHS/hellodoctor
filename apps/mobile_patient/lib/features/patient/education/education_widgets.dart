// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/l10n/kenya_time.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/empty_art.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../l10n/app_localizations.dart';
import '../blogs/blogs_models.dart';
import '../blogs/blogs_repository.dart';
import '../modules/afya_module_widgets.dart';
import 'education_topics.dart';

/// Colours sampled from the product owner's education flows
/// (`docs/design/education/flow-*.png`).
class EduColors {
  static const heading = Color(0xFF0B2A3F); // "Articles (5)", titles
  static const sectionGreen = Color(0xFF0F7B2B); // reader section headings
  static const checkGreen = Color(0xFF1E9638); // reader list ticks
  static const chipBg = Color(0xFFD7F6E4);
  static const meta = Color(0xFF33485A);
  static const divider = Color(0xFFE6ECEF);
  static const field = Color(0xFFF1F4F8); // search box, as on Facilities
}

/// "Nov 10, 2026" in Kenya time, localized.
String eduDate(BuildContext context, DateTime instant) =>
    DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag())
        .format(kenyaTime(instant.toUtc()));

/// Topic banner: native title and description over the topic's colour, with
/// the topic artwork (cropped from the reference) on the right. The artwork's
/// left edge fades into the card so no seam shows on any width.
class TopicBanner extends StatelessWidget {
  const TopicBanner({super.key, required this.topic});
  final EducationTopic topic;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
      child: Container(
        decoration: BoxDecoration(
            gradient: LinearGradient(
                colors: [topic.bannerColor, topic.bannerArtEdge])),
        child: Stack(children: [
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: topic.bannerArtWidth,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (r) => const LinearGradient(
                  colors: [Colors.transparent, Colors.black],
                  stops: [0, .16]).createShader(r),
              child: Image.asset(topic.bannerAsset,
                  fit: BoxFit.cover,
                  alignment: Alignment.centerRight,
                  filterQuality: FilterQuality.medium,
                  excludeFromSemantics: true),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(18, 22, topic.bannerArtWidth - 6, 22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 82),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(topic.title(l),
                        style: const TextStyle(
                            fontSize: 24,
                            letterSpacing: -.3,
                            height: 1.15,
                            fontWeight: FontWeight.w800,
                            color: EduColors.heading)),
                    const SizedBox(height: 6),
                    Text(topic.bannerDescription(l),
                        style: const TextStyle(
                            fontSize: 14,
                            height: 1.35,
                            color: EduColors.heading)),
                  ]),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Empty state: illustration on top, title and message below, in a tinted
/// rounded card. Used per topic (its own art) and per tab (Videos, Quizzes,
/// Audio).
class EduEmptyCard extends StatelessWidget {
  const EduEmptyCard(
      {super.key,
      required this.asset,
      required this.color,
      required this.title,
      required this.body,
      this.artHeight});
  final String asset;
  final Color color;
  final String title, body;

  /// Fixed height for small interim artwork; null = full card width.
  final double? artHeight;

  /// Width over height of each full-width picture. Its space is kept before
  /// it is unpacked, so the words under it never jump down.
  static const artRatios = {
    'assets/education/tab_empty_videos.webp': 862 / 406,
    'assets/education/tab_empty_quizzes.webp': 862 / 406,
    'assets/education/tab_empty_audio.webp': 862 / 412,
    'assets/education/empty_condoms.webp': 872 / 403,
    'assets/education/empty_hiv_basics.webp': 872 / 451,
    'assets/education/empty_prep.webp': 872 / 447,
    'assets/education/empty_relationships.webp': 872 / 448,
    'assets/education/empty_srh.webp': 872 / 452,
    'assets/education/empty_stigma.webp': 872 / 401,
  };
  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
        ),
        clipBehavior: Clip.antiAlias,
        padding: const EdgeInsets.only(bottom: 26),
        child: Column(children: [
          if (artHeight == null)
            // The crop's bottom rows are a slightly different tint from the
            // card below; the card's colour comes in over them so no seam
            // shows (the same result as fading them, without a mask layer).
            DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                  gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [color.withValues(alpha: 0), color],
                      stops: const [.86, 1])),
              child: AspectRatio(
                aspectRatio: artRatios[asset] ?? 2.1,
                child: Image.asset(asset,
                    fit: BoxFit.fitWidth,
                    filterQuality: FilterQuality.medium,
                    excludeFromSemantics: true),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Image.asset(asset,
                  height: artHeight,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.medium,
                  excludeFromSemantics: true),
            ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(children: [
              Text(title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      color: EduColors.heading)),
              const SizedBox(height: 8),
              Text(body,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 15, height: 1.4, color: EduColors.heading)),
            ]),
          ),
        ]),
      );
}

/// Square thumbnail: the article's authenticated cover (memory only, never a
/// disk cache), else the topic artwork.
class EduThumb extends StatefulWidget {
  const EduThumb(
      {super.key,
      required this.article,
      required this.repo,
      required this.fallback,
      this.size = 66});
  final BlogArticleDto article;
  final BlogsRepository repo;
  final String fallback;
  final double size;
  @override
  State<EduThumb> createState() => _EduThumbState();
}

class _EduThumbState extends State<EduThumb> {
  Future<Uint8List?>? _bytes;
  @override
  void initState() {
    super.initState();
    _bytes = _load();
  }

  /// A list can reuse this widget for another article, or the article can
  /// get a new cover: load again then, rather than keep showing the previous
  /// cover (bug audit F17).
  @override
  void didUpdateWidget(EduThumb old) {
    super.didUpdateWidget(old);
    if (old.article.id != widget.article.id ||
        old.article.coverImageId != widget.article.coverImageId) {
      _bytes = _load();
    }
  }

  Future<Uint8List?>? _load() => widget.article.hasCover
      ? widget.repo.coverOnce(widget.article.id, widget.article.coverImageId!)
      : null;

  @override
  Widget build(BuildContext context) {
    final fallback =
        AfyaArt(widget.fallback, width: widget.size, height: widget.size);
    if (_bytes == null) return fallback;
    return FutureBuilder<Uint8List?>(
        future: _bytes,
        initialData: widget.repo
            .savedCover(widget.article.id, widget.article.coverImageId!),
        builder: (context, s) => s.hasData
            ? ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.memory(s.data!,
                    width: widget.size,
                    height: widget.size,
                    fit: BoxFit.cover,
                    cacheWidth: 240,
                    errorBuilder: (_, __, ___) => fallback))
            : fallback);
  }
}

/// Clock "5 min read" · calendar "Nov 10, 2026".
class EduMetaRow extends StatelessWidget {
  const EduMetaRow({super.key, required this.article, this.size = 12.5});
  final BlogArticleDto article;
  final double size;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final language = Localizations.localeOf(context).languageCode;
    final style = TextStyle(fontSize: size, color: EduColors.meta);
    return Wrap(
        spacing: 14,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.schedule_rounded, size: size + 3, color: EduColors.meta),
            const SizedBox(width: 5),
            Flexible(
                child: Text(l.eduMinRead(article.readMinutesFor(language)),
                    style: style)),
          ]),
          if (article.publishedAt != null)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.calendar_today_outlined,
                  size: size + 1, color: EduColors.meta),
              const SizedBox(width: 5),
              Flexible(
                  child: Text(eduDate(context, article.publishedAt!),
                      style: style)),
            ]),
        ]);
  }
}

/// One article row of a topic list (flows, middle panel).
class EduArticleRow extends StatelessWidget {
  const EduArticleRow(
      {super.key,
      required this.article,
      required this.repo,
      required this.fallbackArt,
      required this.onTap,
      this.trailingMeta});
  final BlogArticleDto article;
  final BlogsRepository repo;
  final String fallbackArt;
  final VoidCallback onTap;

  /// Replaces the read-time row (Quizzes tab: question count).
  final Widget? trailingMeta;
  @override
  Widget build(BuildContext context) {
    final language = Localizations.localeOf(context).languageCode;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: EduColors.divider))),
        child: Row(children: [
          EduThumb(article: article, repo: repo, fallback: fallbackArt),
          const SizedBox(width: 14),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(article.titleFor(language),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15,
                      height: 1.25,
                      fontWeight: FontWeight.w800,
                      color: EduColors.heading)),
              const SizedBox(height: 7),
              trailingMeta ?? EduMetaRow(article: article),
            ]),
          ),
          const Icon(Icons.chevron_right_rounded,
              size: 26, color: EduColors.heading),
        ]),
      ),
    );
  }
}

/// A video row: thumbnail with a play badge; tapping opens YouTube outside the
/// app. Only the backend's canonical YouTube URL is ever opened.
class EduVideoRow extends StatelessWidget {
  const EduVideoRow(
      {super.key,
      required this.video,
      required this.repo,
      required this.fallbackArt,
      this.offline = false});
  final BlogArticleDto video;

  /// A video is not on the phone: without a connection it cannot play.
  final bool offline;
  final BlogsRepository repo;
  final String fallbackArt;

  Future<void> _open(BuildContext context) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (offline) {
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l.offlineNeedsInternet)));
      return;
    }
    var opened = false;
    try {
      opened = await launchUrl(video.videoUrl!,
          mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened) {
      messenger?.showSnackBar(SnackBar(content: Text(l.eduVideoOpenFailed)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final language = Localizations.localeOf(context).languageCode;
    return Semantics(
      button: true,
      label: '${video.titleFor(language)}. ${l.eduWatchOnYouTube}',
      excludeSemantics: true,
      child: InkWell(
        onTap: () => _open(context),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: EduColors.divider))),
          child: Row(children: [
            Stack(alignment: Alignment.center, children: [
              EduThumb(article: video, repo: repo, fallback: fallbackArt),
              Container(
                width: 30,
                height: 30,
                decoration: const BoxDecoration(
                    color: Color(0xCC000000), shape: BoxShape.circle),
                child: const Icon(Icons.play_arrow_rounded,
                    color: Colors.white, size: 22),
              ),
            ]),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(video.titleFor(language),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 15,
                            height: 1.25,
                            fontWeight: FontWeight.w800,
                            color: EduColors.heading)),
                    const SizedBox(height: 7),
                    Row(children: [
                      const Icon(Icons.smart_display_outlined,
                          size: 16, color: Color(0xFFD32F2F)),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(l.eduWatchOnYouTube,
                            style: const TextStyle(
                                fontSize: 12.5, color: EduColors.meta)),
                      ),
                    ]),
                  ]),
            ),
            const Icon(Icons.open_in_new_rounded,
                size: 20, color: EduColors.heading),
          ]),
        ),
      ),
    );
  }
}

/// The search box of the education pages, the same as on Facilities.
class EduSearchField extends StatelessWidget {
  const EduSearchField(
      {super.key,
      required this.controller,
      required this.hint,
      required this.onChanged});
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) => TextField(
            controller: controller,
            onChanged: onChanged,
            textInputAction: TextInputAction.search,
            maxLength: 160,
            decoration: InputDecoration(
              counterText: '',
              hintText: hint,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: controller.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: AppLocalizations.of(context).eduSearchClear,
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        controller.clear();
                        onChanged('');
                      }),
              filled: true,
              fillColor: EduColors.field,
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(28),
                  borderSide: BorderSide.none),
            ),
          ));
}

/// Nothing on the server matches the words typed.
class EduNothingFound extends StatelessWidget {
  const EduNothingFound({super.key, required this.query});
  final String query;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return EmptyState(
        icon: Icons.search_off_rounded,
        character: AfyaCharacter.girl,
        title: l.eduSearchNothing(query),
        message: l.eduSearchTryAnother);
  }
}

/// Loads a server-filtered feed page by page.
class EduFeedController extends ChangeNotifier {
  EduFeedController(this.repo,
      {this.topic, this.videos = false, this.standaloneQuizzes = false});
  final BlogsRepository repo;
  final String? topic;
  final bool videos;

  /// Standalone quizzes (Admin Quiz Manager) instead of articles.
  final bool standaloneQuizzes;

  /// What the list is searched for; empty is the whole list.
  String query = '';
  Timer? _debounce;

  final items = <BlogArticleDto>[];
  BlogCursor? _next;

  /// [loaded] is true once there is an answer to show, also an empty one.
  bool loading = false, failed = false, loaded = false;

  /// The server gave no answer: what is listed is kept on the phone.
  bool saved = false;
  bool get hasMore => _next != null;

  /// A load can end after the tab is gone; it must not notify then (bug
  /// audit F28: notifying a disposed controller throws).
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    super.dispose();
  }

  bool _refreshing = false;
  int _round = 0;

  /// Searches titles and texts on the server, a moment after the last letter.
  /// Without words the whole list is back at once.
  void search(String value, {required String language}) {
    final words = value.trim();
    if (words == query) return;
    query = words;
    _debounce?.cancel();
    _round++; // What is still on its way answers the words before.
    if (words.isEmpty) {
      loading = false;
      load(language: language);
      return;
    }
    items.clear();
    _next = null;
    loading = true;
    loaded = failed = false;
    notifyListeners();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      loading = false;
      load(language: language);
    });
  }

  /// The list as it is now, while it stays on screen: every page shown so far
  /// is asked for again and replaced in one step. A failure changes nothing.
  Future<void> refresh(String language) async {
    if (loading || _refreshing) return;
    if (!loaded) return load(language: language);
    _refreshing = true;
    final round = _round;
    try {
      final fresh = <BlogArticleDto>[];
      BlogCursor? next;
      do {
        final page = await repo.discover(
            search: query,
            language: language,
            cursor: next,
            limit: 50,
            topic: topic,
            videos: videos,
            standaloneQuizzes: standaloneQuizzes);
        if (page.saved) return; // no answer: nothing changes
        fresh.addAll(page.items);
        next = page.next;
      } while (next != null && fresh.length < items.length);
      // Loaded again meanwhile (another language, or the next page).
      if (_disposed || round != _round) return;
      items
        ..clear()
        ..addAll(fresh);
      _next = next;
      failed = saved = false;
      notifyListeners();
    } catch (_) {
      // The next time.
    } finally {
      _refreshing = false;
    }
  }

  Future<void> load({required String language, bool more = false}) async {
    if (loading) return;
    loading = true;
    final round = ++_round;
    failed = false;
    if (!more) {
      // A list opened again shows its last first page at once and refreshes
      // it quietly, instead of an empty page with a loading circle.
      final last = query.isEmpty
          ? repo.savedPage(
              language: language,
              limit: 50,
              topic: topic,
              videos: videos,
              standaloneQuizzes: standaloneQuizzes)
          : null;
      items
        ..clear()
        ..addAll(last?.items ?? const []);
      _next = last?.next;
      loaded = last != null;
    }
    notifyListeners();
    try {
      final page = await repo.discover(
          search: query,
          language: language,
          cursor: more ? _next : null,
          limit: 50,
          topic: topic,
          videos: videos,
          standaloneQuizzes: standaloneQuizzes);
      if (round != _round) return;
      if (!more) items.clear();
      items.addAll(page.items);
      _next = page.next;
      loaded = true;
      saved = page.saved;
    } catch (_) {
      if (round == _round) failed = true;
    } finally {
      if (round == _round) {
        loading = false;
        if (!_disposed) notifyListeners();
      }
    }
  }
}

class EduErrorPanel extends StatelessWidget {
  const EduErrorPanel({super.key, required this.onRetry});
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(children: [
        const Icon(Icons.wifi_off_rounded, color: PatientTokens.textSub),
        const SizedBox(height: 8),
        Text(l.eduLoadError,
            textAlign: TextAlign.center,
            style: const TextStyle(color: PatientTokens.textSub)),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: onRetry, child: Text(l.eduRetry)),
      ]),
    );
  }
}
