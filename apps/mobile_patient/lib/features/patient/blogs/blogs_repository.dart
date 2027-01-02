// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:typed_data';

import '../../../core/cache/offline_library.dart';
import '../../../core/cache/saved_content.dart';
import '../../../core/cache/saved_photos.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/client_error_reporter.dart';
import '../education/education_library.dart';
import 'blogs_models.dart';
import 'quiz_repository.dart';

/// Published articles, authenticated covers, and bounded server discovery.
/// The legacy feed method remains available to existing callers.
class BlogsRepository {
  BlogsRepository(this.api, {ArticleQuizRepository? quizzes})
      : quizzes = quizzes ?? ArticleQuizRepository(api);
  final ApiClient api;
  final ArticleQuizRepository quizzes;

  Future<List<int>> cover(String id) {
    if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) {
      throw const FormatException('Invalid article ID.');
    }
    return api.getBytes('/articles/$id/cover');
  }

  static String _coverKey(String id, String mediaId) =>
      '/articles/$id/cover?v=$mediaId';

  /// The cover, when it is already in memory.
  Uint8List? savedCover(String id, String mediaId) =>
      SavedPhotos.peek(_coverKey(id, mediaId));

  /// The cover from memory, the phone or, the first time, the API. A new
  /// cover has a new [mediaId].
  Future<Uint8List?> coverOnce(String id, String mediaId) =>
      SavedPhotos.load(_coverKey(id, mediaId), () => cover(id),
          fixed: true, shrink: true);

  dynamic _data(dynamic r) {
    final body = r.data;
    if (body is Map && body.containsKey('data')) return body['data'];
    return body;
  }

  List<dynamic> _listData(dynamic value) {
    if (value is List) return value;
    throw const FormatException('Unexpected response shape.');
  }

  Future<List<BlogArticleDto>> feed({int? limit, int? offset}) async {
    try {
      final raw = _listData(_data(await api.get('/articles', query: {
        if (limit != null) 'limit': limit,
        if (offset != null) 'offset': offset,
      })));
      return raw
          .map((e) =>
              BlogArticleDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Blogs', operation: 'load');
      rethrow;
    }
  }

  Future<BlogArticleDto> detail(String id) async {
    try {
      final raw = _data(await api.get('/articles/$id'));
      SavedContent.write('/articles/$id', raw);
      return BlogArticleDto.fromJson(Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Blogs', operation: 'load_detail');
      rethrow;
    }
  }

  /// The article as it is now, or null when it has not changed.
  Future<BlogArticleDto?> newer(String id) async {
    final raw = _data(await api.get('/articles/$id'));
    return SavedContent.write('/articles/$id', raw)
        ? BlogArticleDto.fromJson(Map<String, dynamic>.from(raw as Map))
        : null;
  }

  /// The article as last read, or from the library on the phone.
  BlogArticleDto? savedDetail(String id) =>
      SavedContent.one('/articles/$id', BlogArticleDto.fromJson) ??
      EducationLibrary.article(id);

  static Map<String, dynamic> _listQuery(
          {String search = '',
          required String language,
          BlogCursor? cursor,
          required int limit,
          String? topic,
          bool videos = false,
          bool standaloneQuizzes = false}) =>
      {
        'limit': limit,
        'search': search.trim(),
        'language': language,
        if (cursor != null) 'before_time': cursor.time,
        if (cursor != null) 'before_id': cursor.id,
        if (topic != null) 'topic': topic,
        if (videos) 'kind': 'video',
        if (standaloneQuizzes && !videos) 'kind': 'quiz',
      };

  static BlogPage _page(Map<String, dynamic> body) {
    final cursor = body['next_cursor'];
    return BlogPage(
        [
          for (final e in body['data'] as List)
            BlogArticleDto.fromJson(Map<String, dynamic>.from(e as Map))
        ],
        cursor is Map
            ? BlogCursor.fromJson(Map<String, dynamic>.from(cursor))
            : null);
  }

  /// The first page of a list as last loaded, or from the library on the
  /// phone, to show while it loads again.
  BlogPage? savedPage(
          {required String language,
          required int limit,
          String? topic,
          bool videos = false,
          bool standaloneQuizzes = false}) =>
      SavedContent.one(
          SavedContent.keyOf(
              '/articles',
              _listQuery(
                  language: language,
                  limit: limit,
                  topic: topic,
                  videos: videos,
                  standaloneQuizzes: standaloneQuizzes)),
          _page) ??
      EducationLibrary.page(
          language: language,
          topic: topic,
          videos: videos,
          standaloneQuizzes: standaloneQuizzes);

  /// One page from the server. When it cannot be reached: everything that
  /// fits from the library on the phone ([BlogPage.saved]), if there is one.
  Future<BlogPage> discover(
      {String search = '',
      String language = 'en',
      BlogCursor? cursor,
      int limit = 20,
      String? topic,
      bool videos = false,
      bool standaloneQuizzes = false}) async {
    try {
      final query = _listQuery(
          search: search,
          language: language,
          cursor: cursor,
          limit: limit,
          topic: topic,
          videos: videos,
          standaloneQuizzes: standaloneQuizzes);
      final response = await api.get('/articles', query: query);
      final body = response.data;
      final rows = _listData(_data(response))
          .map((e) =>
              BlogArticleDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final rawCursor = body is Map ? body['next_cursor'] : null;
      if (cursor == null && search.trim().isEmpty) {
        SavedContent.write(SavedContent.keyOf('/articles', query),
            {'data': _data(response), 'next_cursor': rawCursor});
      }
      return BlogPage(
          rows,
          rawCursor is Map
              ? BlogCursor.fromJson(Map<String, dynamic>.from(rawCursor))
              : null);
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Blogs', operation: 'discover');
      if (noAnswer(error)) {
        final saved = EducationLibrary.page(
            search: search,
            language: language,
            after: cursor?.id,
            topic: topic,
            videos: videos,
            standaloneQuizzes: standaloneQuizzes);
        if (saved != null) return saved;
      }
      rethrow;
    }
  }
}
