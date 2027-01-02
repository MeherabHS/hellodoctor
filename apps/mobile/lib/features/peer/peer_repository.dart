// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../core/time/server_clock.dart';
import '../../core/cache/saved_content.dart';
import '../../core/cache/saved_photos.dart';
import '../../core/network/api_client.dart';
import '../../core/media/first_photo.dart';
import '../../core/network/retry_key.dart';
import '../../core/notifications/unread_chats.dart';
import '../../core/video/join_eligibility.dart';
import '../doctor/doctor_models.dart' show QnaDto;

typedef Json = Map<String, dynamic>;

Json _map(Object? raw) => Map<String, dynamic>.from(raw as Map);
List<Json> _list(Object? raw) =>
    (raw is List ? raw : const []).whereType<Map>().map(_map).toList();
dynamic _data(dynamic response) => (response.data as Map)['data'];

String _text(Object? v) => v?.toString() ?? '';
DateTime? _time(Object? v) =>
    v == null ? null : DateTime.tryParse(v.toString())?.toUtc();

/// The signed-in Peer Navigator's own profile.
class PeerProfile {
  const PeerProfile(
      {required this.id,
      required this.fullName,
      required this.county,
      required this.approvalStatus,
      this.organization,
      this.bio,
      this.approvalNote});
  final String id, fullName, county, approvalStatus;
  final String? organization, bio, approvalNote;
  bool get approved => approvalStatus == 'APPROVED';
  factory PeerProfile.fromJson(Json j) => PeerProfile(
      id: _text(j['id']),
      fullName: _text(j['full_name']),
      county: _text(j['county']),
      approvalStatus: _text(j['approval_status']),
      organization: j['organization']?.toString(),
      bio: j['bio']?.toString(),
      approvalNote: j['approval_note']?.toString());
}

/// One support request as the peer sees it (no patient identity).
class PeerInboxItem {
  const PeerInboxItem(
      {required this.id,
      required this.patientName,
      required this.start,
      required this.end,
      required this.supportType,
      required this.topic,
      required this.status,
      this.ageRange,
      this.conversationId,
      this.callClosed = false,
      this.missedAt,
      this.referredAt});
  final String id, patientName, supportType, topic, status;

  /// Recorded by the server once the joining window closed and the session
  /// never took place; cleared if it is completed later.
  final DateTime? missedAt;

  /// When this peer referred the patient to a doctor from this session.
  final DateTime? referredAt;

  /// Nobody answered before its start time. The server says so too, but the
  /// list on the screen can be older than that moment.
  bool get isExpired =>
      status == 'EXPIRED' ||
      (status == 'PENDING' && !start.isAfter(ServerClock.now()));

  /// Still waiting for this peer's answer.
  bool get isPending => status == 'PENDING' && !isExpired;

  /// The status to show: an accepted session that was missed reads MISSED.
  String get displayStatus => isExpired
      ? 'EXPIRED'
      : status == 'ACCEPTED' && missedAt != null
          ? 'MISSED'
          : status;

  /// Server-decided: the session's call window has passed or the call was
  /// hung up, so no call can be started for it.
  final bool callClosed;
  final String? ageRange, conversationId;
  final DateTime start, end;
  bool get isCall => supportType == 'CALL';
  factory PeerInboxItem.fromJson(Json j) => PeerInboxItem(
      id: _text(j['id']),
      patientName: _text(j['patient_display_name']),
      ageRange: j['patient_age_range']?.toString(),
      start: _time(j['start_time']) ?? DateTime.now(),
      end: _time(j['end_time']) ?? DateTime.now(),
      supportType: _text(j['support_type']),
      topic: _text(j['topic']),
      status: _text(j['status']),
      conversationId: j['conversation_id']?.toString(),
      callClosed: j['call_closed'] == true,
      missedAt: _time(j['missed_at']),
      referredAt: _time(j['referred_at']));
}

class PeerSlot {
  const PeerSlot(
      {required this.id,
      required this.start,
      required this.end,
      required this.status});
  final String id, status;
  final DateTime start, end;

  /// Asked for, but nobody answered before it began.
  bool get isUnanswered =>
      status == 'REQUESTED' && !start.isAfter(ServerClock.now());
  factory PeerSlot.fromJson(Json j) => PeerSlot(
      id: _text(j['id']),
      start: _time(j['start_time']) ?? DateTime.now(),
      end: _time(j['end_time']) ?? DateTime.now(),
      status: _text(j['status']));
}

class PeerChatSummary {
  const PeerChatSummary(
      {required this.id,
      required this.requestId,
      required this.name,
      required this.supportType,
      required this.requestStatus,
      required this.start,
      required this.unread,
      this.lastMessage,
      this.lastMessageAt,
      this.callClosed = false});
  final String id, requestId, name, supportType, requestStatus;

  /// See [PeerInboxItem.callClosed].
  final bool callClosed;
  final String? lastMessage;
  final DateTime start;
  final DateTime? lastMessageAt;
  final int unread;
  factory PeerChatSummary.fromJson(Json j) => PeerChatSummary(
      id: _text(j['id']),
      requestId: _text(j['request_id']),
      name: _text(j['counterpart_name']),
      supportType: _text(j['support_type']),
      requestStatus: _text(j['request_status']),
      start: _time(j['start_time']) ?? DateTime.now(),
      lastMessage: j['last_message']?.toString(),
      lastMessageAt: _time(j['last_message_at']),
      unread: int.tryParse(_text(j['unread_count'])) ?? 0,
      callClosed: j['call_closed'] == true);
}

class PeerChatMessage {
  const PeerChatMessage(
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

  /// Set when the message is a doctor referral card.
  final PeerReferral? referral;

  /// The other person has read it (double tick).
  final bool isRead;
  factory PeerChatMessage.fromJson(Json j) => PeerChatMessage(
      id: _text(j['id']),
      senderId: _text(j['sender_id']),
      content: _text(j['content']),
      sentAt: _time(j['sent_at']) ?? DateTime.now(),
      hasImage: j['attachment'] != null,
      isRead: j['is_read'] == true,
      referral: j['referral'] is Map
          ? PeerReferral.fromJson(_map(j['referral']))
          : null);
}

/// A doctor referral as both chat parties see it (product owner boards
/// "Peer Navigator Doctor Referral Workflow" and "Dual-Sided Doctor Referral
/// Chat", 2026-12-04).
class PeerReferral {
  const PeerReferral(
      {required this.id,
      required this.doctorId,
      required this.doctorName,
      required this.specialty,
      required this.reason,
      this.peerName,
      this.doctorHasPhoto = false,
      this.recommendedWithinDays = 7});
  final String id, doctorId, doctorName, specialty, reason;
  final String? peerName;
  final bool doctorHasPhoto;
  final int recommendedWithinDays;
  factory PeerReferral.fromJson(Json j) => PeerReferral(
      id: _text(j['id']),
      doctorId: _text(j['doctor_id']),
      doctorName: _text(j['doctor_name']),
      specialty: _text(j['doctor_specialty']),
      reason: _text(j['reason']),
      peerName: j['peer_name']?.toString(),
      doctorHasPhoto: j['doctor_has_photo'] == true,
      recommendedWithinDays:
          (j['recommended_within_days'] as num?)?.toInt() ?? 7);
}

/// A doctor a Peer Navigator can refer to (`GET /peer/referral-doctors`).
class ReferralDoctor {
  const ReferralDoctor(
      {required this.id,
      required this.name,
      required this.specialty,
      this.hasPhoto = false,
      this.nextAvailable});
  final String id, name, specialty;
  final bool hasPhoto;
  final DateTime? nextAvailable;
  factory ReferralDoctor.fromJson(Json j) => ReferralDoctor(
      id: _text(j['id']),
      name: _text(j['full_name']),
      specialty: _text(j['primary_specialty']),
      hasPhoto: j['profile_picture_updated_at'] != null,
      nextAvailable: _time(j['next_available']));
}

/// The Care app's Peer Navigator API (backend Phase 1-3).
/// Where the programme works (product owner, 2027-01-02). The server has the
/// same list; a peer who chose Siaya before keeps it until they change it.
const peerCounties = ['Kisumu', 'Nairobi'];

/// The chats of [chats] that hold messages the peer has not read.
Map<String, UnreadChat> unreadPeerChats(List<PeerChatSummary> chats) => {
      for (final c in chats)
        if (c.unread > 0) c.id: (count: c.unread, appointment: null)
    };

class PeerRepository {
  PeerRepository(this.api);
  final ApiClient api;

  /// Keeps an answer for the next visit of its page.
  static List<Json> _keep(String key, Object? raw) {
    SavedContent.write(key, raw);
    return _list(raw);
  }

  static const _profileKey = '/peer/profile';
  static PeerProfile _keepProfile(Object? raw) {
    final profile = PeerProfile.fromJson(_map(raw));
    SavedContent.write(_profileKey, raw);
    return profile;
  }

  Future<PeerProfile> profile() async =>
      _keepProfile(_data(await api.get(_profileKey)));

  /// The profile as last loaded, to open the app with. The server decides
  /// again what this account may do, at every request.
  Future<PeerProfile?> savedProfile() async {
    await SavedContent.ready;
    return SavedContent.one(_profileKey, PeerProfile.fromJson);
  }

  Future<PeerProfile> updateProfile(
          {String? fullName,
          String? county,
          String? organization,
          String? bio}) async =>
      _keepProfile(_data(await api.patch(_profileKey, data: {
        if (fullName != null) 'full_name': fullName,
        if (county != null) 'county': county,
        if (organization != null) 'organization': organization,
        if (bio != null) 'bio': bio,
      })));

  /// Saves the peer's own profile photo (JPEG or PNG); the server
  /// compresses it and stores it encrypted.
  Future<void> uploadPhoto(Uint8List bytes, String mime) async {
    await api.post('/peer/profile/photo',
        upload: true,
        data: {'mime_type': mime, 'base64_content': base64Encode(bytes)});
    unawaited(FirstPhoto.current?.remove());
  }

  Future<void> removePhoto() async {
    await api.delete('/peer/profile/photo');
    unawaited(FirstPhoto.current?.remove());
  }

  /// The own photo; null when none is set.
  Future<Uint8List?> photo() async {
    try {
      return Uint8List.fromList(await api.getBytes('/peer/profile/photo'));
    } on ApiException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<List<PeerInboxItem>> requests({String? status}) async {
    final raw = _data(await api
        .get('/peer/requests', query: {if (status != null) 'status': status}));
    return (status == null ? _keep(_requestsKey, raw) : _list(raw))
        .map(PeerInboxItem.fromJson)
        .toList();
  }

  static const _requestsKey = '/peer/requests';

  /// The requests as last loaded, for counting them. Never to act on: one of
  /// them may have been answered since.
  List<PeerInboxItem>? get savedRequests =>
      SavedContent.list(_requestsKey, PeerInboxItem.fromJson);

  /// The requests when they were loaded in the last half minute.
  List<PeerInboxItem>? get recentRequests =>
      SavedContent.isRecent(_requestsKey) ? savedRequests : null;

  Future<PeerInboxItem> decide(String id, String action, {String? note}) async {
    SavedContent.outdate(_requestsKey);
    try {
      return PeerInboxItem.fromJson(_map(_data(await api
          .post('/peer/requests/$id/$action', data: {
        if (note != null && note.trim().isNotEmpty) 'note': note.trim()
      }))));
    } finally {
      // Also what was loaded while this was being sent.
      SavedContent.outdate(_requestsKey);
    }
  }

  static Json _span(DateTime from, DateTime to) => {
        'from': from.toUtc().toIso8601String(),
        'to': to.toUtc().toIso8601String(),
      };

  Future<List<PeerSlot>> slots(DateTime from, DateTime to) async => _keep(
          SavedContent.keyOf('/peer/slots', _span(from, to)),
          _data(await api.get('/peer/slots', query: _span(from, to))))
      .map(PeerSlot.fromJson)
      .toList();

  /// These slots as last loaded.
  List<PeerSlot>? savedSlots(DateTime from, DateTime to) => SavedContent.list(
      SavedContent.keyOf('/peer/slots', _span(from, to)), PeerSlot.fromJson);

  Future<PeerSlot> addSlot(DateTime start) async =>
      PeerSlot.fromJson(_map(_data(await api.post('/peer/slots',
          data: {'start_time': start.toUtc().toIso8601String()},
          idempotent: true))));

  Future<void> removeSlot(String id) async => api.delete('/peer/slots/$id');

  /// Open questions on the peer channel: [status] is OPEN or ANSWERED.
  Future<List<QnaDto>> questions(String status) async => _keep(
          '/peer/qna/questions&status=$status',
          _data(await api.get('/peer/qna/questions',
              query: {'status': status, 'limit': 100})))
      .map(QnaDto.fromJson)
      .toList();

  /// These questions as last loaded.
  List<QnaDto>? savedQuestions(String status) =>
      SavedContent.list('/peer/qna/questions&status=$status', QnaDto.fromJson);

  Future<void> answerQuestion(String id, String answer) async => api
      .post('/peer/qna/questions/$id/answers', data: {'answer_text': answer});

  Future<List<PeerChatSummary>> chats() async =>
      _keep('/peer-chats', _data(await api.get('/peer-chats')))
          .map(PeerChatSummary.fromJson)
          .toList();

  /// The conversations as last loaded.
  List<PeerChatSummary>? get savedChats =>
      SavedContent.list('/peer-chats', PeerChatSummary.fromJson);

  Future<List<PeerChatMessage>> messages(String chatId) async {
    final path = '/peer-chats/$chatId/messages';
    return _keep(path, _data(await api.get(path)))
        .map(PeerChatMessage.fromJson)
        .toList();
  }

  /// The 50 messages before [before], the oldest one shown.
  Future<List<PeerChatMessage>> olderMessages(
          String chatId, PeerChatMessage before) async =>
      _list(_data(await api.get('/peer-chats/$chatId/messages', query: {
        'before_time': before.sentAt.toUtc().toIso8601String(),
        'before_id': before.id
      })))
          .map(PeerChatMessage.fromJson)
          .toList();

  /// The messages of a chat as last seen on this phone.
  List<PeerChatMessage>? savedMessages(String chatId) => SavedContent.list(
      '/peer-chats/$chatId/messages', PeerChatMessage.fromJson);

  /// Adds a message just sent, so the chat opens with it next time.
  Json _sent(String chatId, dynamic response) {
    final raw = _map(_data(response));
    final path = '/peer-chats/$chatId/messages';
    final kept = SavedContent.peek(path);
    if (kept is List) {
      SavedContent.write(path, [
        for (final m in kept)
          if ((m as Map)['id'] != raw['id']) m,
        raw
      ]);
    }
    return raw;
  }

  /// A send whose answer was lost keeps its key: sending the same text
  /// again soon reuses it, so the server returns the first copy instead of
  /// storing a second (bug audit Care L11: every call had a new key). As
  /// the doctor chat does.
  final _sends = <String, RetryKey>{};

  Future<PeerChatMessage> send(String chatId, String content) async {
    final send = _sends[chatId] ??= RetryKey();
    final message = PeerChatMessage.fromJson(_sent(
        chatId,
        await api.post('/peer-chats/$chatId/messages',
            data: {'content': content}, idempotencyKey: send.of(content))));
    send.answered();
    return message;
  }

  /// One part of the verified doctors to refer to, who is free first.
  /// [specialties] are all there are, not only those of the doctors loaded so
  /// far. The first part is kept, to show while the page loads again.
  Future<(List<ReferralDoctor>, int)> referralDoctorPart(
      String search, String? specialty, int limit, int offset) async {
    final raw = _data(await api.get('/peer/referral-doctors', query: {
      'limit': limit,
      'offset': offset,
      if (search.isNotEmpty) 'search': search,
      if (specialty != null) 'specialty': specialty,
    })) as Map;
    specialties = [for (final s in raw['specialties'] as List) s.toString()];
    if (search.isEmpty && specialty == null && offset == 0) {
      SavedContent.write('/peer/referral-doctors', raw['doctors']);
    }
    return (
      _list(raw['doctors']).map(ReferralDoctor.fromJson).toList(),
      (raw['total'] as num).toInt()
    );
  }

  List<String> specialties = const [];

  /// The whole list as last loaded. A referral is checked by the server.
  List<ReferralDoctor>? get savedReferralDoctors =>
      SavedContent.list('/peer/referral-doctors', ReferralDoctor.fromJson);

  /// Sends a doctor referral into the chat; returns the referral message.
  Future<PeerChatMessage> refer(
          String chatId, String doctorId, String reason) async =>
      PeerChatMessage.fromJson(_sent(
          chatId,
          await api.post('/peer-chats/$chatId/referrals',
              data: {'doctor_id': doctorId, 'reason': reason.trim()})));

  /// One JPEG or PNG; the server compresses and stores it encrypted.
  Future<PeerChatMessage> sendImage(
          String chatId, Uint8List bytes, String mime, String key) async =>
      PeerChatMessage.fromJson(_sent(
          chatId,
          await api.post('/peer-chats/$chatId/attachments',
              idempotencyKey: key,
              upload: true,
              data: {
                'mime_type': mime,
                'base64_content': base64Encode(bytes)
              })));

  /// Kept on the phone after the first opening: a sent picture never changes
  /// (product owner, 2026-12-24).
  Future<Uint8List> image(String chatId, String messageId) async {
    final path = '/peer-chats/$chatId/messages/$messageId/attachment';
    return (await SavedPhotos.load(path, () async {
      final raw = _map(_data(await api.get(path)));
      return base64Decode(raw['base64_content'] as String);
    }, fixed: true))!;
  }

  Future<void> markRead(String chatId) async {
    await api.post('/peer-chats/$chatId/read');
    UnreadChats.current?.read(chatId);
  }

  /// Same JSON as the doctor join-eligibility endpoint, from `/call`.
  Future<JoinEligibility?> joinEligibility(String requestId) async {
    final raw = _map(_data(await api.get('/peer-requests/$requestId/call')));
    return JoinEligibility.tryParse(raw['join']);
  }

  Future<Json> rtcToken(String requestId) async =>
      _map(_data(await api.post('/peer-requests/$requestId/rtc-token')));

  /// The three current Peer documents shown at sign-up.
  Future<List<Json>> peerDocuments() async =>
      _list(_data(await api.get('/legal/documents')))
          .where((d) => _text(d['document_type']).startsWith('PEER_'))
          .toList();

  Future<void> register(
      {required String fullName,
      required String email,
      required String phone,
      required String dateOfBirth,
      required String password,
      required String county,
      String? organization,
      required List<Json> acceptedDocuments}) async {
    await api.post('/auth/peer/register', data: {
      'full_name': fullName,
      'email': email,
      'phone_number': phone,
      'date_of_birth': dateOfBirth,
      'password': password,
      'county': county,
      if (organization != null && organization.trim().isNotEmpty)
        'organization': organization.trim(),
      'accepted_documents': [
        for (final d in acceptedDocuments)
          {'type': d['document_type'], 'version': d['version']}
      ],
    });
  }
}
