// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/cache/saved_content.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/client_error_reporter.dart';
import 'qna_models.dart';

/// Backs `GET`/`POST /patients/me/qna/questions` (plan's gap #6, M8 — the
/// patient-facing half of the Free Health Q&A system; the Doctor answer-flow
/// side already existed under `/doctor/qna/*`).
class QnaRepository {
  QnaRepository(this.api);
  final ApiClient api;

  dynamic _data(dynamic r) {
    final body = r.data;
    if (body is Map && body.containsKey('data')) return body['data'];
    return body;
  }

  List<dynamic> _listData(dynamic value) {
    if (value is List) return value;
    throw const FormatException('Unexpected response shape.');
  }

  static Map<String, dynamic> _feedQuery(
          QnaChannel channel, int? limit, int? offset) =>
      {
        'include_own_open': true,
        // Left out for the doctors, the server's own default, so this also
        // works with a server from before the channel.
        if (channel != QnaChannel.doctor) 'channel': channel.code,
        if (limit != null) 'limit': limit,
        if (offset != null) 'offset': offset,
      };

  /// The channel check keeps a doctor's answer from ever being shown as a Peer
  /// Navigator's, whatever the server sends.
  static List<AnsweredQuestionDto> _shown(
          Iterable<AnsweredQuestionDto> all, QnaChannel channel) =>
      all.where((q) => !q.isInternalFixture && q.channel == channel).toList();

  /// The questions as last loaded, to show while they load again.
  List<AnsweredQuestionDto>? savedFeed(QnaChannel channel) {
    final saved = SavedContent.list(
        SavedContent.keyOf(
            '/patients/me/qna/questions', _feedQuery(channel, null, null)),
        AnsweredQuestionDto.fromJson);
    return saved == null ? null : _shown(saved, channel);
  }

  Future<List<AnsweredQuestionDto>> feed(
      {QnaChannel channel = QnaChannel.doctor, int? limit, int? offset}) async {
    try {
      final query = _feedQuery(channel, limit, offset);
      final raw = _listData(
          _data(await api.get('/patients/me/qna/questions', query: query)));
      if (offset == null) {
        SavedContent.write(
            SavedContent.keyOf('/patients/me/qna/questions', query), raw);
      }
      return _shown(
          raw.map((e) => AnsweredQuestionDto.fromJson(
              Map<String, dynamic>.from(e as Map))),
          channel);
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Qna', operation: 'load');
      rethrow;
    }
  }

  /// [profileId]: ask on behalf of a dependent profile (§5b); the caller's
  /// own self profile when `null`. Returns the newly created `OPEN` question
  /// (others see it in [feed] only once it is answered).
  Future<AnsweredQuestionDto> submit({
    required String questionText,
    String? category,
    String? profileId,
    QnaChannel channel = QnaChannel.doctor,
  }) async {
    try {
      final response =
          await api.post('/patients/me/qna/questions', idempotent: true, data: {
        'question_text': questionText,
        if (category != null) 'category': category,
        if (profileId != null) 'profile_id': profileId,
        if (channel != QnaChannel.doctor) 'channel': channel.code,
      });
      final question = AnsweredQuestionDto.fromJson(
          Map<String, dynamic>.from(_data(response) as Map));
      if (question.id.isEmpty ||
          question.status != 'OPEN' ||
          question.channel != channel) {
        throw const FormatException('Unexpected question creation response.');
      }
      return question;
    } catch (error, stack) {
      ClientErrorReporter.observe(error, stack,
          screen: 'Qna', operation: 'submit');
      rethrow;
    }
  }
}
