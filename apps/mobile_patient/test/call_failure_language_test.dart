import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/video/agora_call_page.dart';
import 'package:hellodoctor_mobile_patient/features/patient/video/mint_failure.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

// B6 (bug audit 2026-12-22): call failures were always shown in English.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final sw = lookupAppLocalizations(const Locale('sw'));

  test('every call failure code has its own text in both languages', () {
    const codes = [
      'NOT_YET_OPEN', 'WINDOW_CLOSED', 'INVALID_STATE', 'NOT_VIDEO', //
      'NEEDS_REVIEW', 'ALREADY_LIVE', 'UNAUTHENTICATED', 'FORBIDDEN',
      'NETWORK', 'SERVICE', 'VIDEO_SERVICE', 'DENIED', 'CONNECTION_LOST',
      'SESSION_RENEWED',
    ];
    for (final code in codes) {
      final english = callFailureText(en, code);
      final swahili = callFailureText(sw, code);
      expect(swahili, isNot(english), reason: code);
      expect(swahili.isNotEmpty, isTrue, reason: code);
    }
    expect(callFailureText(sw, 'WINDOW_CLOSED'), sw.waitingRoomWindowClosed);
    expect(callFailureText(sw, null), sw.callConnectionLost);
  });

  // Edge cases 2027-01-01, EC-16: Care had this fix, the Patient app not.
  test('a renewed session is no "already live", and can be tried again', () {
    const renewed = ApiException(409, 'Retry', code: 'SESSION_RENEWED');
    expect(renewed.isConflict, isFalse);
    final failure = mapMintFailure(renewed);
    expect(failure.reason, 'SESSION_RENEWED');
    expect(failure.retryable, isTrue);
    expect(callFailureText(en, failure.reason), en.apiSessionRenewed);
    final live = mapMintFailure(const ApiException(409, 'Live elsewhere'));
    expect(live.reason, 'ALREADY_LIVE');
    expect(live.retryable, isFalse);
  });

  test('a room that is not open yet keeps its open time for the wording', () {
    final opens = DateTime.utc(2026, 12, 23, 7, 30);
    final failure = mapMintFailure(
        const ApiException(409, 'not open', code: 'NOT_YET_OPEN'),
        opensAt: opens);
    expect(failure.reason, 'NOT_YET_OPEN');
    expect(failure.opensAt, opens);
    expect(callFailureText(sw, failure.reason, opensAt: failure.opensAt),
        startsWith('Chumba chako cha mashauriano kitafunguliwa'));
  });
}
