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
      WidgetTester tester, Future<void> Function() change,
      [PatientProfileDto profile = _profile]) async {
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
              onPressed: () => showProfileEditSheet(context, profile),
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

  testWidgets('the county is sent when it was chosen here', (tester) async {
    final sent = await saveAfter(tester, () async {
      await tester.tap(find.byKey(const ValueKey('profile-county')));
      await tester.pumpAndSettle();
      expect(find.text('Nairobi'), findsOneWidget);
      await tester.tap(find.text('Kisumu').last);
      await tester.pumpAndSettle();
    });
    expect(sent.single['county'], 'Kisumu');
    final same = await saveAfter(tester, () async {});
    expect(same.single.containsKey('county'), isFalse);
  });

  testWidgets('a name with a number is not sent', (tester) async {
    final sent = await saveAfter(
        tester,
        () => tester.enterText(
            find.widgetWithText(TextField, 'Amina Otieno'), 'coolboy76'));
    expect(sent, isEmpty);
    expect(
        find.text(
            'Use letters for the name, without numbers or signs like @ or _.'),
        findsOneWidget);
  });

  testWidgets('a name from before the rule stays and the rest is saved',
      (tester) async {
    final sent = await saveAfter(
        tester,
        () => tester.enterText(find.widgetWithText(TextField, 'O+'), 'A+'),
        const PatientProfileDto(
            id: 'p1',
            userId: 'u1',
            fullName: 'coolboy76',
            dateOfBirth: '1999-02-01',
            gender: 'FEMALE',
            bloodGroup: 'O+'));
    expect(sent.single['blood_group'], 'A+');
    expect(sent.single['full_name'], 'coolboy76');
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

  // EC-30 (edge cases 2027-01-01): "62,5" blocked the save and the app blamed
  // the internet connection.
  testWidgets('a weight with a comma is saved as 62.5', (tester) async {
    final sent = await saveAfter(tester, () async {
      await tester.enterText(find.widgetWithText(TextField, '61.5'), '62,5');
    });
    expect(sent.single['weight_kg'], '62.5');
  });

  for (final wrong in ['600', '0', '6.2.5', '62,555', '-4', 'sixty']) {
    testWidgets('a weight of "$wrong" says what to type', (tester) async {
      final sent = await saveAfter(tester, () async {
        await tester.enterText(find.widgetWithText(TextField, '61.5'), wrong);
      });
      expect(sent, isEmpty);
      expect(find.text('Enter the weight in kg, for example 62.5.'),
          findsOneWidget);
    });
  }

  test('a refusal without our words does not blame the connection', () async {
    final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api/v1'));
    dio.interceptors.add(InterceptorsWrapper(
        onRequest: (r, h) => h.reject(DioException.badResponse(
            statusCode: 422,
            requestOptions: r,
            response: Response(
                requestOptions: r,
                statusCode: 422,
                data: 'Failed to deserialize the JSON body')))));
    final api = ApiClient(dio: dio, tokenStore: _NoopStore());
    await expectLater(
        api.patch('/patients/me', data: {'weight_kg': 'x'}),
        throwsA(isA<ApiException>().having((e) => e.userMessage, 'userMessage',
            'Please check the entered information.')));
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
