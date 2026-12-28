// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:dio/dio.dart' show CancelToken;
import 'dart:convert';
import 'dart:typed_data';
import 'dart:math';
import '../../../core/cache/saved_content.dart';
import '../../../core/cache/saved_photos.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/client_error_reporter.dart';
import '../../../core/network/connectivity_service.dart';
import '../../../core/notifications/unread_chats.dart';
import 'chat_models.dart';
import '../home/home_models.dart';

/// Backs the 24-hour clinical chat: `GET /appointments/:id/conversation`
/// (plan's gap #3, closed alongside this milestone — resolves which
/// conversation belongs to an appointment, the piece that was missing) and
/// the pre-existing `GET/POST /chat/:id/messages`. The newest messages are
/// kept on the phone, encrypted, so a chat opens with them (product owner,
/// 2026-12-24: "like Messenger"). Writing always needs the server, which
/// refuses it once the 24-hour window has closed.
class ChatRepository {
  ChatRepository(this.api, {this.connectivity});
  final ApiClient api;
  final ConnectivityService? connectivity;
  final _pendingMessages = <String, ({String content, String key})>{};

  /// Per conversation: the time up to which the other party has read it, from
  /// the `X-Chat-Read-Up-To` header of every messages fetch (no extra request).
  final _peerReadUpTo = <String, DateTime>{};
  DateTime? peerReadUpTo(String conversation) => _peerReadUpTo[conversation];

  void _recordReceipt(String conversation, dynamic response) {
    try {
      final raw = response.headers?.value('x-chat-read-up-to');
      if (raw is! String || raw.isEmpty) return;
      final at = DateTime.parse(raw).toUtc();
      final known = _peerReadUpTo[conversation];
      if (known == null || at.isAfter(known)) _peerReadUpTo[conversation] = at;
    } catch (_) {
      // A missing or malformed receipt only means no read tick yet.
    }
  }

  /// `POST /chat/:id/read`: this user has read the conversation up to
  /// [messageId]. Best-effort; a failure is retried with the next message.
  Future<void> markRead(String conversation, String messageId) async {
    requireOnline();
    await api.post('/chat/$conversation/read',
        data: {'up_to_message_id': messageId});
    UnreadChats.current?.read(conversation);
  }

  /// `GET /chat/unread`: the consultation chats of [profileId] that hold
  /// messages not read yet.
  Future<Map<String, UnreadChat>> unread({String? profileId}) async {
    requireOnline();
    final raw = _data(await api.get('/chat/unread',
        query: {if (profileId != null) 'profile_id': profileId})) as Map;
    return {
      for (final c in _listData(raw['conversations']))
        '${(c as Map)['conversation_id']}': (
          count: (c['unread_count'] as num).toInt(),
          appointment: '${c['appointment_id']}'
        )
    };
  }

  Future<void> acknowledge(
      String appointment, String? conversation, String event,
      {List<String> messages = const [],
      DateTime? clientOccurredAt,
      CancelToken? cancelToken}) async {
    requireOnline();
    await api.post('/appointments/$appointment/trace-ack',
        cancelToken: cancelToken,
        data: {
          'event': event,
          'conversation_id': conversation,
          'message_ids': messages,
          if (clientOccurredAt != null)
            'client_occurred_at': clientOccurredAt.toUtc().toIso8601String(),
        });
  }

  Future<List<ChatMessageDto>> newerMessages(
      String conversation, ChatMessageDto after) async {
    requireOnline();
    final response = await api.get('/chat/$conversation/messages', query: {
      'after_time': after.sentAt.toUtc().toIso8601String(),
      'after_id': after.id
    });
    _recordReceipt(conversation, response);
    final raw = _listData(_data(response));
    _keepNew(conversation, raw);
    return raw
        .map(
            (e) => ChatMessageDto.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<ChatMessageDto>> olderMessages(
      String conversation, ChatMessageDto before) async {
    requireOnline();
    final raw = _listData(_data(await api.get('/chat/$conversation/messages',
        query: {
          'before_time': before.sentAt.toUtc().toIso8601String(),
          'before_id': before.id
        })));
    return raw
        .map(
            (e) => ChatMessageDto.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  dynamic _receipted(String conversation, dynamic response) {
    _recordReceipt(conversation, response);
    return response;
  }

  bool get isOffline => connectivity?.isOffline == true;

  void requireOnline() {
    if (isOffline) {
      throw const ApiException(
          null, 'Internet connection is required for this action.',
          clientKind: 'NEEDS_INTERNET');
    }
  }

  dynamic _data(dynamic r) {
    final body = r.data;
    if (body is Map && body.containsKey('data')) return body['data'];
    return body;
  }

  List<dynamic> _listData(dynamic value) {
    if (value is List) return value;
    throw const FormatException('Unexpected response shape.');
  }

  /// Throws a 404 `ApiException` if the appointment has no conversation yet
  /// — real before `CONFIRMED` (the conversation is only created once
  /// payment is confirmed; see `AppointmentService::process_payment_webhook`)
  /// — callers should show this as "chat opens once your appointment is
  /// confirmed," not a generic error.
  Future<ChatConversationDto> conversationForAppointment(
      String appointmentId) async {
    try {
      requireOnline();
      final raw =
          _data(await api.get('/appointments/$appointmentId/conversation'));
      SavedContent.write(_conversationKey(appointmentId), raw);
      return ChatConversationDto.fromJson(
          Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Chat', operation: 'resolve_conversation');
      rethrow;
    }
  }

  static String _conversationKey(String appointment) =>
      '/appointments/$appointment/conversation';

  /// The chat as last loaded, so that it opens at once.
  ChatConversationDto? savedConversation(String appointment) =>
      SavedContent.one(_conversationKey(appointment),
          (j) => ChatConversationDto.fromJson(j, saved: true));

  static Map<String, dynamic> _pageQuery(String? profileId, int offset) => {
        'limit': 100,
        'offset': offset,
        if (profileId != null) 'profile_id': profileId,
      };

  /// The first page as last loaded, to show while it loads again.
  List<AppointmentSummaryDto>? savedConsultations({String? profileId}) =>
      SavedContent.list(
          SavedContent.keyOf(
              '/patients/me/appointments', _pageQuery(profileId, 0)),
          AppointmentSummaryDto.fromJson);

  /// The newest messages as last loaded (at most 50).
  List<ChatMessageDto>? savedMessages(String conversation) => SavedContent.list(
      '/chat/$conversation/messages', ChatMessageDto.fromJson);

  /// Adds messages that came in or were sent while the chat was open, so it
  /// opens with them next time.
  void _keepNew(String conversation, List<dynamic> added) {
    final key = '/chat/$conversation/messages';
    final kept = SavedContent.peek(key);
    if (kept is! List || added.isEmpty) return;
    final byId = {
      for (final m in [...kept, ...added]) (m as Map)['id']: m
    }.values.toList()
      ..sort((a, b) => '${a['sent_at']}'.compareTo('${b['sent_at']}'));
    SavedContent.write(
        key, byId.length > 50 ? byId.sublist(byId.length - 50) : byId);
  }

  Future<List<AppointmentSummaryDto>> consultationPage(
      {String? profileId, int offset = 0}) async {
    requireOnline();
    final query = _pageQuery(profileId, offset);
    final raw = _listData(
        _data(await api.get('/patients/me/appointments', query: query)));
    if (offset == 0) {
      SavedContent.write(
          SavedContent.keyOf('/patients/me/appointments', query), raw);
    }
    return raw
        .map((e) =>
            AppointmentSummaryDto.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// On-demand lookup for notification navigation; never a polling source.
  Future<List<AppointmentSummaryDto>> consultations({String? profileId}) async {
    final result = <AppointmentSummaryDto>[];
    for (var offset = 0;; offset += 100) {
      final page = await consultationPage(profileId: profileId, offset: offset);
      result.addAll(page);
      if (page.length < 100) return result;
    }
  }

  /// Kept on the phone after the first opening: a sent picture never changes
  /// (product owner, 2026-12-24).
  Future<Uint8List> clinicalImage(
      String conversationId, String messageId) async {
    final path = '/chat/$conversationId/messages/$messageId/attachment';
    return (await SavedPhotos.load(path, () async {
      requireOnline();
      final raw = _data(await api.get(path)) as Map;
      return base64Decode(raw['base64_content'] as String);
    }, fixed: true))!;
  }

  /// Sends a JPEG or PNG into the consultation chat. The server sanitises
  /// and re-encodes it into private encrypted storage. [key] is reused when
  /// the patient retries the same image, so a retry never posts it twice.
  Future<ChatMessageDto> uploadClinicalImage(String conversationId,
      Uint8List bytes, String mimeType, String key) async {
    try {
      requireOnline();
      final raw = _data(await api.post('/chat/$conversationId/attachments',
          idempotencyKey: key,
          upload: true,
          data: {
            'mime_type': mimeType,
            'base64_content': base64Encode(bytes)
          }));
      _keepNew(conversationId, [raw]);
      return ChatMessageDto.fromJson(Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Chat', operation: 'upload_image');
      rethrow;
    }
  }

  Future<List<ChatMessageDto>> messages(String conversationId) async {
    try {
      requireOnline();
      final raw = _listData(_data(_receipted(
          conversationId, await api.get('/chat/$conversationId/messages'))));
      SavedContent.write('/chat/$conversationId/messages', raw);
      return raw
          .map((e) =>
              ChatMessageDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Chat', operation: 'load_messages');
      rethrow;
    }
  }

  /// `idempotent: true` — a retried double-submit of the same tap must not
  /// post the message twice.
  Future<ChatMessageDto> sendMessage(
      String conversationId, String content) async {
    try {
      requireOnline();
      if (_pendingMessages[conversationId]?.content != content) {
        final key = List.generate(
            16,
            (_) => Random.secure()
                .nextInt(256)
                .toRadixString(16)
                .padLeft(2, '0')).join();
        _pendingMessages[conversationId] = (content: content, key: key);
      }
      final raw = _data(await api.post('/chat/$conversationId/messages',
          idempotencyKey: _pendingMessages[conversationId]!.key,
          data: {'content': content}));
      _pendingMessages.remove(conversationId);
      _keepNew(conversationId, [raw]);
      return ChatMessageDto.fromJson(Map<String, dynamic>.from(raw as Map));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Chat', operation: 'send_message');
      rethrow;
    }
  }
}
