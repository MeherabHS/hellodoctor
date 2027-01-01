// Edge cases 2027-01-01, EC-06: what the doctor typed under "Advice for the
// patient" was stored and never shown to the patient.
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/family_profiles_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/vault/health_vault_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/vault/vault_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/vault/vault_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

Map<String, Object?> _page(int number, {String? advice}) => {
      'kind': 'PRESCRIPTION',
      'id': 'page-$number',
      'appointment_id': 'apt-1',
      'rx_number': 'RX-20270101-ABCD',
      'page_number': number,
      'mime_type': 'image/jpeg',
      'advice': advice,
      'created_at': '2027-01-01T08:0$number:00Z',
    };

class _Vault extends VaultRepository {
  _Vault(this.pages) : super(ApiClient(dio: Dio()));
  final List<Map<String, Object?>> pages;
  @override
  Future<List<PatientDocumentDto>> documents({String? profileId}) async =>
      [for (final p in pages) PatientDocumentDto.fromJson(p)];
  @override
  Future<List<PatientDocumentDto>> cachedDocuments() async => const [];
}

class _Family extends FamilyProfilesRepository {
  _Family() : super(ApiClient(dio: Dio()));
  @override
  Future<List<PatientProfileDto>> list() async => const [];
  @override
  Future<List<PatientProfileDto>> cachedList() async => const [];
}

Future<void> _open(WidgetTester tester, List<Map<String, Object?>> pages,
    {String language = 'en', double textScale = 1}) async {
  tester.view.physicalSize = const Size(360, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!),
      home: HealthVaultPage(
          repo: _Vault(pages),
          familyProfilesCubit: FamilyProfilesCubit(_Family()))));
  await tester.pumpAndSettle();
}

void main() {
  const words = 'Take it after meals, and drink plenty of water.';

  testWidgets('the advice is shown once, with the first page', (tester) async {
    await _open(tester, [_page(2, advice: words), _page(1, advice: words)]);
    expect(find.text('Advice from your doctor'), findsOneWidget);
    expect(find.text(words), findsOneWidget);
  });

  testWidgets('without advice there is no empty box', (tester) async {
    await _open(tester, [_page(1), _page(2, advice: '  ')]);
    expect(find.text('Advice from your doctor'), findsNothing);
  });

  testWidgets('it reads in Swahili and fits very large text', (tester) async {
    await _open(tester, [_page(1, advice: '$words $words')],
        language: 'sw', textScale: 2);
    expect(find.text('Ushauri kutoka kwa daktari wako'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
