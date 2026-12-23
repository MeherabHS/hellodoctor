import 'dart:async';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/patient_chat_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'chat_cubit_test.dart' show FakeChatRepository;

/// Holds each send open until the test lets it finish.
class _SlowSendRepository extends FakeChatRepository {
  final sends = <String>[];
  Completer<void> release = Completer<void>();

  @override
  Future<ChatMessageDto> sendMessage(
      String conversationId, String content) async {
    sends.add(content);
    await release.future;
    return super.sendMessage(conversationId, content);
  }

  @override
  Future<void> acknowledge(
      String appointment, String? conversation, String event,
      {List<String> messages = const [],
      DateTime? clientOccurredAt,
      CancelToken? cancelToken}) async {}
}

double _contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance(), b.computeLuminance());
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

void main() {
  // Product owner, 2026-12-24: the chat's whites were too faint.
  testWidgets('every message is readable on its bubble', (tester) async {
    final sentAt = DateTime.utc(2026, 12, 24, 9);
    final repo = _SlowSendRepository()
      ..messagesResult = [
        ChatMessageDto(
            id: 'mine',
            senderId: 'patient-user',
            content: 'From the patient',
            sentAt: sentAt),
        ChatMessageDto(
            id: 'theirs',
            senderId: 'doctor-user',
            content: 'From the doctor',
            sentAt: sentAt.add(const Duration(minutes: 1))),
      ];
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PatientChatPage(
            conversation: ChatConversationDto(
                id: 'conv-1',
                appointmentId: 'apt-1',
                expiresAt:
                    DateTime.now().toUtc().add(const Duration(hours: 20)),
                isLocked: false),
            doctorDisplayName: 'Dr. Sample',
            repo: repo,
            myUserId: 'patient-user')));
    await tester.pump(const Duration(milliseconds: 300));

    for (final id in ['mine', 'theirs']) {
      final bubble = find.byKey(ValueKey('message-$id'));
      final box = tester.widget<Container>(bubble);
      final fill = (box.decoration! as BoxDecoration).color!;
      expect(fill.a, 1, reason: '$id: nothing shows through the bubble');
      final texts = tester.widgetList<Text>(
          find.descendant(of: bubble, matching: find.byType(Text)));
      expect(texts.length, 2, reason: '$id: the message and its time');
      for (final text in texts) {
        final ink = Color.alphaBlend(text.style!.color!, fill);
        expect(_contrast(ink, fill), greaterThanOrEqualTo(4.5),
            reason: '$id: "${text.data}"');
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  // F2 (bug audit 2026-12-22): the keyboard's Send during a send in flight
  // cleared the new text without sending it.
  testWidgets('text typed while a message is sending is never lost',
      (tester) async {
    final repo = _SlowSendRepository();
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PatientChatPage(
            conversation: ChatConversationDto(
                id: 'conv-1',
                appointmentId: 'apt-1',
                expiresAt:
                    DateTime.now().toUtc().add(const Duration(hours: 20)),
                isLocked: false),
            doctorDisplayName: 'Dr. Sample',
            repo: repo,
            myUserId: 'patient-user')));
    await tester.pump(const Duration(milliseconds: 300));

    final field = find.byType(TextField);
    await tester.showKeyboard(field);
    tester.testTextInput.enterText('first message');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(repo.sends, ['first message']);
    final send = tester.widget<IconButton>(find.ancestor(
        of: find.byType(CircularProgressIndicator),
        matching: find.byType(IconButton)));
    final busy = send.style!.backgroundColor!.resolve({WidgetState.disabled})!;
    expect(_contrast(Colors.white, busy), greaterThanOrEqualTo(3),
        reason: 'the white spinner shows on the send button');

    // While the first is still sending, the patient types and presses Send.
    await tester.showKeyboard(field);
    tester.testTextInput.enterText('second message');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(repo.sends, ['first message'], reason: 'waits for the first');
    expect(tester.widget<TextField>(field).controller!.text, 'second message');

    repo.release.complete();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<TextField>(field).controller!.text, 'second message',
        reason: 'finishing the first send does not wipe the second');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}
