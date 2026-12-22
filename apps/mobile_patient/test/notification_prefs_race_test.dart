import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_repository.dart';

class _Store implements TokenStore {
  final values = <String, String>{'access_token': 'a'};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

// B12 (bug audit 2026-12-22): the language sync reads the whole preference
// row and writes it back; a settings change saved in between was lost.
void main() {
  test('a settings change during a language sync is kept', () async {
    final row = <String, dynamic>{
      'operational_enabled': true,
      'engagement_enabled': true,
      'quiet_hours_enabled': false,
      'quiet_hours_start_local': '22:00',
      'quiet_hours_end_local': '06:00',
      'greeting_notifications_enabled': true,
      'religious_greetings_enabled': false,
    };
    String? language;
    final firstRead = Completer<void>();
    var reads = 0;
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) async {
      if (o.method == 'GET') {
        final snapshot = Map<String, dynamic>.from(row);
        if (reads++ == 0) await firstRead.future; // the sync's read is slow
        h.resolve(Response(
            requestOptions: o, data: {'success': true, 'data': snapshot}));
        return;
      }
      final body = Map<String, dynamic>.from(o.data as Map);
      language = body.remove('language') as String? ?? language;
      row.addAll(body); // the backend replaces the whole row
      h.resolve(Response(
          requestOptions: o,
          data: {'success': true, 'data': Map<String, dynamic>.from(row)}));
    }));
    final api = ApiClient(dio: dio, tokenStore: _Store());

    final sync = NotificationRepository(api).syncLanguage('sw');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final toggle = NotificationRepository(api).updatePreferences(
      operationalEnabled: true,
      engagementEnabled: false, // the patient turns tips off
      quietHoursEnabled: false,
      quietHoursStartLocal: '22:00',
      quietHoursEndLocal: '06:00',
      greetingNotificationsEnabled: true,
      religiousGreetingsEnabled: false,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    firstRead.complete();
    await Future.wait([sync, toggle]);

    expect(row['engagement_enabled'], isFalse, reason: 'the toggle is kept');
    expect(language, 'sw');
    api.dispose();
  });
}
