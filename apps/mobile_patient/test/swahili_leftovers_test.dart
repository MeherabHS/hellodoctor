// Bug audit F14 (2026-12-22): in Kiswahili the app still showed English in
// the chat, image and PDF viewers, Home's active consultation card, booking
// weekdays, the directory filter, the countdown, join denials, cubit error
// fallbacks and the "internet required" message.
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/api_text.dart';
import 'package:hellodoctor_mobile_patient/core/l10n/app_words.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/join_eligibility.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/clinical_image_viewer.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/home/home_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

class _NoopStore implements TokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> clear() async {}
}

class _BrokenHomeRepository extends HomeRepository {
  _BrokenHomeRepository()
      : super(ApiClient(dio: Dio(), tokenStore: _NoopStore()));
  @override
  Future<List<AppointmentSummaryDto>> cachedUpcomingAppointments() async =>
      const [];
  @override
  Future<List<AppointmentSummaryDto>> upcomingAppointments(
          {String? profileId}) async =>
      throw StateError('broken');
}

void main() {
  late AppLocalizations sw;
  setUpAll(() async {
    sw = await AppLocalizations.delegate.load(const Locale('sw'));
  });
  setUp(() {
    currentWords = () => sw;
    ApiException.translate = (text) => apiText(sw, text);
  });
  tearDown(() {
    currentWords = null;
    ApiException.translate = null;
  });

  test('countdown and join denials read in Kiswahili', () {
    expect(formatCountdown(const Duration(minutes: 5, seconds: 3)),
        'dak 5 sek 03');
    expect(
        formatCountdown(const Duration(hours: 1, minutes: 7)), 'saa 1 dak 07');
    expect(formatCountdown(Duration.zero), 'sasa');
    expect(joinDenialText('WINDOW_CLOSED'), sw.waitingRoomWindowClosed);
    expect(joinDenialText('SOMETHING_ELSE'), sw.joinCannotJoinNow);
  });

  test('a cubit error fallback reads in Kiswahili', () async {
    final home = HomeCubit(_BrokenHomeRepository());
    addTearDown(home.close);
    await home.load();
    expect(home.state.error, sw.errHomeUpcomingLoad);
  });

  test('"internet required" reads in Kiswahili, from every repository', () {
    const offline = ApiException(
        null, 'Internet connection is required for this action.',
        clientKind: 'NEEDS_INTERNET');
    expect(offline.userMessage, sw.apiNeedsInternet);
    // Every place that throws it tags it, so none stays English.
    final untagged = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      // The generated translations hold the sentence as data.
      if (file.uri.pathSegments.contains('l10n')) continue;
      final text = file.readAsStringSync();
      final throws = "'Internet connection is required for this action.'"
          .allMatches(text)
          .length;
      final tagged = "clientKind: 'NEEDS_INTERNET'".allMatches(text).length;
      if (throws > tagged) untagged.add(file.path);
    }
    expect(untagged, isEmpty);
  });

  testWidgets('the image viewer reads in Kiswahili', (tester) async {
    await tester.pumpWidget(MaterialApp(
        locale: const Locale('sw'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ClinicalImageViewer(
            load: () async => throw StateError('no image') as Uint8List)));
    await tester.pumpAndSettle();
    expect(find.text(sw.clinicalImageTitle), findsOneWidget);
    expect(find.text(sw.clinicalImageOpenError), findsOneWidget);
  });
}
