// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/// Facilities & Services: published facilities from `GET /facilities`.
/// The server computes open/closed status from its own clock in the facility's
/// time zone; the app formats it, and works it out itself only once that answer
/// has become old ([FacilityDto.statusNow]).
library;

import '../../../core/time/server_clock.dart';

typedef Json = Map<String, dynamic>;

const facilityWeekdays = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];

class FacilityService {
  const FacilityService(
      {required this.code,
      required this.nameEn,
      required this.nameSw,
      required this.iconKey});
  final String code, nameEn, nameSw, iconKey;
  String nameFor(String language) =>
      language == 'sw' && nameSw.isNotEmpty ? nameSw : nameEn;
  factory FacilityService.fromJson(Json j) => FacilityService(
      code: '${j['code'] ?? ''}',
      nameEn: '${j['name_en'] ?? ''}',
      nameSw: '${j['name_sw'] ?? ''}',
      iconKey: '${j['icon_key'] ?? ''}');
}

class FacilityPeriod {
  const FacilityPeriod(this.open, this.close, {this.overnight = false});
  final String open, close;
  final bool overnight;
}

class FacilityDayHours {
  const FacilityDayHours({this.allDay = false, this.periods = const []});
  final bool allDay;
  final List<FacilityPeriod> periods;
  bool get closed => !allDay && periods.isEmpty;
}

enum FacilityOpenState { open, closed, open24Hours, hoursNotAvailable }

class FacilityStatus {
  const FacilityStatus({
    required this.state,
    required this.today,
    this.nextChangeAt,
    this.nextChangeLocalTime,
    this.nextChangeDayOffset,
    this.nextChangeWeekday,
  });
  final FacilityOpenState state;

  /// Facility-local weekday now (MON…SUN), for highlighting the schedule.
  final String today;
  final DateTime? nextChangeAt;

  /// Facility-local "HH:MM".
  final String? nextChangeLocalTime;
  final int? nextChangeDayOffset;
  final String? nextChangeWeekday;

  static FacilityStatus parse(dynamic raw) {
    final j = raw is Map ? Json.from(raw) : const <String, dynamic>{};
    final state = switch (j['state']) {
      'OPEN' => FacilityOpenState.open,
      'CLOSED' => FacilityOpenState.closed,
      'OPEN_24_HOURS' => FacilityOpenState.open24Hours,
      _ => FacilityOpenState.hoursNotAvailable,
    };
    final time = j['next_change_local_time'];
    return FacilityStatus(
      state: state,
      today: facilityWeekdays.contains(j['today']) ? j['today'] as String : '',
      nextChangeAt: DateTime.tryParse('${j['next_change_at'] ?? ''}'),
      nextChangeLocalTime:
          time is String && RegExp(r'^\d{2}:\d{2}$').hasMatch(time)
              ? time
              : null,
      nextChangeDayOffset: j['next_change_day_offset'] is int
          ? j['next_change_day_offset'] as int
          : null,
      nextChangeWeekday: facilityWeekdays.contains(j['next_change_weekday'])
          ? j['next_change_weekday'] as String
          : null,
    );
  }
}

/// Facilities keep Kenya's time.
const _kenya = Duration(hours: 3);

/// Open or closed at [now]. Mirrors `compute_status` in
/// services/backend/src/domain/facilities.rs; keep both in step.
FacilityStatus facilityStatusAt(
    Map<String, FacilityDayHours>? hours, DateTime now) {
  final local = now.toUtc().add(_kenya);
  final midnight = DateTime.utc(local.year, local.month, local.day);
  final minute = local.hour * 60 + local.minute;
  final today = facilityWeekdays[local.weekday - 1];
  if (hours == null || hours.isEmpty) {
    return FacilityStatus(
        state: FacilityOpenState.hoursNotAvailable, today: today);
  }
  int at(String time) =>
      int.parse(time.substring(0, 2)) * 60 + int.parse(time.substring(3));
  // Minutes from today's midnight; day -1 holds last night's late opening.
  final open = <(int, int)>[];
  for (var d = -1; d <= 8; d++) {
    final day = hours[facilityWeekdays[(local.weekday - 1 + d) % 7]];
    if (day == null) continue;
    if (day.allDay) open.add((d * 1440, d * 1440 + 1440));
    for (final p in day.periods) {
      open.add((
        d * 1440 + at(p.open),
        d * 1440 + at(p.close) + (p.overnight ? 1440 : 0)
      ));
    }
  }
  open.sort((a, b) => a.$1.compareTo(b.$1));
  FacilityStatus say(FacilityOpenState state, int? change) {
    final then =
        change == null ? null : midnight.add(Duration(minutes: change));
    String two(int n) => n.toString().padLeft(2, '0');
    return FacilityStatus(
        state: state,
        today: today,
        nextChangeAt: then?.subtract(_kenya),
        nextChangeLocalTime:
            then == null ? null : '${two(then.hour)}:${two(then.minute)}',
        nextChangeDayOffset: change == null ? null : change ~/ 1440,
        nextChangeWeekday:
            then == null ? null : facilityWeekdays[then.weekday - 1]);
  }

  int? closes;
  for (final (from, to) in open) {
    if (closes == null ? from <= minute && minute < to : from <= closes) {
      if (closes == null || to > closes) closes = to;
    } else if (closes == null && from > minute) {
      return say(FacilityOpenState.closed, from <= 7 * 1440 ? from : null);
    }
  }
  if (closes == null) return say(FacilityOpenState.closed, null);
  if (hours[today]?.allDay ?? false) {
    return say(FacilityOpenState.open24Hours, null);
  }
  return say(FacilityOpenState.open, closes <= 8 * 1440 ? closes : null);
}

/// Only the official Google Maps hosts the backend accepts; anything else is
/// dropped so the app can never open an unexpected site.
Uri? safeMapsUri(dynamic raw) {
  if (raw is! String) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
    return null;
  }
  if (uri.hasPort && uri.port != 443) return null;
  final host = uri.host.toLowerCase();
  final path = uri.path;
  final ok = switch (host) {
    'maps.app.goo.gl' => path.length > 1,
    'maps.google.com' || 'maps.google.co.ke' => true,
    'google.com' ||
    'www.google.com' ||
    'google.co.ke' ||
    'www.google.co.ke' =>
      path == '/maps' || path.startsWith('/maps/'),
    _ => false,
  };
  return ok ? uri : null;
}

class FacilityDto {
  const FacilityDto({
    required this.id,
    required this.name,
    required this.description,
    required this.county,
    required this.location,
    required this.phone,
    required this.mapsUri,
    required this.services,
    required this.youthFriendly,
    required this.hours,
    required this.status,
    required this.imagePath,
  });
  final String id, name, description, county, location, phone;
  final Uri? mapsUri;
  final List<FacilityService> services;
  final bool youthFriendly;

  /// Null = opening hours not provided.
  final Map<String, FacilityDayHours>? hours;

  /// As the server said it when this was loaded; show [statusNow].
  final FacilityStatus status;

  /// Open or closed at this moment. The server's answer holds for its own day,
  /// until its next change. A list kept on the phone can be older (edge cases
  /// 2027-01-01, EC-31: yesterday's "Open" on a weak connection); then the
  /// opening hours that came with it tell.
  FacilityStatus get statusNow {
    final now = ServerClock.now();
    final change = status.nextChangeAt;
    final today = facilityWeekdays[now.add(_kenya).weekday - 1];
    return status.today == today && (change == null || now.isBefore(change))
        ? status
        : facilityStatusAt(hours, now);
  }

  /// API path of the photo (`/facilities/<id>/image?v=<media>`), or null.
  final String? imagePath;

  factory FacilityDto.fromJson(Json j) {
    Map<String, FacilityDayHours>? hours;
    final rawHours = j['opening_hours'];
    if (rawHours is Map) {
      hours = {};
      for (final day in facilityWeekdays) {
        final d = rawHours[day];
        if (d is! Map) continue;
        final periods = <FacilityPeriod>[];
        for (final p in (d['periods'] as List? ?? const [])) {
          if (p is Map && p['open'] is String && p['close'] is String) {
            periods.add(FacilityPeriod(
                p['open'] as String, p['close'] as String,
                overnight: p['overnight'] == true));
          }
        }
        hours[day] =
            FacilityDayHours(allDay: d['all_day'] == true, periods: periods);
      }
    }
    final image = j['image_url'];
    return FacilityDto(
      id: '${j['id'] ?? ''}',
      name: '${j['name'] ?? ''}',
      description: '${j['description'] ?? ''}',
      county: '${j['county'] ?? ''}',
      location: '${j['location_text'] ?? ''}',
      phone: '${j['contact_phone'] ?? ''}',
      mapsUri: safeMapsUri(j['google_maps_url']),
      services: [
        for (final s in (j['services'] as List? ?? const []))
          if (s is Map) FacilityService.fromJson(Json.from(s)),
      ],
      youthFriendly: j['youth_friendly'] == true,
      hours: hours,
      status: FacilityStatus.parse(j['status']),
      imagePath: image is String &&
              RegExp(r'^/facilities/[0-9a-fA-F-]{36}/image(\?v=[0-9a-fA-F-]{36})?$')
                  .hasMatch(image)
          ? image
          : null,
    );
  }
}

class FacilityPage {
  const FacilityPage(this.items, this.total, this.nextOffset,
      {this.saved = false});
  final List<FacilityDto> items;
  final int total;
  final int? nextOffset;

  /// The copy kept on the phone: the server gave no answer.
  final bool saved;
}

/// What the directory is filtered by: search text and the Testing,
/// PrEP/ART and Youth Friendly chips. No location filter (product owner,
/// 2026-11-13).
class FacilityFilter {
  const FacilityFilter(
      {this.search = '',
      this.testing = false,
      this.prepArt = false,
      this.youthFriendly = false});
  final String search;
  final bool testing, prepArt, youthFriendly;
  bool get isFiltered =>
      search.trim().isNotEmpty || testing || prepArt || youthFriendly;
  List<String> get serviceCodes => [
        if (testing) 'TESTING',
        if (prepArt) ...['PREP', 'ART'],
      ];
  FacilityFilter copyWith(
          {String? search,
          bool? testing,
          bool? prepArt,
          bool? youthFriendly}) =>
      FacilityFilter(
          search: search ?? this.search,
          testing: testing ?? this.testing,
          prepArt: prepArt ?? this.prepArt,
          youthFriendly: youthFriendly ?? this.youthFriendly);
}
