import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/l10n/doctor_locale.dart';
import 'package:hellodoctor_mobile/core/cache/saved_content.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

import 'fake_server.dart';

/// The phone asked only for messages newer than the last one on screen. After
/// an own message, one that came in just before it was never asked for (edge
/// cases 2027-01-01, EC-01).
void main() {
  Map<String, dynamic> message(String id, String from, int second) => {
        'id': id,
        'conversation_id': 'c1',
        'sender_id': from,
        'content': id,
        'sent_at': '2026-12-01T08:00:0$second.000000Z',
      };

  late FakeServer server;
  late List<Map<String, dynamic>> stored;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    server = FakeServer()
      ..answers.addAll({
        '/doctor/chats': const [],
        'GET /chat/c1/messages': (Map<String, dynamic> query) => [
              for (final m in stored)
                if (query['after_time'] == null ||
                    '${m['sent_at']}'.compareTo('${query['after_time']}') > 0)
                  m
            ],
        'POST /chat/c1/messages': (Map<String, dynamic> _) {
          // The patient's message reached the server first.
          stored = [
            ...stored,
            message('I am allergic to penicillin', 'patient', 2),
            message('Take this', 'doctor', 3)
          ];
          return stored.last;
        },
        'POST /chat/c1/read': const {},
      });
    await tester.pumpWidget(DoctorLocaleScope(
        controller: DoctorLocaleController(server.store),
        child: BlocProvider(
            create: (_) => DoctorCubit(DoctorRepository(server.api)),
            child: MaterialApp(
                theme: DoctorTokens.doctorTheme(),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: ChatThreadPage(
                    chat: ChatDto.fromJson({
                  'id': 'c1',
                  'appointment_id': 'a1',
                  'patient_id': 'p1',
                  'patient_display_name': 'Patient One',
                  'expires_at': DateTime.now()
                      .add(const Duration(minutes: 20))
                      .toIso8601String(),
                  'is_locked': false,
                  'modality': 'CHAT',
                }))))));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    });
  }

  Future<void> pass(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  setUp(() => stored = [message('Hello', 'patient', 1)]);

  testWidgets('a message that came in just before an own one is shown',
      (tester) async {
    await open(tester);
    await pass(tester);
    await tester.enterText(find.byType(TextField), 'Take this');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pass(tester);
    expect(find.text('Take this'), findsOneWidget);
    expect(find.text('I am allergic to penicillin'), findsOneWidget);
  });

  testWidgets(
      'a copy kept on the phone with a gap is replaced by the server\'s',
      (tester) async {
    stored = [
      message('Hello', 'patient', 1),
      message('I am allergic to penicillin', 'patient', 2),
      message('Take this', 'doctor', 3),
    ];
    SavedContent.write('/chat/c1/messages', [stored.first, stored.last]);
    addTearDown(() => SavedContent.remove('/chat/c1/messages'));
    await open(tester);
    await pass(tester);
    expect(find.text('I am allergic to penicillin'), findsOneWidget);
  });
}
