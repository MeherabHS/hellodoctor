// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:convert';
import 'dart:typed_data';

import '../../../core/time/server_clock.dart';
import '../../../core/cache/saved_content.dart';
import '../../../core/cache/saved_photos.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/client_error_reporter.dart';
import '../../../core/network/connectivity_service.dart';
import '../../../core/notifications/unread_chats.dart';
import '../booking/booking_models.dart';
import '../booking/join_eligibility.dart';

typedef Json = Map<String, dynamic>;

Json _map(Object? raw) => Map<String, dynamic>.from(raw as Map);
List<Json> _list(Object? raw) =>
    (raw is List ? raw : const []).whereType<Map>().map(_map).toList();
String _text(Object? v) => v?.toString() ?? '';
DateTime _time(Object? v) =>
    DateTime.tryParse(_text(v))?.toLocal() ??
    DateTime.fromMillisecondsSinceEpoch(0);

/// An approved Peer Navigator a patient can ask for support.
class PeerNavigatorDto {
  const PeerNavigatorDto(
      {required this.id,
      required this.fullName,
      required this.county,
      this.organization,
      this.bio,
      this.nextAvailable});
  final String id, fullName, county;
  final String? organization, bio;
  final DateTime? nextAvailable;
  factory PeerNavigatorDto.fromJson(Json j) => PeerNavigatorDto(
      id: _text(j['id']),
      fullName: _text(j['full_name']),
      county: _text(j['county']),
      organization: j['organization']?.toString(),
      bio: j['bio']?.toString(),
      nextAvailable:
          j['next_available'] == null ? null : _time(j['next_available']));
}

class PeerOpenSlotDto {
  const PeerOpenSlotDto(
      {required this.id, required this.start, required this.end});
  final String id;
  final DateTime start, end;
  factory PeerOpenSlotDto.fromJson(Json j) => PeerOpenSlotDto(
      id: _text(j['id']),
      start: _time(j['start_time']),
      end: _time(j['end_time']));
}

/// One of the patient's own support requests.
class PatientPeerRequestDto {
  const PatientPeerRequestDto(
      {required this.id,
      required this.peerId,
      required this.peerName,
      required this.start,
      required this.end,
      required this.supportType,
      required this.topic,
      required this.status,
      this.declineNote,
      this.conversationId,
      this.callClosed = false,
      this.missedAt});
  final String id, peerId, peerName, supportType, topic, status;

  /// Recorded by the server once the joining window closed and the session
  /// never took place; cleared if it is completed later.
  final DateTime? missedAt;

  /// Nobody answered before its start time. The server says so too, but the
  /// list on the screen can be older than that moment.
  bool get isExpired =>
      status == 'EXPIRED' ||
      (status == 'PENDING' && !start.isAfter(ServerClock.now()));

  /// The status to show: an accepted session that was missed reads MISSED.
  String get displayStatus => isExpired
      ? 'EXPIRED'
      : status == 'ACCEPTED' && missedAt != null
          ? 'MISSED'
          : status;

  /// Server-decided: the session's call window has passed or the call was
  /// hung up, so no call can be started for it.
  final bool callClosed;
  final String? declineNote, conversationId;
  final DateTime start, end;
  bool get isCall => supportType == 'CALL';
  bool get isPending => status == 'PENDING' && !isExpired;
  factory PatientPeerRequestDto.fromJson(Json j) => PatientPeerRequestDto(
      id: _text(j['id']),
      peerId: _text(j['peer_id']),
      peerName: _text(j['peer_name']),
      start: _time(j['start_time']),
      end: _time(j['end_time']),
      supportType: _text(j['support_type']),
      topic: _text(j['topic']),
      status: _text(j['status']),
      declineNote: j['decline_note']?.toString(),
      conversationId: j['conversation_id']?.toString(),
      callClosed: j['call_closed'] == true,
      missedAt: j['missed_at'] == null
          ? null
          : DateTime.tryParse(j['missed_at'].toString()));
}

class PeerChatSummaryDto {
  const PeerChatSummaryDto(
      {required this.id,
      required this.requestId,
      required this.peerName,
      required this.supportType,
      required this.requestStatus,
      required this.start,
      required this.unread,
      this.lastMessage,
      this.lastMessageAt,
      this.callClosed = false});
  final String id, requestId, peerName, supportType, requestStatus;

  /// See [PatientPeerRequestDto.callClosed].
  final bool callClosed;
  final String? lastMessage;
  final DateTime start;
  final DateTime? lastMessageAt;
  final int unread;
  factory PeerChatSummaryDto.fromJson(Json j) => PeerChatSummaryDto(
      id: _text(j['id']),
      requestId: _text(j['request_id']),
      peerName: _text(j['counterpart_name']),
      supportType: _text(j['support_type']),
      requestStatus: _text(j['request_status']),
      start: _time(j['start_time']),
      lastMessage: j['last_message']?.toString(),
      lastMessageAt:
          j['last_message_at'] == null ? null : _time(j['last_message_at']),
      unread: int.tryParse(_text(j['unread_count'])) ?? 0,
      callClosed: j['call_closed'] == true);
}

class PeerChatMessageDto {
  const PeerChatMessageDto(
      {required this.id,
      required this.senderId,
      required this.content,
      required this.sentAt,
      required this.hasImage,
      this.isRead = false,
      this.referral});
  final String id, senderId, content;
  final DateTime sentAt;
  final bool hasImage;

  /// Set when the message is a doctor referral from the peer navigator.
  final PeerReferralDto? referral;

  /// The other party has read it (shown as ticks on the patient's own).
  final bool isRead;
  factory PeerChatMessageDto.fromJson(Json j) => PeerChatMessageDto(
      id: _text(j['id']),
      senderId: _text(j['sender_id']),
      content: _text(j['content']),
      sentAt: _time(j['sent_at']),
      hasImage: j['attachment'] != null,
      isRead: j['is_read'] == true,
      referral: j['referral'] is Map
          ? PeerReferralDto.fromJson(
              Map<String, dynamic>.from(j['referral'] as Map))
          : null);
}

/// A doctor referral card (product owner board "Dual-Sided Doctor Referral
/// Chat", 2026-12-04): who referred, the doctor, and how to book.
class PeerReferralDto {
  const PeerReferralDto(
      {required this.id,
      required this.doctorId,
      required this.doctorName,
      required this.specialty,
      this.peerName,
      this.doctorHasPhoto = false,
      this.recommendedWithinDays = 7});
  final String id, doctorId, doctorName, specialty;
  final String? peerName;
  final bool doctorHasPhoto;
  final int recommendedWithinDays;
  factory PeerReferralDto.fromJson(Json j) => PeerReferralDto(
      id: _text(j['id']),
      doctorId: _text(j['doctor_id']),
      doctorName: _text(j['doctor_name']),
      specialty: _text(j['doctor_specialty']),
      peerName: j['peer_name']?.toString(),
      doctorHasPhoto: j['doctor_has_photo'] == true,
      recommendedWithinDays:
          (j['recommended_within_days'] as num?)?.toInt() ?? 7);
}

/// The Patient app's Peer Navigator API (backend Phase 1-3).
class PatientPeerRepository {
  PatientPeerRepository(this.api, {this.connectivity});
  final ApiClient api;
  final ConnectivityService? connectivity;

  dynamic _data(dynamic r) {
    final body = r.data;
    if (body is Map && body.containsKey('data')) return body['data'];
    return body;
  }

  void _online() {
    if (connectivity?.isOffline == true) {
      throw const ApiException(
          null, 'Internet connection is required for this action.',
          clientKind: 'NEEDS_INTERNET');
    }
  }

  Future<T> _run<T>(String op, Future<T> Function() body) async {
    try {
      _online();
      return await body();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'PeerNavigator', operation: op);
      rethrow;
    }
  }

  /// One part of the peers, the patient's own county first. The first
  /// part is kept, to show while the page loads again.
  Future<(List<PeerNavigatorDto>, int)> peerPart(
          String search, int limit, int offset) =>
      _run('peers', () async {
        final raw = _data(await api.get('/peers', query: {
          'limit': limit,
          'offset': offset,
          if (search.isNotEmpty) 'search': search,
        })) as Map;
        homeCounty = raw['county']?.toString();
        if (search.isEmpty && offset == 0) {
          SavedContent.write('/peers', raw['peers']);
        }
        return (
          _list(raw['peers']).map(PeerNavigatorDto.fromJson).toList(),
          (raw['total'] as num).toInt()
        );
      });

  /// The signed-in patient's county, as the server sorted the peers by it.
  String? homeCounty;

  List<PeerNavigatorDto>? get savedPeers =>
      SavedContent.list('/peers', PeerNavigatorDto.fromJson);

  /// A GET whose answer is kept, to show while the page loads again.
  Future<dynamic> _keep(String path) async {
    final raw = _data(await api.get(path));
    SavedContent.write(path, raw);
    return raw;
  }

  Future<List<PeerOpenSlotDto>> openSlots(String peerId) => _run(
      'peer_slots',
      () async => _list(_data(await api.get('/peers/$peerId/slots')))
          .map(PeerOpenSlotDto.fromJson)
          .toList());

  Future<PatientPeerRequestDto> request(
          {required String slotId,
          required String supportType,
          required String topic}) =>
      _run(
          'peer_request',
          () async => PatientPeerRequestDto.fromJson(_map(_data(
                  await api.post('/peer-requests', idempotent: true, data: {
                'slot_id': slotId,
                'support_type': supportType,
                'topic': topic.trim(),
              })))));

  Future<List<PatientPeerRequestDto>> myRequests() => _run(
      'peer_requests',
      () async => _list(await _keep('/peer-requests'))
          .map(PatientPeerRequestDto.fromJson)
          .toList());
  List<PatientPeerRequestDto>? get savedRequests =>
      SavedContent.list('/peer-requests', PatientPeerRequestDto.fromJson);

  Future<PatientPeerRequestDto> cancel(String requestId) =>
      _run('peer_request_cancel', () async {
        final answer = await api.post('/peer-requests/$requestId/cancel');
        // Asking for the same time again must not bring the cancelled one back.
        api.forgetUnansweredSends();
        return PatientPeerRequestDto.fromJson(_map(_data(answer)));
      });

  Future<List<PeerChatSummaryDto>> chats() => _run(
      'peer_chats',
      () async => _list(await _keep('/peer-chats'))
          .map(PeerChatSummaryDto.fromJson)
          .toList());
  List<PeerChatSummaryDto>? get savedChats =>
      SavedContent.list('/peer-chats', PeerChatSummaryDto.fromJson);

  Future<List<PeerChatMessageDto>> messages(String chatId) => _run(
      'peer_messages',
      () async => _list(await _keep('/peer-chats/$chatId/messages'))
          .map(PeerChatMessageDto.fromJson)
          .toList());

  /// The 50 messages before [before], the oldest one shown.
  Future<List<PeerChatMessageDto>> olderMessages(
          String chatId, PeerChatMessageDto before) =>
      _run(
          'peer_messages_older',
          () async => _list(_data(await api.get('/peer-chats/$chatId/messages',
                      query: {
                    'before_time': before.sentAt.toUtc().toIso8601String(),
                    'before_id': before.id
                  })))
                  .map(PeerChatMessageDto.fromJson)
                  .toList());
  List<PeerChatMessageDto>? savedMessages(String chatId) => SavedContent.list(
      '/peer-chats/$chatId/messages', PeerChatMessageDto.fromJson);

  Future<PeerChatMessageDto> send(String chatId, String content) => _run(
      'peer_send',
      () async => PeerChatMessageDto.fromJson(_map(_data(await api.post(
          '/peer-chats/$chatId/messages',
          idempotent: true,
          data: {'content': content})))));

  /// One JPEG or PNG; the server compresses and stores it encrypted.
  Future<PeerChatMessageDto> sendImage(
          String chatId, Uint8List bytes, String mime, String key) =>
      _run(
          'peer_send_image',
          () async => PeerChatMessageDto.fromJson(_map(_data(await api.post(
                  '/peer-chats/$chatId/attachments',
                  idempotencyKey: key,
                  upload: true,
                  data: {
                    'mime_type': mime,
                    'base64_content': base64Encode(bytes)
                  })))));

  /// Kept on the phone after the first opening: a sent picture never changes
  /// (product owner, 2026-12-24).
  Future<Uint8List> image(String chatId, String messageId) async {
    final path = '/peer-chats/$chatId/messages/$messageId/attachment';
    return (await SavedPhotos.load(
        path,
        () => _run(
            'peer_image',
            () async => base64Decode(
                _map(_data(await api.get(path)))['base64_content'] as String)),
        fixed: true))!;
  }

  Future<void> markRead(String chatId) async {
    await api.post('/peer-chats/$chatId/read');
    UnreadChats.current?.read(chatId);
  }

  /// When the call room opens, from `GET /peer-requests/:id/call` (the same
  /// join-window JSON as a doctor consultation).
  Future<DateTime?> callOpensAt(String requestId) async {
    final raw = _map(_data(await api.get('/peer-requests/$requestId/call')));
    return JoinEligibility.tryParse(raw['join'])?.joinOpenAt;
  }

  Future<RtcSessionDto> rtcToken(String requestId) async =>
      RtcSessionDto.fromJson(
          _map(_data(await api.post('/peer-requests/$requestId/rtc-token'))));
}
