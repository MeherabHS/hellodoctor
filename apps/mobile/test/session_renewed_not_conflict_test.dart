// Bug audit Care H1 (2026-12-22): after a token refresh the client answers a
// write with a made-up 409 "Your session was renewed. Please retry". Screens
// read it as a real conflict: close-out said a decision was already recorded,
// Q&A said already answered, chat went read-only and the call screen said
// "already live" with no Retry.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/video/mint_failure.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';

const _renewed = ApiException(
    409, 'Your session was renewed. Please retry this action.',
    code: 'SESSION_RENEWED');
const _realConflict = ApiException(409, 'Already completed.');

void main() {
  test('a renewed session is not a conflict; a real 409 is', () {
    expect(_renewed.sessionRenewed, isTrue);
    expect(_renewed.isConflict, isFalse);
    expect(_realConflict.isConflict, isTrue);
  });

  testWidgets('screens say "retry", not "already recorded"', (tester) async {
    late BuildContext context;
    await tester
        .pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) {
      context = c;
      return const SizedBox();
    }))));
    const conflict = 'A decision is already recorded for this consultation.';
    showError(context, _renewed, conflict: conflict);
    await tester.pump();
    expect(find.text(conflict), findsNothing);
    expect(find.text('Your session was renewed. Please retry this action.'),
        findsOneWidget);
  });

  test('the call screen offers Retry, not "already live"', () {
    final failure = mapMintFailure(_renewed);
    expect(failure.reason, isNot('ALREADY_LIVE'));
    expect(failure.retryable, isTrue);
    expect(mapMintFailure(_realConflict).reason, 'ALREADY_LIVE');
  });
}
