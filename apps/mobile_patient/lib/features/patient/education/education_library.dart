// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/cache/first_preparation.dart';
import '../../../core/cache/offline_library.dart';
import '../blogs/blogs_models.dart';
import '../blogs/blogs_repository.dart';

/// HIV Prevention & Sexual Health Education without internet: every published
/// article, in English and Swahili ([OfflineLibrary]).
///
/// Videos play on YouTube and quiz answers are checked by the server: of
/// those only the lists are here.
class EducationLibrary {
  EducationLibrary._();

  static final library = OfflineLibrary('education_library',
      path: '/articles',
      show: (rows) => _lists = {
            for (final kind in _kinds)
              kind: OfflineLibrary.parsed(rows[kind], BlogArticleDto.fromJson)
          });

  static const _kinds = ['article', 'video', 'quiz'];
  static const _perKind = 500, _covers = 60;
  static Map<String, List<BlogArticleDto>> _lists = const {};

  static Future<bool> refresh(BlogsRepository repo, {bool Function()? still}) =>
      library.refresh((goOn) async {
        final rows = <String, List<dynamic>>{};
        for (final kind in _kinds) {
          final all = rows[kind] = <dynamic>[];
          Map<String, dynamic>? next;
          do {
            final body = (await repo.api.get('/articles', query: {
              'limit': 50,
              'language': 'en', // every row has both languages
              if (kind != 'article') 'kind': kind,
              ...?next,
            }))
                .data as Map;
            final page = body['data'] as List;
            all.addAll(page);
            final cursor = body['next_cursor'];
            next = cursor is Map && page.isNotEmpty
                ? {
                    'before_time': cursor['before_time'],
                    'before_id': cursor['before_id']
                  }
                : null;
            if (!await goOn()) return const {};
          } while (next != null && all.length < _perKind);
        }
        return rows;
      }, still: still);

  /// The newest covers too, where data costs nothing. A cover that is on the
  /// phone already is not fetched again.
  static Future<void> pictures(
      BlogsRepository repo, bool Function() still) async {
    if (!await FirstPreparation.onWifi()) return;
    for (final a in _all.where((a) => a.hasCover).take(_covers).toList()) {
      if (!still() || !library.ready.value) return;
      try {
        await repo.coverOnce(a.id, a.coverImageId!);
      } catch (_) {/* without its picture */}
      await Future<void>.delayed(FirstPreparation.pause);
    }
  }

  static Iterable<BlogArticleDto> get _all => _lists.values.expand((l) => l);

  static BlogArticleDto? article(String id) =>
      _all.where((a) => a.id == id).firstOrNull;

  /// What the server would list, from the phone; null when nothing is saved.
  /// [after]: the last one that is shown already.
  static BlogPage? page(
      {required String language,
      String search = '',
      String? after,
      String? topic,
      bool videos = false,
      bool standaloneQuizzes = false}) {
    if (!library.ready.value) return null;
    final words = search.trim().toLowerCase();
    Iterable<BlogArticleDto> found = _lists[videos
            ? 'video'
            : standaloneQuizzes
                ? 'quiz'
                : 'article'] ??
        const [];
    if (after != null) {
      found = found.skipWhile((a) => a.id != after).skip(1);
    }
    return BlogPage([
      for (final a in found)
        if ((topic == null || a.topicKey == topic) &&
            (words.isEmpty ||
                '${a.titleFor(language)} ${a.summaryFor(language)} '
                        '${a.bodyFor(language)}'
                    .toLowerCase()
                    .contains(words)))
          a
    ], null, saved: true);
  }
}
