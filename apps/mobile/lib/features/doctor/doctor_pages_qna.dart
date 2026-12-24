// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Patient Q&A and the no-prescription reason dialog. Part of doctor_pages.dart.
part of 'doctor_pages.dart';

typedef QnaSuggestion = ({String label, String text, String keywords});

/// Offered to doctors and to Peer Navigators: PEP cannot wait for a doctor.
const _pepSuggestion = (
  label: 'PEP within 72 hours',
  text: 'If you think you were exposed to HIV in the last 72 hours, go to a '
      'clinic or hospital now and ask for PEP. It works best when started '
      'as soon as possible and is taken every day for 28 days. You will '
      'need an HIV test before and after. If you may be exposed often, ask '
      'about PrEP.',
  keywords: 'pep exposed exposure condom broke burst rape raped unprotected '
      'assault assaulted emergency hours',
);

/// Starting points for an answer (HIV and PrEP, product owner 2026-12-24).
/// The Doctor web page offers the same texts: change both together.
const _qnaSuggestions = <QnaSuggestion>[
  (
    label: 'How PrEP works',
    text: 'PrEP is medicine that people who do not have HIV take to prevent '
        'it. It works very well when taken as prescribed. Protection takes '
        'several days of daily tablets to build up, so use condoms until '
        'your clinic says you are covered. You need an HIV test before '
        'starting and regular tests, usually every 3 months, while using '
        'it. PrEP does not prevent other STIs or pregnancy, so condoms '
        'still help. A clinic can help you choose the option that suits '
        'you.',
    keywords: 'prep prevent prevention protect',
  ),
  (
    label: 'Daily PrEP safety',
    text: 'Daily oral PrEP is safe for most people. Some feel mild nausea, '
        'headache or tiredness in the first weeks, and this usually passes. '
        'A clinician checks your health, including your kidneys when needed, '
        'before and during use. Please talk to a provider before you stop or '
        'restart PrEP.',
    keywords: 'prep safe daily side effects every pill kidney',
  ),
  (
    label: 'HIV testing',
    text: 'A test is the only way to know your HIV status. If you may have '
        'been exposed in the last 72 hours, go to a clinic now and ask for '
        'PEP, which can prevent HIV. For an earlier exposure, test now and '
        'again after 3 months, because a very recent infection may not show '
        'yet. If you have ongoing risk, test every 3 months; otherwise test '
        'once a year. Testing is private, and support is available whatever '
        'the result.',
    keywords: 'test tested testing status results window',
  ),
  _pepSuggestion,
  (
    label: 'Undetectable (U=U)',
    text: 'A person with HIV who takes ART as prescribed and keeps an '
        'undetectable viral load does not pass HIV to their sexual partners. '
        'This is called U=U: undetectable equals untransmittable. Regular '
        'viral load tests show whether treatment is working. Please do not '
        'stop ART without talking to your clinic.',
    keywords: 'undetectable viral load art arv arvs partner transmit',
  ),
  (
    label: 'Missed a dose',
    text: 'If you miss a dose, take it as soon as you remember, unless it is '
        'almost time for the next one. Do not take a double dose. A daily '
        'alarm or the reminders in this app can help. If you often miss '
        'doses, or have missed several days, call or visit your clinic the '
        'same day, so that you can continue safely without a longer gap.',
    keywords: 'miss missed forgot forget dose late',
  ),
  (
    label: 'Condoms and STIs',
    text: 'Condoms used correctly every time lower the risk of HIV, many '
        'other STIs and pregnancy. Sores, unusual discharge or pain when '
        'passing urine need a check at a clinic, for you and your partner. '
        'Many STIs show no signs, so regular checks matter.',
    keywords: 'condom condoms sti stis std discharge sore sores pregnancy',
  ),
];

/// Starting points for a Peer Navigator, who shares support and points to a
/// doctor or a clinic for anything medical.
const _peerSuggestions = <QnaSuggestion>[
  (
    label: 'Ask a doctor',
    text: 'This is a question for a doctor. In the AfyaMkononi app, open HIV '
        'Support Chat and ask it there, or book a consultation. A doctor can '
        'give you advice that is right for you.',
    keywords: 'symptom symptoms pain sore rash fever sick bleeding pregnant '
        'pregnancy result results dose doses side effects prep art',
  ),
  (
    label: 'Talk to a peer',
    text: 'You are not alone in this. If you would like to talk it through '
        'privately, open Peer Navigator in the app and tap Start Chat to '
        'book a time with one of us.',
    keywords: 'alone lonely scared afraid nervous worried sad stress stigma '
        'shame tell told partner family friend friends',
  ),
  (
    label: 'Staying on track',
    text: 'Many people find it easier to remember with a reminder at the same '
        'time every day, or with help from someone they trust. If you often '
        'miss doses, please tell your clinic. They want to help, not to '
        'judge.',
    keywords: 'remember reminder forget forgot miss missed late pills school',
  ),
  _pepSuggestion,
];

/// Who answers. Doctors and Peer Navigators work on the same screen
/// ([QnaTriage]); only these words differ (product owner, 2026-12-24).
enum QnaRole {
  doctor(
      title: 'Open Health Q&A Triage',
      back: 'Back to Queue',
      badge: 'Physician Community Care',
      needs: 'Needs Doctor Advice',
      hint: 'Write general health information…',
      note:
          'Check and edit before publishing. Your name appears with the answer.',
      publish: 'Publish Verified Doctor Answer',
      unnamed: 'Doctor',
      suggestions: _qnaSuggestions),
  peer(
      title: 'Open Peer Q&A Triage',
      back: 'Back',
      badge: 'Peer Community Care',
      needs: 'Needs Peer Support',
      hint: 'Share what helps in daily life…',
      note:
          'For symptoms, medicine or test results, tell them to ask a doctor. Your name appears with the answer.',
      publish: 'Publish Peer Navigator Answer',
      // The server names only the signed-in peer's own answers.
      unnamed: 'Another Peer Navigator',
      suggestions: _peerSuggestions);

  const QnaRole(
      {required this.title,
      required this.back,
      required this.badge,
      required this.needs,
      required this.hint,
      required this.note,
      required this.publish,
      required this.unnamed,
      required this.suggestions});
  final String title, back, badge, needs, hint, note, publish;

  /// The author shown when the server gives no name.
  final String unnamed;
  final List<QnaSuggestion> suggestions;
}

/// The suggestions that share a whole word with [question] first, then the
/// others; both in the order of [all]. PEP leads whenever it fits: it only works
/// within 72 hours.
List<QnaSuggestion> _qnaSuggestionsFor(
    String question, List<QnaSuggestion> all) {
  final words = question.toLowerCase().split(RegExp(r'[^a-z0-9]+')).toSet();
  bool fits(QnaSuggestion s) => s.keywords.split(' ').any(words.contains);
  bool urgent(QnaSuggestion s) => s == _pepSuggestion && fits(s);
  return [
    ...all.where(urgent),
    ...all.where((s) => fits(s) && !urgent(s)),
    ...all.where((s) => !fits(s)),
  ];
}

/// Q&A deliberately does not reuse `.dir-header`/`DoctorPageHeader`: its back
/// button names the queue and the registration chip sits below the title.
class _QnaFlowTop extends StatelessWidget {
  const _QnaFlowTop(this.role, {this.license});
  final QnaRole role;
  final String? license;
  @override
  Widget build(BuildContext c) => Container(
      padding: const EdgeInsets.fromLTRB(6, 4, 18, 12),
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.glass.cardLine))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconButton(
            tooltip: role.back,
            onPressed: () => Navigator.maybePop(c),
            icon: const Icon(Icons.arrow_back, size: 22),
            color: c.care.navy),
        Expanded(
            child: Padding(
                // Puts the first line of the title level with the arrow.
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(role.title,
                          style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: c.care.text,
                              letterSpacing: -0.3)),
                      const SizedBox(height: 2),
                      Text('Answer anonymous community questions',
                          style:
                              TextStyle(fontSize: 12, color: c.care.textSub)),
                      if (license != null)
                        Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: StatusChip('KMPDC #$license',
                                color: c.care.primaryLight,
                                textColor: c.care.primaryDark))
                    ])))
      ]));
}

/// Both Queue entry points open Q&A as a normal page, so it sits on the
/// frosted page like every other Doctor screen.
Future<void> showDoctorQna(BuildContext context) {
  unawaited(context.read<DoctorCubit>().refreshQuestions());
  return Navigator.push<void>(
      context, MaterialPageRoute<void>(builder: (_) => const QnaPage()));
}

class _QnaHeroBanner extends StatelessWidget {
  const _QnaHeroBanner(this.role, this.waiting);
  final QnaRole role;

  /// Questions nobody has answered yet.
  final int waiting;
  @override
  Widget build(BuildContext c) => Container(
      margin: const EdgeInsets.fromLTRB(18, 12, 18, 4),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          // Deep greens behind white text: the same in both themes.
          gradient: const LinearGradient(
              colors: [Color(0xFF064E3B), Color(0xFF047857)]),
          borderRadius: BorderRadius.circular(24)),
      child: Stack(children: [
        // Centred on the count, so the number sits in the ring's opening.
        const Positioned(
            right: -62,
            top: 0,
            bottom: 0,
            width: 200,
            child: OverflowBox(
                minHeight: 200,
                maxHeight: 200,
                child: CustomPaint(
                    painter: KenyanRingPainter(Color(0x24FFFFFF))))),
        Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                            color: c.care.pick(const Color(0xFFA7F3D0),
                                CareDark.highlightLine),
                            borderRadius: BorderRadius.circular(6)),
                        child: Text(role.badge,
                            style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: c.care.pick(const Color(0xFF064E3B),
                                    CareDark.primaryText)))),
                    const SizedBox(height: 8),
                    const Text('Resolve Open Patient Inquiries',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                            height: 1.3)),
                    const SizedBox(height: 3),
                    const Text('Answers are shared with the community',
                        style:
                            TextStyle(fontSize: 12, color: Color(0xE6FFFFFF)))
                  ])),
              const SizedBox(width: 12),
              if (waiting > 0)
                MergeSemantics(
                    child: Column(children: [
                  RollingNumber(waiting,
                      style: const TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          height: 1.1)),
                  const Text('waiting',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white))
                ]))
              else
                Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                        color: c.care.surface.withValues(alpha: .18),
                        borderRadius: BorderRadius.circular(12)),
                    alignment: Alignment.center,
                    child: const Icon(Icons.question_answer_outlined,
                        color: Colors.white, size: 22))
            ]))
      ]));
}

class QnaPage extends StatelessWidget {
  const QnaPage({super.key});
  @override
  Widget build(BuildContext c) {
    final cubit = c.read<DoctorCubit>();
    final s = c.watch<DoctorCubit>().state;
    return KeepFresh(
        refresh: () => cubit.refreshQuestions(quiet: true),
        connectivity: cubit.connectivity,
        child: QnaTriage(
            role: QnaRole.doctor,
            license: s.profile?.license,
            questions: s.questions.cast<QnaDto>(),
            loading: s.loading,
            refreshing: s.refreshing,
            offline: s.offline,
            failed: s.error != null,
            lastUpdated: s.lastUpdatedAt,
            onRefresh: cubit.refreshQuestions,
            onAnswer: cubit.repo.answer));
  }
}

/// The open question screen: the list, its filters and the answer cards, the
/// same for every [QnaRole].
class QnaTriage extends StatefulWidget {
  const QnaTriage(
      {super.key,
      required this.role,
      required this.questions,
      required this.onRefresh,
      required this.onAnswer,
      this.license,
      this.loading = false,
      this.refreshing = false,
      this.offline = false,
      this.failed = false,
      this.lastUpdated});
  final QnaRole role;
  final List<QnaDto> questions;
  final Future<void> Function() onRefresh;
  final Future<void> Function(String id, String answer) onAnswer;
  final String? license;

  /// [failed]: the last load did not work; [questions] may be older.
  final bool loading, refreshing, offline, failed;
  final DateTime? lastUpdated;
  @override
  State<QnaTriage> createState() => _QnaTriageState();
}

class _QnaTriageState extends State<QnaTriage> {
  final _drafts = <String, String>{};
  static const _filters = ['OPEN', 'ANSWERED', 'ALL'];
  String filter = 'OPEN';
  @override
  Widget build(BuildContext c) {
    final s = widget;
    final allQuestions = s.questions;
    final questions = allQuestions
        .where((q) => filter == 'ALL' || q.status == filter)
        .toList();
    final unanswered = allQuestions.where((q) => q.status == 'OPEN').length;
    return Scaffold(
        // No AppBar here, so nothing else gives the custom flow-header a top
        // inset: without this it renders straight under the status bar.
        body: SafeArea(
            child: Column(children: [
      _QnaFlowTop(s.role, license: s.license),
      Expanded(
          child: s.loading && questions.isEmpty
              ? const Skeleton(
                  count: 3,
                  height: 180,
                  radius: 20,
                  padding: EdgeInsets.fromLTRB(18, 12, 18, 8))
              : s.failed && questions.isEmpty
                  ? ErrorPanel('Questions could not be loaded. Please retry.',
                      onRetry: s.onRefresh)
                  : RefreshIndicator(
                      onRefresh: s.onRefresh,
                      // The keys keep each part (and the answers being
                      // typed) in place when a notice appears above it.
                      child: ListView(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.only(bottom: 32),
                          children: [
                            CacheStatusBar(
                                offline: s.offline,
                                refreshing: s.refreshing,
                                lastUpdated: s.lastUpdated),
                            if (s.failed)
                              InlineError(
                                  'Questions could not be refreshed. Please retry.',
                                  onRetry: s.onRefresh),
                            Appear(
                                key: const ValueKey('qna-banner'),
                                child: _QnaHeroBanner(s.role, unanswered)),
                            Appear(
                                key: const ValueKey('qna-filters'),
                                index: 1,
                                child: _tabs(c)),
                            if (questions.isEmpty)
                              Appear(
                                  key: ValueKey('qna-empty-$filter'),
                                  index: 2,
                                  child: _QnaEmpty(filter == 'ANSWERED'
                                      ? 'No answered questions on this page'
                                      : 'No open questions'))
                            else ...[
                              Padding(
                                  key: const ValueKey('qna-count'),
                                  padding:
                                      const EdgeInsets.fromLTRB(18, 12, 18, 8),
                                  child: Text(
                                      '$unanswered unanswered · ${questions.length} shown',
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: c.care.textSub))),
                              Padding(
                                  key: const ValueKey('qna-question-container'),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 18),
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (final (i, q) in questions.indexed)
                                          Appear(
                                              key: ValueKey('qna-card-${q.id}'),
                                              index: i + 2,
                                              child: Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          bottom: 12),
                                                  child: q.status == 'OPEN'
                                                      ? _QnaOpenCard(
                                                          key: ValueKey(q.id),
                                                          role: s.role,
                                                          question: q,
                                                          drafts: _drafts,
                                                          onAnswer: s.onAnswer,
                                                          onRefresh:
                                                              s.onRefresh)
                                                      : _QnaAnsweredCard(
                                                          role: s.role,
                                                          question: q)))
                                      ]))
                            ]
                          ])))
    ])));
  }

  // Whole tab names even with very large text: three share one row.
  Widget _tabs(BuildContext c) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
      child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.25,
          child: SlidingTabs(
              labels: const ['Unanswered', 'Answered', 'All'],
              index: _filters.indexOf(filter),
              onChanged: (i) => setState(() => filter = _filters[i]),
              track: c.glass.capsule,
              trackLine: c.glass.capsuleLine,
              pill: c.care.primary,
              active: Colors.white,
              inactive: c.care.fieldText)));
}

class _QnaEmpty extends StatelessWidget {
  const _QnaEmpty(this.text);
  final String text;
  @override
  Widget build(BuildContext c) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 48, 18, 0),
      child: Column(children: [
        GlassIconTile(Icons.inbox_outlined, color: c.care.primaryInk),
        const SizedBox(height: 14),
        Text(text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: c.care.slate)),
      ]));
}

class _QnaOpenCard extends StatefulWidget {
  const _QnaOpenCard(
      {super.key,
      required this.role,
      required this.question,
      required this.drafts,
      required this.onAnswer,
      required this.onRefresh});
  final QnaRole role;
  final QnaDto question;
  final Future<void> Function(String id, String answer) onAnswer;
  final Future<void> Function() onRefresh;

  /// Unpublished text by question, so changing tabs does not lose it.
  final Map<String, String> drafts;
  @override
  State<_QnaOpenCard> createState() => _QnaOpenCardState();
}

class _QnaAnsweredCard extends StatelessWidget {
  const _QnaAnsweredCard({required this.role, required this.question});
  final QnaRole role;
  final QnaDto question;
  @override
  Widget build(BuildContext context) => GlassCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        StatusChip('Answered',
            color: context.care.primaryLight,
            textColor: context.care.primaryDark),
        const SizedBox(height: 10),
        Text(question.question,
            style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                height: 1.4,
                color: context.care.navy)),
        const SizedBox(height: 8),
        Text(question.answer ?? 'Answer unavailable.',
            style: TextStyle(
                fontSize: 14, height: 1.5, color: context.care.slate)),
        const SizedBox(height: 10),
        Text(
            '${question.answeringDoctor ?? role.unnamed} · ${_mediumDateTime(question.answeredAt)}',
            style: TextStyle(fontSize: 12, color: context.care.textSub)),
      ]));
}

class _QnaOpenCardState extends State<_QnaOpenCard> {
  static const _maxLength = 2000;
  late final TextEditingController controller = TextEditingController(
      text: widget.drafts[widget.question.id])
    ..addListener(() => widget.drafts[widget.question.id] = controller.text);
  late final suggestions =
      _qnaSuggestionsFor(widget.question.question, widget.role.suggestions);

  /// [answerPublished] also when somebody else answered first; [ownAnswer]
  /// only when this person's answer was accepted.
  bool publishing = false, answerPublished = false, ownAnswer = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> publish() async {
    final text = controller.text.trim();
    if (text.isEmpty) {
      showMessage(context, 'Write an answer before publishing.');
      return;
    }
    // This card can be gone by the time the server replies.
    final card = widget;
    final messenger = ScaffoldMessenger.of(context);
    final send = await confirmByHold(context,
        title: 'Publish this answer?',
        message:
            'Everyone in the community can read it, with your name. It cannot be changed afterwards.',
        holdLabel: 'Hold to publish',
        icon: Icons.send,
        cancelLabel: 'Keep editing');
    if (!send || !mounted || publishing) return;
    setState(() => publishing = true);
    try {
      await card.onAnswer(card.question.id, text);
      card.drafts.remove(card.question.id);
      if (mounted) setState(() => answerPublished = ownAnswer = true);
      await card.onRefresh();
      if (messenger.mounted) {
        messenger
            .showSnackBar(const SnackBar(content: Text('Answer published.')));
      }
    } catch (e) {
      if (e is ApiException && e.isConflict) {
        if (mounted) setState(() => answerPublished = true);
        await card.onRefresh();
      }
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(
            content: Text(e is ApiException && e.isConflict
                ? 'This question has already been answered.'
                : 'Your answer could not be published. Please retry.')));
      }
    } finally {
      if (mounted) setState(() => publishing = false);
    }
  }

  /// Puts a suggestion in the field. The writer's own words are never
  /// replaced: the suggestion then goes under them, and only when all of it
  /// fits, because half a sentence of advice could mislead.
  void suggest(String text) {
    final typed = controller.text.trimRight();
    if (typed.contains(text)) return;
    final replace = typed.isEmpty || suggestions.any((s) => s.text == typed);
    final next = replace ? text : '$typed\n\n$text';
    if (next.length > _maxLength) {
      showMessage(context,
          'This suggestion does not fit. An answer can have up to $_maxLength characters.');
      return;
    }
    controller.value = TextEditingValue(
        text: next, selection: TextSelection.collapsed(offset: next.length));
  }

  @override
  Widget build(BuildContext c) {
    final q = widget.question;
    final questionText = Text(q.question,
        style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            height: 1.4,
            color: c.care.navy));
    if (answerPublished) {
      return GlassCard(
          radius: 20,
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            questionText,
            const SizedBox(height: 12),
            Row(children: [
              if (ownAnswer) ...[
                SuccessTick(color: c.care.primaryInk, size: 28),
                const SizedBox(width: 10)
              ],
              Expanded(
                  child: Text(ownAnswer
                      ? 'Your answer is published.'
                      : 'This question has already been answered.'))
            ]),
            TextButton(
                onPressed: widget.onRefresh,
                child: const Text('Refresh answer')),
          ]));
    }
    final amber = c.care.pick(const Color(0xFF92400E), CareDark.onWarning);
    return GlassCard(
        radius: 20,
        padding: EdgeInsets.zero,
        child: Stack(children: [
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // The age moves to its own line when a long
                              // category leaves no room beside it.
                              Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 10,
                                  runSpacing: 8,
                                  children: [
                                    StatusChip(q.category ?? 'General',
                                        color: c.care.infoLight,
                                        textColor: c.care.info),
                                    Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Container(
                                              width: 7,
                                              height: 7,
                                              decoration: BoxDecoration(
                                                  color: c.care.warning,
                                                  shape: BoxShape.circle)),
                                          const SizedBox(width: 6),
                                          Flexible(
                                              child: Text(
                                                  '${widget.role.needs} • ${_relativeAge(q.createdAt)}',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                      fontSize: 11.5,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: amber)))
                                        ])
                                  ]),
                              const SizedBox(height: 10),
                              questionText,
                              const SizedBox(height: 14),
                              Text('SUGGESTED ANSWERS',
                                  style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: .5,
                                      color: c.care.textSub)),
                              const SizedBox(height: 8),
                            ])),
                    // Runs to both edges of the card, to show it scrolls.
                    ValueListenableBuilder<TextEditingValue>(
                        valueListenable: controller,
                        builder: (_, value, __) => SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(children: [
                              for (final (i, s) in suggestions.indexed) ...[
                                if (i > 0) const SizedBox(width: 8),
                                _QnaSuggestionChip(s.label,
                                    selected: value.text.contains(s.text),
                                    onTap: () => suggest(s.text))
                              ]
                            ]))),
                    Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextField(
                                  controller: controller,
                                  minLines: 3,
                                  maxLines: 12,
                                  maxLength: _maxLength,
                                  style: const TextStyle(
                                      fontSize: 14, height: 1.45),
                                  // Only once the limit is near.
                                  buildCounter: (context,
                                          {required currentLength,
                                          required isFocused,
                                          required maxLength}) =>
                                      currentLength > 1800
                                          ? Text('$currentLength/$maxLength',
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  color: context.care.textSub))
                                          : null,
                                  decoration: InputDecoration(
                                      hintText: widget.role.hint,
                                      isDense: true)),
                              const SizedBox(height: 8),
                              Text(widget.role.note,
                                  style: TextStyle(
                                      fontSize: 12,
                                      height: 1.35,
                                      color: c.care.textSub)),
                              const SizedBox(height: 12),
                              FilledButton(
                                  key: ValueKey('qna-publish-${q.id}'),
                                  style: FilledButton.styleFrom(
                                      minimumSize: const Size(0, 50),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 14, vertical: 10)),
                                  onPressed: publishing ? null : publish,
                                  child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        publishing
                                            ? const SizedBox(
                                                width: 14,
                                                height: 14,
                                                child:
                                                    CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        color: Colors.white))
                                            : const Icon(Icons.send, size: 16),
                                        const SizedBox(width: 8),
                                        Flexible(
                                            child: Text(widget.role.publish,
                                                textAlign: TextAlign.center,
                                                style: const TextStyle(
                                                    fontSize: 15)))
                                      ]))
                            ]))
                  ])),
          // Still waiting for an answer.
          Positioned(
              left: 0,
              top: 20,
              bottom: 20,
              width: 3,
              child: DecoratedBox(
                  decoration: BoxDecoration(
                      color: c.care.warning,
                      borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(3)))))
        ]));
  }
}

class _QnaSuggestionChip extends StatelessWidget {
  const _QnaSuggestionChip(this.label,
      {required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext c) {
    final g = c.glass;
    final color = selected ? g.selectedText : c.care.slate;
    return Semantics(
        button: true,
        selected: selected,
        child: Pressable(
            child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                    onTap: onTap,
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                        constraints: const BoxConstraints(minHeight: 36),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                            color: selected ? g.selected : g.capsule,
                            border: Border.all(
                                color:
                                    selected ? g.selectedLine : g.capsuleLine),
                            borderRadius: BorderRadius.circular(18)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.auto_awesome_outlined,
                              size: 15, color: color),
                          const SizedBox(width: 6),
                          Text(label,
                              style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: color))
                        ]))))));
  }
}

/// The no-prescription reason choices (product-owner rule, 2026-11-13).
const noRxFollowUpReason = 'Follow-up — no prescription needed';
const _noRxOtherReason = 'Other reason';

/// Asks why no prescription is needed: a dropdown of "Follow-up" or "Other
/// reason"; "Other reason" must be explained in the text box. Returns the
/// reason to record, or null when cancelled.
Future<String?> askNoRxReason(BuildContext context) => showDialog<String>(
    context: context, builder: (_) => const _NoRxReasonDialog());

class _NoRxReasonDialog extends StatefulWidget {
  const _NoRxReasonDialog();
  @override
  State<_NoRxReasonDialog> createState() => _NoRxReasonDialogState();
}

class _NoRxReasonDialogState extends State<_NoRxReasonDialog> {
  String? choice;
  final other = TextEditingController();
  bool showError = false;

  @override
  void dispose() {
    other.dispose();
    super.dispose();
  }

  void submit() {
    if (choice == null) {
      setState(() => showError = true);
      return;
    }
    if (choice == noRxFollowUpReason) {
      Navigator.pop(context, noRxFollowUpReason);
      return;
    }
    final text = other.text.trim();
    if (text.isEmpty) {
      setState(() => showError = true);
      return;
    }
    Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) {
    final isOther = choice == _noRxOtherReason;
    return AlertDialog(
        title: const Text('Reason for no prescription'),
        content: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              DropdownButtonFormField<String>(
                  initialValue: choice,
                  isExpanded: true,
                  hint: const Text('Select a reason'),
                  decoration: InputDecoration(
                      isDense: true,
                      errorText: showError && choice == null
                          ? 'Select a reason.'
                          : null),
                  items: const [
                    DropdownMenuItem(
                        value: noRxFollowUpReason,
                        child: Text(noRxFollowUpReason)),
                    DropdownMenuItem(
                        value: _noRxOtherReason, child: Text(_noRxOtherReason)),
                  ],
                  onChanged: (v) => setState(() {
                        choice = v;
                        showError = false;
                      })),
              if (isOther) ...[
                const SizedBox(height: 12),
                TextField(
                    controller: other,
                    autofocus: true,
                    maxLines: 3,
                    maxLength: 1000,
                    onChanged: (_) {
                      if (showError) setState(() => showError = false);
                    },
                    decoration: InputDecoration(
                        hintText: 'Explain why no prescription is needed',
                        errorText: showError && other.text.trim().isEmpty
                            ? 'Please explain the reason.'
                            : null)),
              ]
            ])),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          // The decision is final, so the button is held.
          HoldToConfirm(label: 'Hold to record', onConfirmed: submit),
        ]);
  }
}
