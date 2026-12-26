// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/network/keep_fresh.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/empty_art.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../l10n/app_localizations.dart';
import '../modules/afya_module_widgets.dart';
import 'qna_cubit.dart';
import 'qna_models.dart';
import '../../../core/widgets/appear.dart';

/// The topic's name in the app's language; the stored value stays English.
String qnaTopicLabel(AppLocalizations l, String topic) => switch (topic) {
      'HIV Testing' => l.supportCatTesting,
      'PrEP' => l.supportCatPrep,
      'ART' => l.supportCatArt,
      'Sexual Health' => l.supportCatSexualHealth,
      'Stigma & Mental Health' => l.supportCatStigma,
      _ => l.qnaTopicOther,
    };

class QnaTopicIcon extends StatelessWidget {
  const QnaTopicIcon(this.topic, {super.key, this.size = 56});
  final String topic;
  final double size;
  @override
  Widget build(BuildContext context) {
    final (colors, icon) = switch (topic) {
      'HIV Testing' => (
          const [Color(0xFF22B886), Color(0xFF0C9A6C)],
          Icons.science_rounded
        ),
      'PrEP' => (
          const [Color(0xFF16A7A2), Color(0xFF0B8389)],
          Icons.medication_rounded
        ),
      // The awareness ribbon.
      'ART' => (const [Color(0xFFF4697A), Color(0xFFE23A50)], null),
      'Sexual Health' => (
          const [Color(0xFFA176EA), Color(0xFF7C4FD2)],
          Icons.favorite_rounded
        ),
      'Stigma & Mental Health' => (
          const [Color(0xFF6578EC), Color(0xFF3F51C9)],
          Icons.psychology_rounded
        ),
      _ => (const [Color(0xFF22B886), Color(0xFF0C9A6C)], Icons.forum_rounded),
    };
    return AfyaGradientIcon(
        colors: colors, icon: icon, ribbon: icon == null, size: size);
  }
}

/// The patient's waiting questions and everybody's published answers. Opened
/// only by "See open questions": listed on the asking page they made it long
/// (product owner, 2026-12-24).
class OpenQuestionsPage extends StatefulWidget {
  const OpenQuestionsPage({super.key, required this.cubit});
  final QnaCubit cubit;
  @override
  State<OpenQuestionsPage> createState() => _OpenQuestionsPageState();
}

class _OpenQuestionsPageState extends State<OpenQuestionsPage> {
  @override
  void initState() {
    super.initState();
    widget.cubit.load();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
        appBar: AppBar(title: Text(l.qnaListTitle)),
        body: SafeArea(
            child: KeepFresh(
                refresh: () => widget.cubit.load(quiet: true),
                child: RefreshIndicator(
                    onRefresh: widget.cubit.load,
                    child: BlocBuilder<QnaCubit, QnaState>(
                        bloc: widget.cubit,
                        builder: (context, state) {
                          final questions = state.questions
                              .where((q) => !q.isInternalFixture)
                              .toList();
                          return ListView.builder(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                              itemCount: questions.length + 1,
                              itemBuilder: (_, i) => i == 0
                                  ? _status(l, state, questions.isEmpty)
                                  : Padding(
                                      key: ValueKey(
                                          'question-${questions[i - 1].id}'),
                                      padding:
                                          const EdgeInsets.only(bottom: 12),
                                      child: Appear(
                                          index: i - 1,
                                          child:
                                              QuestionCard(questions[i - 1]))));
                        })))));
  }

  /// What is above the cards: an error, or that there are none (yet).
  Widget _status(AppLocalizations l, QnaState state, bool none) {
    if (state.error != null) {
      return InlineError(state.error!, onRetry: widget.cubit.load);
    }
    if (!none) return const SizedBox.shrink();
    if (state.loading) return const SkeletonBlock(height: 120);
    return EmptyState(
        icon: Icons.forum_outlined,
        character: widget.cubit.channel == QnaChannel.peer
            ? AfyaCharacter.peer
            : AfyaCharacter.doctor,
        title: l.qnaEmptyTitle,
        message: l.qnaEmptyBody);
  }
}

class QuestionCard extends StatelessWidget {
  const QuestionCard(this.question, {super.key, this.expanded = false});
  final AnsweredQuestionDto question;

  /// The whole answer, on its own page.
  final bool expanded;

  static const _answerStyle =
      TextStyle(fontSize: 14, height: 1.5, color: PatientTokens.ink);

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AfyaCard(
        padding: const EdgeInsets.all(14),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            QnaTopicIcon(question.displayCategory, size: 38),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(qnaTopicLabel(l, question.displayCategory),
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: PatientTokens.navy)),
                  Text(l.qnaAnonymous,
                      style: const TextStyle(
                          fontSize: 12, color: PatientTokens.textSub)),
                ])),
          ]),
          const SizedBox(height: 12),
          Text(question.questionText,
              style: const TextStyle(
                  fontSize: 15.5,
                  height: 1.4,
                  fontWeight: FontWeight.w700,
                  color: PatientTokens.navy)),
          const SizedBox(height: 12),
          if (question.isAnswered)
            _answer(context, l)
          else
            Align(
                alignment: Alignment.centerLeft,
                child: StatusChip(l.qnaAwaiting,
                    color: PatientTokens.tileAmberBg,
                    textColor: PatientTokens.amberText)),
        ]));
  }

  Widget _answer(BuildContext context, AppLocalizations l) {
    final byPeer = question.channel == QnaChannel.peer;
    final name = byPeer ? question.answeringPeer : question.doctorDisplayName;
    final role = byPeer ? l.peerTitle : question.answeringDoctorSpecialty;
    return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: PatientTokens.mintCard,
            borderRadius: BorderRadius.circular(12)),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l.qnaAnsweredBy,
              style:
                  const TextStyle(fontSize: 12, color: PatientTokens.textSub)),
          const SizedBox(height: 2),
          Row(children: [
            Expanded(
                // A withheld name shows the role instead.
                child: Text(name.isEmpty ? role : name,
                    style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: PatientTokens.navy))),
            if (question.answeringDoctorVerified)
              Icon(Icons.verified_outlined,
                  size: 18,
                  color: PatientTokens.primary,
                  semanticLabel: l.profileVerified)
          ]),
          if (name.isNotEmpty && role.isNotEmpty)
            Text(role,
                style: const TextStyle(
                    fontSize: 12.5, color: PatientTokens.textSub)),
          const SizedBox(height: 8),
          if (expanded)
            Text(question.answerText, style: _answerStyle)
          else
            LayoutBuilder(builder: (context, box) => _preview(context, l, box)),
        ]));
  }

  /// Four lines, and the way to the rest only when there is more.
  Widget _preview(
      BuildContext context, AppLocalizations l, BoxConstraints box) {
    final style = DefaultTextStyle.of(context).style.merge(_answerStyle);
    final painter = TextPainter(
        text: TextSpan(text: question.answerText, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 4)
      ..layout(maxWidth: box.maxWidth);
    final cut = painter.didExceedMaxLines;
    painter.dispose();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(question.answerText,
          maxLines: 4, overflow: TextOverflow.ellipsis, style: style),
      if (cut)
        Align(
            alignment: Alignment.centerRight,
            child: TextButton(
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => _FullAnswerPage(question))),
                child: Text(l.qnaReadFull))),
    ]);
  }
}

class _FullAnswerPage extends StatelessWidget {
  const _FullAnswerPage(this.question);
  final AnsweredQuestionDto question;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
        appBar: AppBar(
            title: Text(question.channel == QnaChannel.peer
                ? l.qnaPeerScreenTitle
                : l.qnaScreenTitle)),
        body: SafeArea(
            child: SingleChildScrollView(
                padding: const EdgeInsets.all(18),
                child: Appear(child: QuestionCard(question, expanded: true)))));
  }
}
