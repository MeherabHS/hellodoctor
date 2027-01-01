// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/cache/offline_library.dart';
import '../../../core/network/api_client.dart';
import 'facility_models.dart';

/// Facilities & Services without internet: every published facility with its
/// address, telephone and opening hours ([OfflineLibrary]). Open or closed is
/// worked out from those hours ([FacilityDto.statusNow]), never from an old
/// answer.
class FacilityLibrary {
  FacilityLibrary._();

  static final library = OfflineLibrary('facility_library',
      path: '/facilities',
      show: (rows) =>
          _all = OfflineLibrary.parsed(rows['all'], FacilityDto.fromJson));

  static const _most = 1000;
  static List<FacilityDto> _all = const [];

  static Future<bool> refresh(ApiClient api, {bool Function()? still}) =>
      library.refresh((goOn) async {
        final all = <dynamic>[];
        int? next = 0;
        do {
          final body = (await api
                  .get('/facilities', query: {'limit': 50, 'offset': next}))
              .data as Map;
          final page = body['data'] as List;
          all.addAll(page);
          next = page.isEmpty ? null : body['next_offset'] as int?;
          if (!await goOn()) return const {};
        } while (next != null && all.length < _most);
        return {'all': all};
      }, still: still);

  /// What the server would list, from the phone; null when nothing is saved.
  static FacilityPage? page(FacilityFilter filter, {int offset = 0}) {
    if (!library.ready.value) return null;
    final words = filter.search.trim().toLowerCase();
    final codes = filter.serviceCodes;
    bool has(String text) => text.toLowerCase().contains(words);
    final found = [
      for (final f in _all)
        if ((words.isEmpty ||
                has('${f.name} ${f.location} ${f.county}') ||
                f.services
                    .any((s) => has('${s.nameEn} ${s.nameSw} ${s.code}'))) &&
            (codes.isEmpty || f.services.any((s) => codes.contains(s.code))) &&
            (!filter.youthFriendly || f.youthFriendly))
          f
    ];
    return FacilityPage(found.skip(offset).toList(), found.length, null,
        saved: true);
  }
}
