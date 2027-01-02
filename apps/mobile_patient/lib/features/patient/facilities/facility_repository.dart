// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:typed_data';

import '../../../core/cache/offline_library.dart';
import '../../../core/cache/saved_content.dart';
import '../../../core/cache/saved_photos.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/client_error_reporter.dart';
import 'facility_library.dart';
import 'facility_models.dart';

/// Published facilities. Photos are fetched through the authenticated API and
/// kept on the phone under their versioned path, so a new Admin photo (new
/// path) is fetched without an app update.
class FacilityRepository {
  FacilityRepository(this.api);
  final ApiClient api;

  dynamic _data(dynamic body) =>
      body is Map && body.containsKey('data') ? body['data'] : body;

  static Map<String, dynamic> _query(
          FacilityFilter filter, int offset, int limit) =>
      {
        'limit': limit,
        'offset': offset,
        if (filter.search.trim().isNotEmpty) 'search': filter.search.trim(),
        if (filter.serviceCodes.isNotEmpty)
          'services': filter.serviceCodes.join(','),
        if (filter.youthFriendly) 'youth_friendly': true,
      };

  FacilityPage _page(dynamic body) {
    final rows = _data(body);
    if (rows is! List) throw const FormatException('Unexpected response.');
    return FacilityPage(
      [
        for (final r in rows)
          if (r is Map) FacilityDto.fromJson(Map<String, dynamic>.from(r)),
      ],
      body is Map && body['total'] is int ? body['total'] as int : rows.length,
      body is Map && body['next_offset'] is int
          ? body['next_offset'] as int
          : null,
    );
  }

  /// The first page as last loaded, or from the library on the phone, to show
  /// while it loads again.
  FacilityPage? saved(FacilityFilter filter, {int limit = 20}) {
    final body = SavedContent.peek(
        SavedContent.keyOf('/facilities', _query(filter, 0, limit)));
    try {
      if (body != null) return _page(body);
    } catch (_) {/* saved by another version of the app */}
    return FacilityLibrary.page(filter);
  }

  /// One page from the server. When it cannot be reached: everything that
  /// fits from the library on the phone ([FacilityPage.saved]), if there is
  /// one.
  Future<FacilityPage> list(FacilityFilter filter,
      {int offset = 0, int limit = 20}) async {
    try {
      final query = _query(filter, offset, limit);
      final response = await api.get('/facilities', query: query);
      final page = _page(response.data);
      if (offset == 0 && filter.search.trim().isEmpty) {
        SavedContent.write(
            SavedContent.keyOf('/facilities', query), response.data);
      }
      return page;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Facilities', operation: 'list');
      final saved =
          noAnswer(error) ? FacilityLibrary.page(filter, offset: offset) : null;
      if (saved != null) return saved;
      rethrow;
    }
  }

  Future<FacilityDto> detail(String id) async {
    try {
      final raw = _data((await api.get('/facilities/$id')).data);
      return FacilityDto.fromJson(Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Facilities', operation: 'detail');
      rethrow;
    }
  }

  /// The photo, when it is already in memory.
  Uint8List? cachedPhoto(String path) => SavedPhotos.peek(path);

  /// The photo from memory, the phone or, the first time, the API. The path
  /// carries the photo's version, so it never has to be asked for again.
  Future<Uint8List?> photo(String path) =>
      SavedPhotos.load(path, () => api.getBytes(path),
          fixed: true, shrink: true);
}
