import 'dart:typed_data';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/chat_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/chat/patient_chat_page.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

import 'chat_cubit_test.dart' show FakeChatRepository;

/// Product owner, 2026-12-28: an open chat must never show as closed, and
/// patient and server must agree on when messages can be sent.
class WindowRepository extends FakeChatRepository {
  final sendErrors = <Object>[];
  final uploadErrors = <Object>[];
  final uploadKeys = <String>[];

  /// The server's answer when it is asked about the chat again.
  ChatConversationDto? answer;
  int asked = 0;

  @override
  Future<ChatConversationDto> conversationForAppointment(String id) async {
    asked++;
    return answer ?? (throw const ApiException(null, 'offline'));
  }

  @override
  Future<ChatMessageDto> sendMessage(String conversationId, String content) {
    sendError = sendErrors.isEmpty ? null : sendErrors.removeAt(0);
    return super.sendMessage(conversationId, content);
  }

  @override
  Future<ChatMessageDto> uploadClinicalImage(
      String conversationId, Uint8List bytes, String mime, String key) async {
    uploadKeys.add(key);
    if (uploadErrors.isNotEmpty) throw uploadErrors.removeAt(0);
    return ChatMessageDto.fromJson({'id': 'img', 'attachment_id': 'img'});
  }

  @override
  Future<void> acknowledge(String appointment, String? conversation, String e,
      {List<String> messages = const [],
      DateTime? clientOccurredAt,
      CancelToken? cancelToken}) async {}
}

ChatConversationDto chat(Duration left, {Duration offset = Duration.zero}) =>
    ChatConversationDto(
        id: 'conv-1',
        appointmentId: 'apt-1',
        expiresAt: DateTime.now().toUtc().add(offset).add(left),
        isLocked: false,
        clockOffset: offset);

const renewed = ApiException(409, 'Retry', code: 'SESSION_RENEWED');
const refused = ApiException(403, 'No');

void main() {
  late WindowRepository repo;
  late ChatCubit cubit;
  final heard = <ChatConversationDto>[];
  setUp(() {
    heard.clear();
    repo = WindowRepository();
    cubit = ChatCubit(repo,
        conversationId: 'conv-1',
        appointmentId: 'apt-1',
        onConversation: heard.add);
    addTearDown(cubit.close);
  });

  test('a session renewed in the middle of a send is sent again by itself',
      () async {
    repo.sendErrors.add(renewed);
    await cubit.send('Hello');
    expect(repo.sendCallCount, 2);
    expect(cubit.state.notSent, isFalse);
    expect(cubit.state.serverLocked, isFalse);

    repo.uploadErrors.add(renewed);
    await cubit.sendImage(Uint8List(4), 'image/jpeg');
    expect(repo.uploadKeys, hasLength(2));
    expect(repo.uploadKeys.toSet(), hasLength(1), reason: 'never sent twice');
    expect(cubit.state.imagePending, isFalse);
  });

  test('it is sent again once only, and the chat stays open', () async {
    repo.sendErrors.addAll([renewed, renewed]);
    await cubit.send('Hello');
    expect(repo.sendCallCount, 2);
    expect(cubit.state.notSent, isTrue);
    expect(cubit.state.serverLocked, isFalse);
  });

  test('a conflict is not the end of the chat', () async {
    repo.sendErrors.add(const ApiException(409, 'Conflict'));
    await cubit.send('Hello');
    expect(cubit.state.notSent, isTrue);
    expect(cubit.state.serverLocked, isFalse);
  });

  test('a refusal closes the chat only when the server says it is over',
      () async {
    // The server says it is still open, then cannot be reached.
    repo
      ..sendErrors.addAll([refused, refused])
      ..answer = chat(const Duration(hours: 2));
    await cubit.send('Hello');
    expect(repo.asked, 1);
    expect(cubit.state.serverLocked, isFalse);
    repo.answer = null;
    await cubit.send('Hello');
    expect(repo.asked, 2);
    expect(cubit.state.serverLocked, isFalse);

    // An image is kept for a retry, as after any other failure.
    repo.uploadErrors.addAll([refused, refused]);
    await cubit.sendImage(Uint8List(4), 'image/jpeg');
    expect(cubit.state.imagePending, isTrue);
    expect(cubit.state.serverLocked, isFalse);

    repo.answer = chat(const Duration(seconds: -1));
    await cubit.retryImage();
    expect(cubit.state.serverLocked, isTrue);
    expect(cubit.state.imagePending, isFalse);
    expect(heard, hasLength(2));
  });

  test('the closing time follows the clock of the server, not the phone', () {
    final now = DateTime.now().toUtc();
    ChatConversationDto parse(Duration serverAhead, Duration left,
            {bool saved = false}) =>
        ChatConversationDto.fromJson({
          'id': 'conv-1',
          'appointment_id': 'apt-1',
          'is_locked': false,
          'server_time': now.add(serverAhead).toIso8601String(),
          'expires_at': now.add(serverAhead).add(left).toIso8601String(),
        }, saved: saved);

    // The phone is a day ahead: the chat used to look closed.
    final ahead = parse(const Duration(days: -1), const Duration(hours: 1));
    expect(ahead.isExpired, isFalse);
    expect(ahead.timeLeft.inMinutes, inInclusiveRange(59, 60));
    // The phone is a day behind: it used to look open after the end.
    final behind = parse(const Duration(days: 1), const Duration(hours: -1));
    expect(behind.isExpired, isTrue);
    // A copy kept on the phone cannot know how old its server time is.
    expect(
        parse(const Duration(days: -1), const Duration(hours: 1), saved: true)
            .clockOffset
            .inSeconds,
        0);
  });

  Widget page(ChatConversationDto conversation) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: PatientChatPage(
          conversation: conversation,
          doctorDisplayName: 'Dr. Sample',
          repo: repo,
          myUserId: 'patient-user'));

  testWidgets(
      'a copy that looks closed by a wrong phone clock opens with the answer '
      'of the server, and closes at its time', (tester) async {
    await tester.pumpWidget(page(chat(const Duration(hours: -1))));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('This chat was open until'), findsOneWidget);

    await tester.pumpWidget(
        page(chat(const Duration(hours: 1), offset: const Duration(days: -1))));
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.textContaining('You can message'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a refused message in an open chat keeps the text and the box',
      (tester) async {
    repo
      ..sendErrors.add(refused)
      ..answer = chat(const Duration(hours: 1));
    await tester.pumpWidget(page(chat(const Duration(hours: 2))));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), 'Is this normal?');
    await tester.pump();
    await tester.tap(find.byTooltip('Send message'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.widgetWithText(TextField, 'Is this normal?'), findsOneWidget);
    expect(find.textContaining('NOT SENT'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
