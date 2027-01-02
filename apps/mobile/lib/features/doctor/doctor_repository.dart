// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import '../../core/network/client_error_reporter.dart';
import '../../core/network/api_client.dart';
import '../../core/media/first_photo.dart';
import '../../core/cache/doctor_cache_store.dart';
import '../../core/cache/saved_content.dart';
import '../../core/cache/saved_documents.dart';
import '../../core/cache/saved_photos.dart';
import '../../core/network/connectivity_service.dart';
import '../../core/network/retry_key.dart';
import '../../core/notifications/unread_chats.dart';
import '../../core/video/call_reports.dart';
import '../../core/video/join_eligibility.dart';
import 'call_files.dart';
import 'doctor_models.dart';

class CachedDoctorSnapshot {
  const CachedDoctorSnapshot({
    this.queue,
    this.slots,
    this.chats,
    this.questions,
    this.duty,
    this.profile,
    this.lastUpdatedAt,
  });
  final List<AppointmentDto>? queue;
  final List<SlotDto>? slots;
  final List<ChatDto>? chats;
  final List<QnaDto>? questions;
  final bool? duty;
  final ProfileDto? profile;
  final DateTime? lastUpdatedAt;
  bool get hasAny =>
      queue != null ||
      slots != null ||
      chats != null ||
      questions != null ||
      duty != null ||
      profile != null;
}

class DoctorRepository {
  DoctorRepository(this.api, {this.cache, this.connectivity});
  final ApiClient api;
  final DoctorCacheStore? cache;
  final ConnectivityService? connectivity;

  bool get isOffline => connectivity?.isOffline == true;

  void requireOnline() {
    if (isOffline) {
      throw const ApiException(
          null, 'Internet connection is required for this action.');
    }
  }

  Future<CachedResource?> cached(String key) =>
      cache?.read(key) ?? Future<CachedResource?>.value();

  Future<void> cacheWrite(String key, dynamic value, {Duration? ttl}) =>
      cache?.write(key, value, ttl: ttl) ?? Future<void>.value();
  dynamic data(dynamic r) {
    final body = r.data;
    if (body is Map && body.containsKey('data')) return body['data'];
    return body;
  }

  List<dynamic> listData(dynamic value) {
    if (value is List) return value;
    if (value is Map && value['items'] is List) return value['items'] as List;
    throw const FormatException('Unexpected response shape.');
  }

  Map<String, dynamic> mapData(dynamic value) => value is Map
      ? Map<String, dynamic>.from(value)
      : throw const FormatException('Unexpected response shape.');

  Future<CachedDoctorSnapshot> cachedSnapshot() async {
    final resources = <String, CachedResource?>{};
    for (final key in const [
      'queue',
      'slots',
      'chats',
      'questions',
      'duty',
      'profile'
    ]) {
      resources[key] = await cached(key);
    }
    List<dynamic>? list(String key) {
      final value = resources[key]?.data;
      return value is List ? value : null;
    }

    List<T>? parse<T>(String key, T Function(Map<String, dynamic>) parser) {
      final values = list(key);
      if (values == null) return null;
      try {
        return values
            .map((e) => parser(Map<String, dynamic>.from(e as Map)))
            .toList();
      } catch (_) {
        // Obsolete or corrupt cache data must never prevent startup.
        return null;
      }
    }

    final queue = parse('queue',
        (j) => AppointmentDto.fromJson({...j, 'queue_actionable': false}));
    final slots = parse('slots', SlotDto.fromJson);
    final chats = parse('chats', ChatDto.fromJson);
    final questions = parse('questions', QnaDto.fromJson);
    final dutyData = resources['duty']?.data;
    final profileData = resources['profile']?.data;
    final dates = resources.values
        .whereType<CachedResource>()
        .map((r) => r.cachedAt)
        .toList();
    dates.sort();
    ProfileDto? profile;
    if (profileData is Map) {
      try {
        profile = ProfileDto.fromJson(Map<String, dynamic>.from(profileData));
      } catch (_) {
        profile = null;
      }
    }
    return CachedDoctorSnapshot(
      queue: queue,
      slots: slots,
      chats: chats,
      questions: questions,
      duty: dutyData is Map ? (dutyData['is_on_duty'] == true) : null,
      profile: profile,
      // The oldest part shown: the label never claims fresher data than the
      // stalest piece on screen (bug audit Care L14: a just-saved profile
      // made a days-old queue look current).
      lastUpdatedAt: dates.isEmpty ? null : dates.first,
    );
  }

  Future<ChatDto> conversationForAppointment(AppointmentDto appointment) async {
    requireOnline();
    final raw = mapData(
        data(await api.get('/appointments/${appointment.id}/conversation')));
    return ChatDto.fromJson({
      ...raw,
      'patient_display_name': appointment.patientName,
      'modality': appointment.modality,
      'appointment_status': appointment.status
    });
  }

  Future<List<AppointmentDto>> queue({int limit = 25, int offset = 0}) async {
    try {
      requireOnline();
      final raw = listData(data(await api.get('/doctor/appointments',
          query: {'limit': limit, 'offset': offset, 'view': 'all'})));
      if (offset == 0) {
        await cacheWrite('queue', raw.take(50).toList(),
            ttl: const Duration(minutes: 5));
      }
      return raw
          .map((e) =>
              AppointmentDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Queue', operation: 'load');
      rethrow;
    }
  }

  Future<List<AppointmentDto>> consultationHistory({int offset = 0}) async {
    requireOnline();
    final raw = listData(data(await api.get('/doctor/appointments',
        query: {'limit': 100, 'offset': offset, 'view': 'history'})));
    if (offset == 0) SavedContent.write(_historyKey, raw);
    return raw
        .map(
            (e) => AppointmentDto.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  static const _historyKey = '/doctor/appointments&view=history';

  /// The first page of the consultation history as last loaded.
  List<AppointmentDto>? get savedHistory =>
      SavedContent.list(_historyKey, AppointmentDto.fromJson);

  Future<Json> duty() async {
    try {
      requireOnline();
      final raw = mapData(data(await api.get('/doctor/duty')));
      await cacheWrite('duty', raw, ttl: const Duration(minutes: 10));
      return raw;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Queue', operation: 'load');
      rethrow;
    }
  }

  Future<List<AppointmentDto>> allQueue() async {
    final result = <AppointmentDto>[];
    for (var offset = 0; offset < 10000; offset += 100) {
      final batch = await queue(limit: 100, offset: offset);
      result.addAll(batch);
      if (batch.length < 100) return result;
    }
    throw const ApiException(null, 'Consultations exceed display capacity.');
  }

  Future<List<ChatDto>> allChats() async {
    final result = <ChatDto>[];
    for (var offset = 0; offset < 10000; offset += 100) {
      final batch = await chats(limit: 100, offset: offset);
      result.addAll(batch);
      if (batch.length < 100) return result;
    }
    throw const ApiException(null, 'Conversations exceed display capacity.');
  }

  Future<Json> setDuty(bool value) async {
    try {
      requireOnline();
      final raw = mapData(
          data(await api.put('/doctor/duty', data: {'is_on_duty': value})));
      await cacheWrite('duty', raw, ttl: const Duration(minutes: 10));
      return raw;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Queue', operation: 'update');
      rethrow;
    }
  }

  Future<List<SlotDto>> slots(
      {int limit = 25, int offset = 0, DateTime? day}) async {
    try {
      requireOnline();
      final raw = listData(data(await api.get('/doctor/slots', query: {
        'limit': limit,
        'offset': offset,
        if (day != null)
          'day':
              '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}'
      })));
      if (offset == 0) {
        await cacheWrite('slots', raw.take(100).toList(),
            ttl: const Duration(minutes: 10));
      }
      return raw
          .map((e) => SlotDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Schedule', operation: 'load');
      rethrow;
    }
  }

  Future<List<SlotDto>> allSlots({DateTime? day}) async {
    final result = <SlotDto>[];
    for (var offset = 0; offset < 10000; offset += 100) {
      final batch = await slots(limit: 100, offset: offset, day: day);
      result.addAll(batch);
      if (batch.length < 100) return result;
    }
    throw const ApiException(null, 'Schedule exceeds display capacity.');
  }

  Future<Json> createSlot(DateTime start, DateTime end) async {
    try {
      requireOnline();
      return mapData(data(await api.post('/doctor/slots',
          data: {
            'start_time': start.toUtc().toIso8601String(),
            'end_time': end.toUtc().toIso8601String()
          },
          idempotent: true)));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Schedule', operation: 'create_slot');
      rethrow;
    }
  }

  Future<Json> cancelSlot(String id) async {
    try {
      requireOnline();
      return mapData(data(await api.delete('/doctor/slots/$id')));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Schedule', operation: 'cancel_slot');
      rethrow;
    }
  }

  /// [status] is `"AVAILABLE"` or `"BLOCKED"`. A 409 means the slot is no
  /// longer in the expected prior state (e.g. it was just booked) and
  /// surfaces to the caller as an [ApiException], same as [cancelSlot].
  Future<Json> updateSlotStatus(String id, String status) async {
    try {
      requireOnline();
      return mapData(
          data(await api.patch('/doctor/slots/$id', data: {'status': status})));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Schedule', operation: 'update_slot_status');
      rethrow;
    }
  }

  Future<List<ChatDto>> chats({int limit = 25, int offset = 0}) async {
    try {
      requireOnline();
      final raw = listData(data(await api
          .get('/doctor/chats', query: {'limit': limit, 'offset': offset})));
      if (offset == 0) {
        await cacheWrite('chats', raw.take(50).toList(),
            ttl: const Duration(minutes: 10));
      }
      return raw
          .map((e) => ChatDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Chat', operation: 'load');
      rethrow;
    }
  }

  Future<MessageDto> uploadClinicalImage(String conversationId, Uint8List bytes,
      String mime, String requestKey) async {
    requireOnline();
    final raw = data(await api.post('/chat/$conversationId/attachments',
        idempotencyKey: requestKey,
        upload: true,
        data: {'mime_type': mime, 'base64_content': base64Encode(bytes)}));
    _keepNew(conversationId, [raw]);
    return MessageDto.fromJson(mapData(raw));
  }

  /// Kept on the phone after the first opening: a sent picture never changes
  /// (product owner, 2026-12-24).
  Future<Uint8List> clinicalImage(
      String conversationId, String messageId) async {
    final path = '/chat/$conversationId/messages/$messageId/attachment';
    return (await SavedPhotos.load(path, () async {
      requireOnline();
      final raw = mapData(data(await api.get(path)));
      return base64Decode(raw['base64_content'] as String);
    }, fixed: true))!;
  }

  Future<void> acknowledgeConsultation(String appointmentId) async {
    requireOnline();
    await api.post('/appointments/$appointmentId/trace-ack',
        data: {'event': 'CONSULTATION_OPENED'});
  }

  final _sends = <String, RetryKey>{};
  Future<void> acknowledgeChat(ChatDto chat, String event,
      {List<String> messages = const [], DateTime? clientOccurredAt}) async {
    requireOnline();
    if (chat.appointmentId == null) return;
    await api.post('/appointments/${chat.appointmentId}/trace-ack', data: {
      'event': event,
      'conversation_id': chat.id,
      'message_ids': messages,
      if (clientOccurredAt != null)
        'client_occurred_at': clientOccurredAt.toUtc().toIso8601String(),
    });
  }

  /// Per conversation: the time up to which the patient has read it, from the
  /// `X-Chat-Read-Up-To` header of every messages fetch (2026-11-17).
  final _peerReadUpTo = <String, DateTime>{};
  DateTime? peerReadUpTo(String conversation) => _peerReadUpTo[conversation];

  dynamic _receipted(String conversation, dynamic response) {
    try {
      final raw = response.headers?.value('x-chat-read-up-to');
      if (raw is String && raw.isNotEmpty) {
        final at = DateTime.parse(raw).toUtc();
        final known = _peerReadUpTo[conversation];
        if (known == null || at.isAfter(known)) {
          _peerReadUpTo[conversation] = at;
        }
      }
    } catch (_) {
      // A missing or malformed receipt only means no read tick yet.
    }
    return response;
  }

  /// `POST /chat/:id/read`: the doctor has read up to [messageId].
  Future<void> markChatRead(String conversation, String messageId) async {
    requireOnline();
    await api.post('/chat/$conversation/read',
        data: {'up_to_message_id': messageId});
    UnreadChats.current?.read(conversation);
  }

  /// `GET /chat/unread`: the doctor's consultation chats that hold messages
  /// not read yet.
  Future<Map<String, UnreadChat>> unreadChats() async {
    requireOnline();
    final raw = mapData(data(await api.get('/chat/unread')));
    return {
      for (final c in listData(raw['conversations']))
        '${(c as Map)['conversation_id']}': (
          count: (c['unread_count'] as num).toInt(),
          appointment: '${c['appointment_id']}'
        )
    };
  }

  Future<List<MessageDto>> newerMessages(
      String conversation, MessageDto after) async {
    requireOnline();
    final raw = listData(data(_receipted(
        conversation,
        await api.get('/chat/$conversation/messages',
            query: {'after_time': after.sentAt, 'after_id': after.id}))));
    _keepNew(conversation, raw);
    return raw
        .map((e) => MessageDto.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<MessageDto>> olderMessages(
      String conversation, MessageDto before) async {
    requireOnline();
    final raw = listData(data(await api.get('/chat/$conversation/messages',
        query: {'before_time': before.sentAt, 'before_id': before.id})));
    return raw
        .map((e) => MessageDto.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// The newest messages of a chat as last seen on this phone, to open it with
  /// while the present ones load.
  List<MessageDto>? savedMessages(String id) =>
      SavedContent.list('/chat/$id/messages', MessageDto.fromJson);

  /// The doctor may no longer see this chat: its messages leave the phone.
  void forgetMessages(String id) => SavedContent.remove('/chat/$id/messages');

  /// Adds messages that came in or were sent while the chat was open, so it
  /// opens with them next time.
  void _keepNew(String id, List<dynamic> added) {
    final key = '/chat/$id/messages';
    final kept = SavedContent.peek(key);
    if (kept is! List || added.isEmpty) return;
    final byId = {
      for (final m in [...kept, ...added]) (m as Map)['id']: m
    }.values.toList()
      ..sort((a, b) => '${a['sent_at']}'.compareTo('${b['sent_at']}'));
    SavedContent.write(
        key, byId.length > 50 ? byId.sublist(byId.length - 50) : byId);
  }

  Future<List<MessageDto>> messages(String id) async {
    try {
      final saved = savedMessages(id);
      if (isOffline && saved != null) return saved;
      requireOnline();
      final raw =
          listData(data(_receipted(id, await api.get('/chat/$id/messages'))));
      SavedContent.write('/chat/$id/messages', raw);
      return raw
          .map((e) => MessageDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Chat', operation: 'load');
      rethrow;
    }
  }

  Future<Json> sendMessage(String id, String content) async {
    try {
      requireOnline();
      final send = _sends[id] ??= RetryKey();
      final message = mapData(data(await api.post('/chat/$id/messages',
          data: {'content': content}, idempotencyKey: send.of(content))));
      send.answered();
      _keepNew(id, [message]);
      return message;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Chat', operation: 'send_message');
      rethrow;
    }
  }

  Future<List<Json>> history(String appointment,
      {int limit = 25, int offset = 0}) async {
    try {
      requireOnline();
      return listData(data(await api.get(
              '/doctor/appointments/$appointment/patient-history',
              query: {'limit': limit, 'offset': offset})))
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Patients', operation: 'load');
      rethrow;
    }
  }

  Future<Json> historyDetail(String appointment, String episode) async {
    try {
      requireOnline();
      return mapData(data(await api
          .get('/doctor/appointments/$appointment/patient-history/$episode')));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Patients', operation: 'load');
      rethrow;
    }
  }

  /// Waiting questions are asked for on their own, as for Peer Navigators:
  /// newer answered ones pushed them off the list (edge cases 2027-01-01,
  /// EC-10).
  Future<List<QnaDto>> questions() async {
    try {
      if (isOffline) {
        final saved = await cached('questions');
        if (saved?.data is List) {
          try {
            return (saved!.data as List)
                .map(
                    (e) => QnaDto.fromJson(Map<String, dynamic>.from(e as Map)))
                .toList();
          } catch (_) {
            // Ignore invalid cached DTOs and keep the backend authoritative.
          }
        }
      }
      requireOnline();
      final both = await Future.wait([
        for (final (status, limit) in [('OPEN', 100), ('ANSWERED', 25)])
          api.get('/doctor/qna/questions',
              query: {'limit': limit, 'offset': 0, 'status': status})
      ]);
      // One answered in between is in both lists: the answered one counts.
      final raw = {
        for (final response in both)
          for (final q in listData(data(response))) textOf(mapData(q)['id']): q
      }.values.toList();
      await cacheWrite('questions', raw, ttl: const Duration(minutes: 15));
      return raw
          .map((e) => QnaDto.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Qna', operation: 'load');
      rethrow;
    }
  }

  Future<Json> answer(String id, String answerText) async {
    try {
      requireOnline();
      return mapData(data(await api.post('/doctor/qna/questions/$id/answers',
          data: {'answer_text': answerText})));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Qna', operation: 'update');
      rethrow;
    }
  }

  Future<ProfileDto?> cachedProfile() async {
    final saved = await cached('profile');
    if (saved?.data is Map) {
      try {
        return ProfileDto.fromJson(
            Map<String, dynamic>.from(saved!.data as Map));
      } catch (_) {}
    }
    return null;
  }

  Future<ProfileDto> profile() async {
    try {
      requireOnline();
      final raw = mapData(data(await api.get('/doctor/profile')));
      await cacheWrite('profile', raw, ttl: const Duration(hours: 12));
      return ProfileDto.fromJson(raw);
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Settings', operation: 'load');
      rethrow;
    }
  }

  Future<Json> updateProfile(String name) async {
    try {
      requireOnline();
      return mapData(
          data(await api.patch('/doctor/profile', data: {'full_name': name})));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Settings', operation: 'update');
      rethrow;
    }
  }

  /// Compression and the profile-picture ceiling (40 KB) are server-side
  /// (`UploadSecurityService`) — this client sends the picked image's bytes
  /// unmodified, the same "server is the sole source of truth on size"
  /// choice already made for Rx-photo uploads.
  Future<void> uploadPhoto({
    required Uint8List bytes,
    required String mimeType,
  }) async {
    try {
      requireOnline();
      await api.post('/doctor/profile/photo', upload: true, data: {
        'mime_type': mimeType,
        'base64_content': base64Encode(bytes),
      });
      unawaited(FirstPhoto.current?.remove());
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Settings', operation: 'upload_photo');
      rethrow;
    }
  }

  Future<void> deletePhoto() async {
    try {
      requireOnline();
      await api.delete('/doctor/profile/photo');
      unawaited(FirstPhoto.current?.remove());
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Settings', operation: 'delete_photo');
      rethrow;
    }
  }

  /// Returns `null` when no photo is set (a 404 from the backend) rather
  /// than throwing — "no photo yet" is an expected, common state for this
  /// optional feature, not an error condition the UI needs to surface.
  Future<Uint8List?> fetchPhotoBytes() async {
    try {
      requireOnline();
      final bytes = await api.getBytes('/doctor/profile/photo');
      return Uint8List.fromList(bytes);
    } on ApiException catch (error, stack) {
      if (error.status == 404) return null;
      ClientErrorReporter.observe(error, stack,
          screen: 'Settings', operation: 'fetch_photo');
      rethrow;
    }
  }

  Future<Json?> cachedSummary(String id) async {
    final saved = await cached('summaries');
    if (saved?.data is Map && (saved!.data as Map)[id] is Map) {
      try {
        return _safeSummary(
            Map<String, dynamic>.from((saved.data as Map)[id] as Map));
      } catch (_) {}
    }
    return null;
  }

  Future<Json> summary(String id) async {
    try {
      requireOnline();
      final raw =
          mapData(data(await api.get('/doctor/consultations/$id/summary')));
      final saved = await cached('summaries');
      final summaries = <String, dynamic>{};
      if (saved?.data is Map) {
        summaries.addAll(Map<String, dynamic>.from(saved!.data as Map));
      }
      // Clinical intake requires fresh authorization and is never an offline grant.
      summaries[id] = _safeSummary(raw);
      await cacheWrite('summaries', summaries,
          ttl: const Duration(minutes: 10));
      return raw;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'SmartRx', operation: 'load_consultation');
      rethrow;
    }
  }

  /// Which of a patient's files this doctor has seen in a call since signing
  /// in: ids only, and gone with the session.
  final seenCallFiles = <String>{};

  /// The patient's own files of a consultation, for the call screen. Never
  /// kept on the phone; one that failed the security check is left out.
  Future<List<CallFile>> callFiles(String id) async {
    requireOnline();
    final raw =
        mapData(data(await api.get('/doctor/consultations/$id/summary')));
    if (raw['files_access_ended'] == true) return const [];
    return [
      for (final d in listData(raw['documents']))
        if (d is Map && d['id'] != null && d['security_status'] != 'INFECTED')
          (id: '${d['id']}', mimeType: d['mime_type']?.toString())
    ];
  }

  static Json _safeSummary(Json raw) => {
        for (final key in const [
          'appointment_id',
          'patient_id',
          'status',
          'completed_at',
          'consultation_id',
          'started_at',
          'ended_at'
        ])
          if (raw.containsKey(key)) key: raw[key],
      };

  Future<Json> complete(String id, String outcome) async {
    try {
      requireOnline();
      return mapData(data(await api.post('/consultations/$id/complete',
          data: {'outcome': outcome}, idempotent: true)));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'SmartRx', operation: 'complete_consultation');
      rethrow;
    }
  }

  Future<Json> completeNoRx(String id, String reason) async {
    try {
      requireOnline();
      return mapData(data(await api.post('/consultations/$id/complete-no-rx',
          data: {'reason': reason}, idempotent: true)));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'SmartRx', operation: 'complete_consultation');
      rethrow;
    }
  }

  /// `GET /consultations/:id/join-eligibility` — the server's authoritative,
  /// read-only answer to "may I enter this room now?" (same policy and
  /// authorization as the token mint; issues no token, creates no session).
  Future<JoinEligibility> joinEligibility(String id) async {
    try {
      requireOnline();
      final raw = data(await api.get('/consultations/$id/join-eligibility'));
      final parsed = JoinEligibility.tryParse(raw);
      if (parsed == null) {
        throw const FormatException('Unexpected response shape.');
      }
      return parsed;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Telehealth', operation: 'join_eligibility');
      rethrow;
    }
  }

  /// `POST /consultations/:id/end-call` — the Doctor ended the call, so the
  /// empty room afterwards is a normal end, not an interrupted call that
  /// needs review (product owner decision 2026-12-23).
  Future<void> endCall(String id) async {
    try {
      requireOnline();
      await api.post('/consultations/$id/end-call');
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Telehealth', operation: 'end_call');
      rethrow;
    }
  }

  Future<Json> rtcToken(String id) async {
    try {
      requireOnline();
      return mapData(data(await api.post('/consultations/$id/rtc-token')));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Telehealth', operation: 'mint_rtc_token');
      rethrow;
    }
  }

  /// Best-effort by design (mirrors the backend's own
  /// `record_telemetry_events` fail-open stance: "ingesting observability
  /// data must never be able to break an active consultation") — swallows
  /// failures rather than rethrowing, since every call site fires this
  /// without awaiting into a user-visible error path.
  Future<void> telemetry(String id, List<Map<String, dynamic>> events) =>
      _callReports.send(() async {
        requireOnline();
        await api.post('/consultations/$id/telemetry/events',
            data: {'events': events});
      },
          (error, stack) => ClientErrorReporter.observe(error, stack,
              screen: 'Telehealth', operation: 'call_telemetry'));
  final _callReports = CallReports();

  /// Said once a minute during a call, so the patient's waiting room notices
  /// when this app was closed without leaving.
  Future<void> stillInCall(String id) async {
    try {
      requireOnline();
      await api.post('/consultations/$id/telemetry/events',
          data: {'events': const []});
    } catch (_) {/* said again in a minute */}
  }

  Future<dynamic> uploadPrescription(
      String id, String base64Photo, String? notes,
      {String? mimeType, void Function(int, int)? onSendProgress}) async {
    try {
      requireOnline();
      return mapData(data(await api.post('/consultations/$id/prescription',
          data: {
            'base64_photo': base64Photo,
            'doctor_notes': notes,
            if (mimeType != null) 'mime_type': mimeType
          },
          onSendProgress: onSendProgress,
          upload: true,
          idempotent: true)));
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'SmartRx', operation: 'upload_prescription');
      rethrow;
    }
  }

  /// The ids of the prescription pages this doctor already uploaded for the
  /// consultation (bug audit Care H2: after the app closed mid-dispatch the
  /// doctor could not tell and sent them again).
  Future<Set<String>> uploadedRxPages(String id) async {
    requireOnline();
    return {
      for (final page
          in listData(data(await api.get('/consultations/$id/prescription'))))
        textOf(mapData(page)['id'])
    };
  }

  /// Adds a correction note to a sent prescription; the patient sees it.
  Future<void> addPrescriptionCorrection(String id, String note) async {
    try {
      requireOnline();
      await api.post('/consultations/$id/prescription/corrections',
          data: {'note': note});
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'SmartRx', operation: 'prescription_correction');
      rethrow;
    }
  }

  Future<String> documentUrl(String appointmentId, String documentId,
      {String? currentAppointmentId}) async {
    try {
      requireOnline();
      final url = textOf(mapData(data(await api
          .get('/appointments/$appointmentId/documents/$documentId', query: {
        if (currentAppointmentId != null)
          'current_appointment_id': currentAppointmentId
      })))['download_url']);
      return url.isEmpty ? '' : api.resolveServerUrl(url).toString();
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'SmartRx', operation: 'load_document');
      rethrow;
    }
  }

  /// Remediation E2: mints a fresh, single-use document-download grant via
  /// [documentUrl] and immediately redeems it for the actual bytes, in-memory
  /// — never via `launchUrl`/an external application. The grant is one-time
  /// (server-side `GETDEL`), so this must be called again for every retry
  /// rather than reusing a previously-resolved URL. A file opened before comes
  /// from the phone ([SavedDocuments]).
  Future<TypedBytes> fetchDocumentBytes(String appointmentId, String documentId,
          {String? currentAppointmentId}) =>
      SavedDocuments.load(
          '/appointments/$appointmentId/documents/$documentId'
          '&current=${currentAppointmentId ?? ''}',
          () => _downloadDocument(appointmentId, documentId,
              currentAppointmentId: currentAppointmentId));

  Future<TypedBytes> _downloadDocument(String appointmentId, String documentId,
      {String? currentAppointmentId}) async {
    final url = await documentUrl(appointmentId, documentId,
        currentAppointmentId: currentAppointmentId);
    if (url.isEmpty) {
      throw const ApiException(404, 'This document is unavailable.');
    }
    try {
      return await api.getBytesWithType(url);
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'SmartRx', operation: 'fetch_document_bytes');
      rethrow;
    }
  }
}
