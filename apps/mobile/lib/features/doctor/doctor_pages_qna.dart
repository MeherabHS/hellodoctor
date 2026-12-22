// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Patient Q&A and the no-prescription reason dialog. Part of doctor_pages.dart.
part of 'doctor_pages.dart';

/// Q&A deliberately does not reuse `.dir-header`/`DoctorPageHeader` — the
/// prototype gives it its own `.flow-top`/`.flow-back-btn` structure
/// (docs/design/prototype/index.html line ~7533), which this ports directly rather than
/// forcing component reuse.
class _QnaFlowTop extends StatelessWidget {
  const _QnaFlowTop({this.license});
  final String? license;
  @override
  Widget build(BuildContext c) => Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
          color: c.care.surface,
          border: Border(bottom: BorderSide(color: c.care.border))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconButton(
            tooltip: 'Back to Queue',
            onPressed: () => Navigator.maybePop(c),
            icon: const Icon(Icons.arrow_back, size: 18)),
        const SizedBox(width: 6),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Open Health Q&A Triage',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          Text('Answer anonymous community questions',
              style: TextStyle(fontSize: 10.5, color: c.care.textSub)),
          if (license != null)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child: StatusChip('KMPDC #$license',
                    color: c.care.primaryLight, textColor: c.care.primaryDark))
        ]))
      ]));
}

/// Both Queue entry points use a bounded, keyboard-aware full-height route.
Future<void> showDoctorQna(BuildContext context) {
  unawaited(context.read<DoctorCubit>().refreshQuestions());
  return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const QnaPage());
}

class _QnaHeroBanner extends StatelessWidget {
  const _QnaHeroBanner();
  @override
  Widget build(BuildContext c) => Container(
      margin: const EdgeInsets.fromLTRB(18, 12, 18, 4),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          // Deep greens behind white text: the same in both themes.
          gradient: const LinearGradient(
              colors: [Color(0xFF064E3B), Color(0xFF047857)]),
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [
            BoxShadow(
                color: Color(0x33047857), blurRadius: 14, offset: Offset(0, 4))
          ]),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                  color: c.care
                      .pick(const Color(0xFFA7F3D0), CareDark.highlightLine),
                  borderRadius: BorderRadius.circular(6)),
              child: Text('Physician Community Care',
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: c.care.pick(
                          const Color(0xFF064E3B), CareDark.primaryText)))),
          const SizedBox(height: 7),
          const Text('Resolve Open Patient Inquiries',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                  height: 1.3)),
          const SizedBox(height: 2),
          const Text('Answers are shared with the community',
              style: TextStyle(fontSize: 11, color: Colors.white70))
        ])),
        Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
                color: c.care.surface.withValues(alpha: .18),
                borderRadius: BorderRadius.circular(12)),
            alignment: Alignment.center,
            child: const Icon(Icons.question_answer_outlined,
                color: Colors.white, size: 22))
      ]));
}

class QnaPage extends StatefulWidget {
  const QnaPage({super.key});
  @override
  State<QnaPage> createState() => _QnaPageState();
}

class _QnaPageState extends State<QnaPage> {
  String filter = 'OPEN';
  @override
  Widget build(BuildContext c) {
    final s = c.watch<DoctorCubit>().state;
    final allQuestions = s.questions.cast<QnaDto>();
    final questions = allQuestions
        .where((q) => filter == 'ALL' || q.status == filter)
        .toList();
    final unanswered = allQuestions.where((q) => q.status == 'OPEN').length;
    return Scaffold(
        backgroundColor: c.care.bg,
        // QnaPage is presented as a full-bleed modal sheet (showModalBottomSheet),
        // not a normal pushed route, so nothing else gives its custom
        // flow-header a top inset — without this it renders straight under
        // the status bar.
        body: SafeArea(
            child: Column(children: [
          _QnaFlowTop(license: s.profile?.license),
          Expanded(
              child: s.loading && questions.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : s.error != null && questions.isEmpty
                      ? ErrorPanel(
                          'Questions could not be loaded. Please retry.',
                          onRetry: c.read<DoctorCubit>().refreshQuestions)
                      : RefreshIndicator(
                          onRefresh: c.read<DoctorCubit>().refreshQuestions,
                          child: ListView(
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.only(bottom: 32),
                              children: [
                                CacheStatusBar(
                                    offline: s.offline,
                                    refreshing: s.refreshing,
                                    lastUpdated: s.lastUpdatedAt),
                                if (s.error != null)
                                  InlineError(
                                      'Questions could not be refreshed. Please retry.',
                                      onRetry: c
                                          .read<DoctorCubit>()
                                          .refreshQuestions),
                                const _QnaHeroBanner(),
                                SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    padding: const EdgeInsets.fromLTRB(
                                        18, 12, 18, 0),
                                    child: Row(children: [
                                      for (final choice in const [
                                        ('Unanswered', 'OPEN'),
                                        ('Answered', 'ANSWERED'),
                                        ('All', 'ALL')
                                      ])
                                        _QueueFilter(
                                            choice.$1,
                                            choice.$2,
                                            filter,
                                            (value) =>
                                                setState(() => filter = value)),
                                    ])),
                                Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        18, 10, 18, 4),
                                    child: Text(
                                        questions.isEmpty
                                            ? (filter == 'ANSWERED'
                                                ? 'No answered questions on this page'
                                                : 'No open questions')
                                            : '$unanswered unanswered · ${questions.length} shown',
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: c.care.textSub))),
                                if (questions.isNotEmpty)
                                  Padding(
                                      key: const ValueKey(
                                          'qna-question-container'),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 18),
                                      child: Column(
                                          children: questions
                                              .map((q) => q.status == 'OPEN'
                                                  ? _QnaOpenCard(
                                                      key: ValueKey(q.id),
                                                      question: q)
                                                  : _QnaAnsweredCard(
                                                      question: q))
                                              .toList()))
                              ])))
        ])));
  }
}

class _QnaOpenCard extends StatefulWidget {
  const _QnaOpenCard({super.key, required this.question});
  final QnaDto question;
  @override
  State<_QnaOpenCard> createState() => _QnaOpenCardState();
}

class _QnaAnsweredCard extends StatelessWidget {
  const _QnaAnsweredCard({required this.question});
  final QnaDto question;
  @override
  Widget build(BuildContext context) => Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: context.care.surface,
          border: Border.all(color: context.care.border),
          borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        StatusChip('Answered',
            color: context.care.primaryLight,
            textColor: context.care.primaryDark),
        const SizedBox(height: 8),
        Text(question.question,
            style: const TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, height: 1.35)),
        const SizedBox(height: 10),
        Text(question.answer ?? 'Answer unavailable.',
            style: const TextStyle(fontSize: 12, height: 1.45)),
        const SizedBox(height: 8),
        Text(
            '${question.answeringDoctor ?? 'Doctor'} · ${_mediumDateTime(question.answeredAt)}',
            style: TextStyle(fontSize: 10, color: context.care.textSub)),
      ]));
}

class _QnaOpenCardState extends State<_QnaOpenCard> {
  final controller = TextEditingController();
  bool publishing = false, answerPublished = false;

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
    final cubit = context.read<DoctorCubit>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => publishing = true);
    try {
      await cubit.repo.answer(widget.question.id, text);
      if (mounted) setState(() => answerPublished = true);
      await cubit.refreshQuestions();
      if (messenger.mounted) {
        messenger
            .showSnackBar(const SnackBar(content: Text('Answer published.')));
      }
    } catch (e) {
      if (e is ApiException && e.status == 409) {
        if (mounted) setState(() => answerPublished = true);
        await cubit.refreshQuestions();
      }
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(
            content: Text(e is ApiException && e.status == 409
                ? 'This question has already been answered.'
                : 'Your answer could not be published. Please retry.')));
      }
    } finally {
      if (mounted) setState(() => publishing = false);
    }
  }

  Widget _preset(String label, String text) => Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
          onTap: () => setState(() => controller.text = text),
          borderRadius: BorderRadius.circular(14),
          child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                  color: context.care.surfaceSubtle,
                  border: Border.all(color: context.care.border),
                  borderRadius: BorderRadius.circular(14)),
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 10, fontWeight: FontWeight.w700)))));

  @override
  Widget build(BuildContext c) {
    final q = widget.question;
    if (answerPublished) {
      return DoctorCard(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(q.question),
        const SizedBox(height: 8),
        const Text('This question has already been answered.'),
        TextButton(
            onPressed: c.read<DoctorCubit>().refreshQuestions,
            child: const Text('Refresh answer')),
      ]));
    }
    return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: c.care.surface,
            border: Border.all(color: const Color(0xFFF59E0B), width: 1.5),
            borderRadius: BorderRadius.circular(16)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Flexible(
                child: StatusChip(q.category ?? 'General',
                    color: c.care.infoLight, textColor: c.care.info)),
            const SizedBox(width: 6),
            Flexible(
                child: Text(
                    'Needs Doctor Advice • ${_relativeAge(q.createdAt)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFD97706))))
          ]),
          const SizedBox(height: 6),
          Text(q.question,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w700, height: 1.35)),
          const SizedBox(height: 10),
          Text('QUICK PRESETS',
              style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: c.care.muted)),
          const SizedBox(height: 4),
          SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                _preset('Hydration & ORS',
                    'Oral hydration with ORS + Paracetamol 500mg (max 4/day). Avoid antibiotics without blood test.'),
                _preset('Fasting Lab',
                    'Fasting blood glucose & HbA1c test recommended at a verified lab. Cut refined sugars.'),
                _preset('Pediatric Care',
                    'Keep room humidified and provide warm fluids. If symptoms worsen, please visit hospital.')
              ])),
          const SizedBox(height: 10),
          TextField(
              controller: controller,
              maxLines: 3,
              maxLength: 2000,
              style: const TextStyle(fontSize: 11.5),
              decoration: const InputDecoration(
                  hintText: 'Write general health information…',
                  isDense: true,
                  counterText: '')),
          const SizedBox(height: 10),
          SizedBox(
              width: double.infinity,
              child: FilledButton(
                  key: ValueKey('qna-publish-${q.id}'),
                  onPressed: publishing ? null : publish,
                  child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(children: [
                        publishing
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white))
                            : const Icon(Icons.send, size: 15),
                        const SizedBox(width: 8),
                        const Expanded(
                            child: Text('Publish Verified Doctor Answer',
                                textAlign: TextAlign.center))
                      ]))))
        ]));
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
          FilledButton(onPressed: submit, child: const Text('Continue')),
        ]);
  }
}
