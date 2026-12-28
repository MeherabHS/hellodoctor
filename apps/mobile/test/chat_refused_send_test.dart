import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/l10n/doctor_locale.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'package:hellodoctor_mobile/l10n/app_localizations.dart';

import 'fake_server.dart';

/// A refused message used to close the doctor's chat although it was still
/// open. Only the server's own list closes it now.
void main() {
  Map<String, dynamic> chat({bool locked = false}) => {
        'id': 'c1',
        'appointment_id': 'a1',
        'patient_id': 'p1',
        'patient_display_name': 'Patient One',
        'expires_at':
            DateTime.now().add(const Duration(minutes: 20)).toIso8601String(),
        'is_locked': locked,
        'modality': 'CHAT',
      };

  for (final (name, status, over) in [
    ('a refusal while the chat is open keeps the text box', 403, false),
    ('a conflict keeps the text box', 409, false),
    ('a refusal because the chat is over closes it', 403, true),
  ]) {
    testWidgets(name, (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = FakeServer()
        ..answers.addAll({
          '/doctor/chats': (Map<String, dynamic> _) => [chat(locked: over)],
          'GET /chat/c1/messages': const [],
          'POST /chat/c1/messages': status,
          'POST /chat/c1/read': const {},
        });
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(minutes: 2));
      });
      await tester.pumpWidget(DoctorLocaleScope(
          controller: DoctorLocaleController(server.store),
          child: BlocProvider(
              create: (_) => DoctorCubit(DoctorRepository(server.api)),
              child: MaterialApp(
                  theme: DoctorTokens.doctorTheme(),
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  home: ChatThreadPage(chat: ChatDto.fromJson(chat()))))));
      Future<void> pass() async {
        for (var i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await pass();
      await tester.enterText(find.byType(TextField), 'Take it with food.');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await pass();
      expect(server.asked, contains('POST /chat/c1/messages'));
      expect(find.byType(TextField), over ? findsNothing : findsOneWidget);
      if (!over) {
        expect(
            tester.widget<TextField>(find.byType(TextField)).controller!.text,
            'Take it with food.');
      }
    });
  }
}
