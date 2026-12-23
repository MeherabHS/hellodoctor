// Patient case history (redesigned 2026-12-24): earlier visits as cards and a
// laid-out page. Before, a visit opened as raw JSON in a dialog and the list
// showed raw timestamps.
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';

import 'doctor_cubit_test.dart' show StubDoctorRepository;

Json _row(String id, {String? session = 's', bool ended = false}) => {
      'historical_appointment_id': 'a-$id',
      'historical_consultation_id': session == null ? null : '$session-$id',
      'date': '2026-11-13T05:33:00Z',
      'doctor_name': 'Dr. Earlier',
      'specialty': 'General Practice',
      'presenting_problem': 'Reason $id',
      'status': 'COMPLETED',
      'prescription_available': true,
      'document_count': 2,
      'files_access_ended': ended,
    };

class _Repo extends StubDoctorRepository {
  _Repo(this.rows, [this.detail = const {}]);
  final List<Json> rows;
  final Json detail;
  final asked = <String>[];
  bool fail = false;
  @override
  Future<List<Json>> history(String appointment,
      {int limit = 25, int offset = 0}) async {
    asked.add('list:$offset');
    return rows.skip(offset).take(limit).toList();
  }

  @override
  Future<Json> historyDetail(String appointment, String episode) async {
    asked.add('$appointment/$episode');
    if (fail) throw const ApiException(503, 'Internal secret');
    return {..._row('1'), ...detail};
  }
}

Future<void> _pump(WidgetTester tester, _Repo repo,
    {double textScale = 1, bool dark = false}) async {
  tester.view.physicalSize = const Size(360, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final cubit = DoctorCubit(repo);
  addTearDown(cubit.close);
  await tester.pumpWidget(BlocProvider<DoctorCubit>.value(
      value: cubit,
      child: MaterialApp(
          theme: dark
              ? DoctorTokens.doctorDarkTheme()
              : DoctorTokens.doctorTheme(),
          builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!),
          home: const HistoryPage(appointmentId: 'now'))));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('visits are cards with a real date, never raw data',
      (tester) async {
    await _pump(tester, _Repo([_row('1')]));
    expect(find.text('Reason 1'), findsOneWidget);
    expect(find.text('13'), findsOneWidget);
    expect(find.text('Nov'), findsOneWidget);
    expect(find.text('Dr. Earlier • General Practice'), findsOneWidget);
    expect(find.text('Prescription'), findsOneWidget);
    expect(find.text('2 files'), findsOneWidget);
    expect(find.textContaining('2026-11-13T'), findsNothing);
    // The page fills the screen (it stopped at 85% before).
    expect(tester.getSize(find.byType(HistoryPage)).height, 900);
  });

  testWidgets('a visit opens as a page with what was recorded', (tester) async {
    final repo = _Repo([
      _row('1')
    ], {
      'clinical_notes': 'I have been tired.',
      'prescription_pages': [
        for (final n in [1, 2])
          {
            'id': 'rx$n',
            'page_number': n,
            'mime_type': 'image/jpeg',
            'doctor_notes': 'After meals',
          }
      ],
      'documents': [
        {'id': 'd1', 'mime_type': 'application/pdf'}
      ],
    });
    await _pump(tester, repo);
    await tester.tap(find.text('Reason 1'));
    await tester.pumpAndSettle();
    expect(repo.asked.last, 'now/s-1');
    expect(find.text('Past Visit'), findsOneWidget);
    expect(find.text('I have been tired.'), findsOneWidget);
    expect(find.text('Prescription page 2'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('File 1'), 200);
    expect(find.text('After meals'), findsOneWidget, reason: 'once, not twice');
    expect(find.textContaining('{'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Patient Case History'), findsOneWidget);
  });

  testWidgets('no prescription needed, and closed files, are said in words',
      (tester) async {
    await _pump(
        tester,
        _Repo([
          _row('1', ended: true)
        ], {
          'files_access_ended': true,
          'prescription_pages': [
            {
              'id': 'n1',
              'is_no_rx_required': true,
              'no_rx_reason': 'Follow-up only',
              'security_status': 'CLEAN'
            }
          ],
          'documents': [
            {'id': 'd1', 'mime_type': 'application/pdf'}
          ],
        }));
    expect(find.text('Files closed'), findsOneWidget);
    await tester.tap(find.text('Reason 1'));
    await tester.pumpAndSettle();
    expect(find.text('No prescription was needed: Follow-up only'),
        findsOneWidget);
    expect(find.text(kFilesAccessEnded), findsOneWidget);
    expect(find.byType(DocumentButton), findsNothing);
  });

  testWidgets('a failed visit explains and can be tried again', (tester) async {
    final repo = _Repo([_row('1')])..fail = true;
    await _pump(tester, repo);
    await tester.tap(find.text('Reason 1'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Internal secret'), findsNothing);
    repo.fail = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Reason for Visit'), findsOneWidget);
  });

  testWidgets('a visit without a record does not open; empty says so',
      (tester) async {
    final repo = _Repo([_row('1', session: null)]);
    await _pump(tester, repo);
    expect(find.text('No consultation record'), findsOneWidget);
    await tester.tap(find.text('Reason 1'));
    await tester.pumpAndSettle();
    expect(find.text('Past Visit'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, _Repo([]));
    expect(find.text('No earlier consultations you are authorised to see.'),
        findsOneWidget);
  });

  testWidgets('older visits load in pages of 25', (tester) async {
    final repo = _Repo([for (var i = 1; i <= 30; i++) _row('$i')]);
    await _pump(tester, repo);
    await tester.scrollUntilVisible(
        find.text('Load earlier consultations'), 600);
    await tester.tap(find.text('Load earlier consultations'));
    await tester.pumpAndSettle();
    expect(repo.asked, ['list:0', 'list:25']);
    await tester.scrollUntilVisible(find.text('Reason 30'), 600);
    expect(find.text('Load earlier consultations'), findsNothing);
  });

  for (final dark in [false, true]) {
    testWidgets(
        'small phone, very large text, no overflow (${dark ? 'dark' : 'light'})',
        (tester) async {
      await _pump(tester, _Repo([_row('1')]), textScale: 2, dark: dark);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Reason 1'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
