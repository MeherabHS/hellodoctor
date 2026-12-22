// Bug audit F24 (2026-12-22): the Reminders tile did nothing when the
// profile had not loaded yet.
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/modules/patient_modules.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_repository.dart';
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

class _Repo extends ProfileRepository {
  _Repo({required this.works})
      : super(ApiClient(dio: Dio(), tokenStore: _NoopStore()));
  final bool works;
  @override
  Future<PatientProfileDto?> cachedProfile() async => null;
  @override
  Future<PatientProfileDto> profile() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (!works) throw const ApiException(null, 'Network down');
    return const PatientProfileDto(
        id: 'p1',
        userId: 'user-42',
        fullName: 'Amina Otieno',
        dateOfBirth: '1999-02-01',
        gender: 'FEMALE');
  }
}

void main() {
  Future<String?> tapWith(WidgetTester tester, {required bool works}) async {
    final cubit = ProfileCubit(_Repo(works: works));
    addTearDown(cubit.close);
    String? got = 'not called';
    await tester.pumpWidget(BlocProvider.value(
        value: cubit,
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
                body: Builder(
                    builder: (context) => TextButton(
                        onPressed: () async =>
                            got = await profileUserId(context),
                        child: const Text('Reminders')))))));
    await tester.tap(find.text('Reminders'));
    await tester.pumpAndSettle();
    return got;
  }

  testWidgets('the profile loads first, then Reminders gets the account',
      (tester) async {
    expect(await tapWith(tester, works: true), 'user-42');
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a profile that cannot load says so', (tester) async {
    expect(await tapWith(tester, works: false), isNull);
    expect(
        find.text(
            "Your account details haven't loaded yet. Check your connection and try again."),
        findsOneWidget);
  });
}
