// Bug audit F11 (2026-12-22): the waiting room's closing banner showed raw
// status codes such as PREMATURE_TERMINATION.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/waiting_room_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/booking/waiting_room_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

void main() {
  for (final language in ['en', 'sw']) {
    test('every final status has words in $language', () async {
      final l10n = await AppLocalizations.delegate.load(Locale(language));
      for (final status in kWaitingRoomTerminalStatuses) {
        final label = waitingRoomStatusLabel(l10n, status);
        expect(label, isNot(status), reason: status);
        expect(label, isNot(contains('_')), reason: status);
      }
    });
  }
}
