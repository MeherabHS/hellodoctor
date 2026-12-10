// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/network/api_client.dart';
import '../../../core/network/client_error_reporter.dart';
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
      return BlogArticleDto.fromJson(Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Blogs', operation: 'load_detail');
      rethrow;
    }
  }

  Future<BlogPage> discover(
      {String search = '',
      String language = 'en',
      BlogCursor? cursor,
      int limit = 20,
      String? topic,
      bool videos = false,
      bool standaloneQuizzes = false}) async {
    try {
      final response = await api.get('/articles', query: {
        'limit': limit,
        'search': search.trim(),
        'language': language,
        if (cursor != null) 'before_time': cursor.time,
        if (cursor != null) 'before_id': cursor.id,
        if (topic != null) 'topic': topic,
        if (videos) 'kind': 'video',
        if (standaloneQuizzes && !videos) 'kind': 'quiz',
      });
      final body = response.data;
      final rows = _listData(_data(response))
          .map((e) =>
              BlogArticleDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final rawCursor = body is Map ? body['next_cursor'] : null;
      return BlogPage(
          rows,
          rawCursor is Map
              ? BlogCursor.fromJson(Map<String, dynamic>.from(rawCursor))
              : null);
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Blogs', operation: 'discover');
      rethrow;
    }
  }
}
