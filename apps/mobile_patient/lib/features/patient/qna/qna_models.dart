// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/l10n/patient_display.dart';

typedef Json = Map<String, dynamic>;

String _textOf(dynamic value, [String fallback = '']) =>
    value == null ? fallback : value.toString();
String? _optionalText(dynamic value) => value?.toString();
DateTime _dateOf(dynamic value) =>
    DateTime.tryParse(_textOf(value))?.toLocal() ??
    DateTime.fromMillisecondsSinceEpoch(0);

/// Who a question is sent to. Doctors answer only the doctors' questions and
/// Peer Navigators only theirs; the two lists never mix.
enum QnaChannel {
  doctor('DOCTOR'),
  peer('PEER');

  const QnaChannel(this.code);
  final String code;
}

/// Mirrors one entry of `GET /patients/me/qna/questions`
/// (`patient_handlers::list_answered_questions`) — a Doctor-answered Free
/// Health Q&A entry (plan's gap #6, M8). Never carries the asking patient's
/// identity: `health_questions`' SELECT grant for `hellodoctor_api` is
/// column-scoped to exclude `author_patient_id`
/// (`20261026000001_canonical_user_isolation`), so there is no field here to
/// parse even if the server tried to send one.
class AnsweredQuestionDto {
  const AnsweredQuestionDto({
    required this.id,
    required this.questionText,
    required this.createdAt,
    required this.answerText,
    required this.answeredAt,
    required this.answeringDoctor,
    required this.answeringDoctorSpecialty,
    this.category,
    this.status = 'ANSWERED',
    this.answeringDoctorVerified = false,
    this.channel = QnaChannel.doctor,
    this.answeringPeer = '',
  });
  final String id, questionText, answerText, answeringDoctor;
  final String answeringDoctorSpecialty;
  final String? category;
  final String status;
  final bool answeringDoctorVerified;
  final QnaChannel channel;

  /// The answering Peer Navigator's name; empty when the server withholds it
  /// (a peer who has since been suspended).
  final String answeringPeer;
  final DateTime createdAt;
  final DateTime? answeredAt;
  bool get isAnswered => status == 'ANSWERED' && answerText.isNotEmpty;
  bool get isInternalFixture => category == 'WEB_FIXTURE';
  String get doctorDisplayName => patientDoctorName(answeringDoctor);
  String get displayCategory =>
      qnaCategories.contains(category) ? category! : qnaOtherCategory;

  factory AnsweredQuestionDto.fromJson(Json j) => AnsweredQuestionDto(
        id: _textOf(j['id']),
        questionText: _textOf(j['question_text']),
        category: _optionalText(j['category']),
        createdAt: _dateOf(j['created_at']),
        answerText: _textOf(j['answer_text']),
        answeredAt: j['answered_at'] == null ? null : _dateOf(j['answered_at']),
        status: _textOf(
            j['status'], j['answer_text'] == null ? 'OPEN' : 'ANSWERED'),
        answeringDoctorVerified: j['answering_doctor_verified'] == true,
        answeringDoctor: _textOf(j['answering_doctor']),
        answeringDoctorSpecialty: _textOf(j['answering_doctor_specialty']),
        channel: j['channel'] == QnaChannel.peer.code
            ? QnaChannel.peer
            : QnaChannel.doctor,
        answeringPeer: _textOf(j['answering_peer']),
      );
}

/// Topics offered when asking a question. The app is HIV-centred, so these
/// are the support-chat categories of reference panel 3, plus "Other".
/// `health_questions.category` is a free-text `VARCHAR(80)`, not a
/// backend-enforced enum, so this list is a client-side choice only. The
/// stored values stay in English; labels are localized where they are shown.
const qnaCategories = <String>[
  'HIV Testing',
  'PrEP',
  'ART',
  'Sexual Health',
  'Stigma & Mental Health',
  qnaOtherCategory,
];

/// Also the display fallback for a question saved under an older topic.
const qnaOtherCategory = 'Other';
