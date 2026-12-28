// Bug audit F9 (2026-12-22): emptying an optional field on the profile form
// was ignored, because a missing value means "keep" on the server. The form
// now names the emptied fields in `clear`.
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/profile/profile_edit_sheet.dart';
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

const _profile = PatientProfileDto(
  id: 'p1',
  userId: 'u1',
  fullName: 'Amina Otieno',
  dateOfBirth: '1999-02-01',
  gender: 'FEMALE',
  bloodGroup: 'O+',
  weightKg: '61.5',
  emergencyContactPhone: '+254711223344',
  emergencyContactRelation: 'Sister',
  residentialAddress: 'Kilimani, Nairobi',
);

/// The real request building, with the network replaced by a recorder.
class _RecordingRepository extends ProfileRepository {
  _RecordingRepository(this.sent) : super(_api(sent));
  final List<Map<String, dynamic>> sent;

  static ApiClient _api(List<Map<String, dynamic>> sent) {
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      if (r.method == 'PATCH' && r.path == '/patients/me') {
        sent.add(Map<String, dynamic>.from(r.data as Map));
      }
      h.resolve(Response(requestOptions: r, statusCode: 200, data: {
        'success': true,
        'data': {'updated': true}
      }));
    }));
    return ApiClient(dio: dio, tokenStore: _NoopStore());
  }

  @override
  Future<PatientProfileDto> profile() async => _profile;
}

void main() {
  Future<List<Map<String, dynamic>>> saveAfter(
      WidgetTester tester, Future<void> Function() change) async {
    tester.view.physicalSize = const Size(600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sent = <Map<String, dynamic>>[];
    final cubit = ProfileCubit(_RecordingRepository(sent));
    addTearDown(cubit.close);
    await tester.pumpWidget(BlocProvider.value(
      value: cubit,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showProfileEditSheet(context, _profile),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await change();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    return sent;
  }

  testWidgets('emptying the blood group asks the server to clear it',
      (tester) async {
    final sent = await saveAfter(tester, () async {
      await tester.enterText(find.widgetWithText(TextField, 'O+'), '');
      await tester.pump();
    });
    expect(sent, hasLength(1));
    expect(sent.single['clear'], ['blood_group']);
    expect(sent.single.containsKey('blood_group'), isFalse);
    expect(sent.single['emergency_contact_relation'], 'Sister');
  });

  testWidgets('saving without emptying anything sends no clear list',
      (tester) async {
    final sent = await saveAfter(tester, () async {});
    expect(sent, hasLength(1));
    expect(sent.single.containsKey('clear'), isFalse);
    expect(sent.single['blood_group'], 'O+');
  });

  testWidgets('a name stops at the 120 letters the server takes',
      (tester) async {
    final sent = await saveAfter(tester, () async {
      await tester.enterText(
          find.widgetWithText(TextField, 'Amina Otieno'), 'a' * 150);
      await tester.pump();
      expect(find.textContaining('/120'), findsNothing, reason: 'no counter');
    });
    expect(sent.single['full_name'], 'a' * 120);
  });

  // F18 (bug audit 2026-12-22): a save that worked was reported as failed
  // when reading the profile back failed.
  test('a saved profile is not reported failed when the re-read fails',
      () async {
    final sent = <Map<String, dynamic>>[];
    final cubit = ProfileCubit(_ReadFailsRepository(sent));
    addTearDown(cubit.close);
    expect(await cubit.save(bloodGroup: 'A+'), isTrue);
    expect(sent.single['blood_group'], 'A+');
    expect(cubit.state.saving, isFalse);
    expect(cubit.state.error, isNull);
  });
}

class _ReadFailsRepository extends _RecordingRepository {
  _ReadFailsRepository(super.sent);
  @override
  Future<PatientProfileDto> profile() async =>
      throw const ApiException(null, 'Network down');
}
