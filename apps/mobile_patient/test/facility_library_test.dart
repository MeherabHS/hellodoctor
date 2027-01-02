import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/cache/encrypted_file_store.dart';
import 'package:hellodoctor_mobile_patient/core/cache/first_preparation.dart';
import 'package:hellodoctor_mobile_patient/core/cache/saved_content.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/time/server_clock.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_directory_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_library.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/facilities/facility_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'fake_server.dart';

class _Tokens implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

const _services = {
  'TESTING': ('HIV Testing', 'Upimaji wa VVU'),
  'PREP': ('PrEP', 'PrEP'),
  'ART': ('ART', 'ART'),
};

Map<String, dynamic> _place(int n, String name,
        {List<String> services = const ['TESTING'],
        bool youth = false,
        Map<String, dynamic>? status}) =>
    {
      'id': '00000000-0000-4000-8000-${'$n'.padLeft(12, '0')}',
      'name': name,
      'county': 'Nairobi',
      'location_text': 'Road $n',
      'contact_phone': '+254700000${'$n'.padLeft(3, '0')}',
      'services': [
        for (final c in services)
          {
            'code': c,
            'name_en': _services[c]!.$1,
            'name_sw': _services[c]!.$2,
            'icon_key': 'x'
          }
      ],
      'youth_friendly': youth,
      'opening_hours': {
        for (final d in facilityWeekdays)
          d: {
            'all_day': false,
            'periods': [
              {'open': '08:00', 'close': '17:00'}
            ]
          }
      },
      'status': status ?? {'state': 'OPEN', 'today': 'FRI'},
    };

/// The facilities open without internet (product owner, 2027-01-02).
void main() {
  late Directory phone;
  late _Tokens tokens;
  late FakeServer server;
  late FacilityRepository repo;
  late List<Map<String, dynamic>> places;
  final pause = FirstPreparation.pause;
  final library = FacilityLibrary.library;

  EncryptedFileStore store() => EncryptedFileStore(tokens,
      folder: 'facility_library',
      keyName: 'key',
      maxTotalBytes: 1 << 20,
      directory: () async => Directory('${phone.path}/library'));

  setUp(() {
    FirstPreparation.pause = Duration.zero;
    phone = Directory.systemTemp.createTempSync('facilities');
    tokens = _Tokens();
    places = [
      _place(1, 'Afya Centre', services: ['TESTING', 'PREP'], youth: true),
      _place(2, 'Baraka Clinic', services: ['ART']),
      for (var n = 3; n <= 60; n++) _place(n, 'Clinic $n'),
    ];
    server = FakeServer()
      ..answers['GET /facilities'] = (Map<String, dynamic> q) =>
          places.skip(q['offset'] as int).take(q['limit'] as int).toList();
    server.nextOffset = (q, rows) {
      final end = (q['offset'] as int) + (rows as List).length;
      return end < places.length ? end : null;
    };
    repo = FacilityRepository(server.api);
    library.store = store();
  });

  tearDown(() async {
    FirstPreparation.pause = pause;
    ServerClock.set(Duration.zero);
    library.store = null;
    await SavedContent.clear();
    try {
      phone.deleteSync(recursive: true);
    } on FileSystemException {/* Windows may still hold it */}
  });

  List<String> names(FacilityPage p) => [for (final f in p.items) f.name];

  test('every facility is there without a connection, also later on', () async {
    expect(await FacilityLibrary.refresh(server.api), isTrue);
    expect(server.asked.length, 2, reason: '60 facilities, 50 at a time');
    library.store = store();
    await library.read;
    server.lost = true;
    final all = await repo.list(const FacilityFilter());
    expect((all.saved, all.items.length, all.total, all.nextOffset),
        (true, 60, 60, null));
    expect(all.items.first.phone, '+254700000001');
  });

  test('search and filters answer as the server does', () async {
    await FacilityLibrary.refresh(server.api);
    server.lost = true;
    Future<List<String>> found(FacilityFilter f) async =>
        names(await repo.list(f));
    expect(
        await found(const FacilityFilter(search: 'baraka')), ['Baraka Clinic']);
    expect(
        await found(const FacilityFilter(search: 'road 2'))
            .then((l) => l.first),
        'Baraka Clinic');
    expect((await found(const FacilityFilter(search: 'upimaji'))).length, 59,
        reason: 'by a service, in Swahili too');
    expect(await found(const FacilityFilter(prepArt: true)),
        ['Afya Centre', 'Baraka Clinic'],
        reason: 'PrEP or ART');
    expect(await found(const FacilityFilter(youthFriendly: true)),
        ['Afya Centre']);
    expect(await found(const FacilityFilter(prepArt: true, search: 'clinic')),
        ['Baraka Clinic']);
  });

  test('a list half read goes on, and a refusal is not replaced', () async {
    await FacilityLibrary.refresh(server.api);
    final first = await repo.list(const FacilityFilter());
    expect((first.saved, first.nextOffset), (false, 20));
    server.answers['GET /facilities'] = 503;
    final rest = await repo.list(const FacilityFilter(), offset: 20);
    expect((rest.saved, rest.items.length), (true, 40));
    server.answers['GET /facilities'] = 403;
    await expectLater(
        repo.list(const FacilityFilter()), throwsA(isA<ApiException>()));
  });

  test('"Open" comes from the hours, not from the answer of another day',
      () async {
    // Saved on a Friday at ten: open until five.
    places = [
      _place(1, 'Afya Centre', status: {
        'state': 'OPEN',
        'today': 'FRI',
        'next_change_at': '2027-01-01T14:00:00Z',
        'next_change_local_time': '17:00',
        'next_change_day_offset': 0,
        'next_change_weekday': 'FRI'
      })
    ];
    await FacilityLibrary.refresh(server.api);
    server.lost = true;
    final saved = (await repo.list(const FacilityFilter())).items.single;
    for (final (at, state) in [
      (DateTime.utc(2027, 1, 1, 8), FacilityOpenState.open),
      (DateTime.utc(2027, 1, 1, 18), FacilityOpenState.closed),
      (DateTime.utc(2027, 1, 8, 20), FacilityOpenState.closed), // next Friday
      (DateTime.utc(2027, 1, 9, 9), FacilityOpenState.open),
    ]) {
      ServerClock.set(at.difference(DateTime.now().toUtc()));
      expect(saved.statusNow.state, state, reason: '$at');
    }
  });

  test('sign-out leaves nothing', () async {
    await FacilityLibrary.refresh(server.api);
    await library.clear();
    expect(repo.saved(const FacilityFilter()), isNull);
    library.store = store();
    await library.read;
    expect(library.ready.value, isFalse);
  });

  testWidgets('the page lists them, searches, and says what it is',
      (tester) async {
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => FacilityLibrary.refresh(server.api));
    server.lost = true;
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: FacilityDirectoryPage(
            repo: repo,
            nav: PatientShellNav(
                openServices: () {},
                openMessages: () {},
                openProfile: () {},
                select: (_) {}))));
    await tester.pumpAndSettle();
    const copy = 'You are offline. This is the copy saved on your phone.';
    expect(find.text('Afya Centre'), findsOneWidget);
    expect(find.text(copy), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'baraka');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Baraka Clinic'), findsOneWidget);
    expect(find.text('Afya Centre'), findsNothing);

    server.lost = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text(copy), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
