// Two windows a patient opens from a consultation: the report about it, and
// the chat during a call. Neither may be a dead end on a weak network.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/grievance/grievance_modal.dart';
import 'package:hellodoctor_mobile_patient/features/patient/grievance/grievance_repository.dart';
import 'package:hellodoctor_mobile_patient/features/patient/video/in_call_chat.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'fake_server.dart';

void main() {
  Future<void> open(
      WidgetTester tester, void Function(BuildContext) show) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => show(context),
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('a report is sent, and sent again after a lost try',
      (tester) async {
    final server = FakeServer(tokens: {'access_token': 't'})
      ..answers.addAll({
        'GET /appointments/a1/consultation': 404,
        'POST /grievances': {'id': 'g1', 'grievance_number': 'GR-7'},
      });
    await open(
        tester,
        (context) => showGrievanceModal(context,
            appointmentId: 'a1',
            doctorName: 'Dr. Sample',
            repo: GrievanceRepository(server.api)));
    Future<void> submit() async {
      final button = find.text('Submit Official Report');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    // Consultations are free (product owner, 2026-12-28).
    expect(find.textContaining(RegExp('billing|refund')), findsNothing);
    await submit();
    expect(find.text('Please describe what happened.'), findsOneWidget);
    expect(server.asked, isEmpty);

    await tester.enterText(find.byType(TextField), 'The call ended early.');
    await submit();
    expect(find.textContaining('has no recorded session yet'), findsOneWidget);

    server.answers['GET /appointments/a1/consultation'] = {'id': 's1'};
    server.lost = true;
    await submit();
    expect(find.text('Report Submitted'), findsNothing);
    expect(find.text('The call ended early.'), findsOneWidget,
        reason: 'what was written stays');

    server.lost = false;
    await submit();
    expect(find.text('Report Submitted'), findsOneWidget);
    expect(find.text('Reference: GR-7'), findsOneWidget);
    expect(server.asked.last, 'POST /grievances');
    expect(server.bodies.last, {
      'consultation_id': 's1',
      'target': 'DOCTOR',
      'category': 'Rushed Consultation / Ended Abruptly',
      'claim_summary': 'The call ended early.',
    });
  });

  testWidgets('the chat of a call can be tried again', (tester) async {
    Object? problem = const ApiException(404, 'none');
    await open(
        tester,
        (context) => showInCallChat(context, () async {
              final now = problem;
              if (now != null) throw now;
              return const Text('the chat');
            }));
    expect(find.textContaining('Your chat is being prepared'), findsOneWidget);
    problem = const ApiException(null, 'offline');
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Unable to open chat right now.'), findsOneWidget);
    problem = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('the chat'), findsOneWidget);
  });
}
