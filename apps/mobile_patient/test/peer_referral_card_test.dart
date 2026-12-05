import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_pages.dart';
import 'package:hellodoctor_mobile_patient/features/patient/peer/peer_repository.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

/// Product owner board "Dual-Sided Doctor Referral Chat" (2026-12-04): the
/// patient sees who referred them, the doctor, the recommendation, and
/// Book Consultation.
void main() {
  Widget host(Widget child, {Locale locale = const Locale('en')}) =>
      MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ListView(children: [child])));

  final message = PeerChatMessageDto.fromJson({
    'id': 'm1',
    'sender_id': 'peer-user',
    'content': 'Doctor referral: Dr. Amina Hassan',
    'sent_at': '2026-12-04T06:29:00Z',
    'referral': {
      'id': 'f1',
      'doctor_id': 'd1',
      'doctor_name': 'Dr. Amina Hassan',
      'doctor_specialty': 'General Practitioner',
      'peer_name': 'Grace',
      'recommended_within_days': 7,
      'reason': 'Persistent symptoms, needs medical assessment.',
    },
  });

  testWidgets('the card shows the referral and books the referred doctor',
      (tester) async {
    expect(message.referral, isNotNull);
    var booked = 0;
    await tester.pumpWidget(host(PatientReferralCard(
        referral: message.referral!,
        peerName: 'Grace',
        sentAt: message.sentAt,
        api: ApiClient(dio: Dio()),
        onBook: () => booked++)));
    await tester.pumpAndSettle();
    for (final text in [
      'Doctor Referral',
      'From Grace, Peer Navigator',
      'Dr. Amina Hassan',
      'General Practitioner',
      'Recommended: Within 7 days',
      'Consultation: Video or Chat',
      'Book Consultation',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    // The reason stays between the peer and the patient's conversation;
    // the card itself follows the board and does not repeat it.
    expect(find.textContaining('Persistent symptoms'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('patient-referral-book-f1')));
    expect(booked, 1);
  });

  testWidgets('Swahili card shows no fee and no Book without booking',
      (tester) async {
    final free = PeerReferralDto.fromJson({
      'id': 'f2',
      'doctor_id': 'd2',
      'doctor_name': 'Dr. Kevin Otieno',
      'doctor_specialty': 'HIV Care',
    });
    await tester.pumpWidget(host(
        PatientReferralCard(
            referral: free,
            peerName: 'Grace',
            sentAt: DateTime.utc(2026, 12, 4, 6, 29),
            api: ApiClient(dio: Dio())),
        locale: const Locale('sw')));
    await tester.pumpAndSettle();
    expect(find.text('Rufaa kwa Daktari'), findsOneWidget);
    expect(find.textContaining('Ada'), findsNothing);
    expect(
        find.byKey(const ValueKey('patient-referral-book-f2')), findsNothing);
  });
}
