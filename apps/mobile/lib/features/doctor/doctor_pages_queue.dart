// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Queue, consultation and encounter history, appointment cards. Part of doctor_pages.dart.
part of 'doctor_pages.dart';

class QueuePage extends StatefulWidget {
  const QueuePage({super.key});
  @override
  State<QueuePage> createState() => _QueuePageState();
}

class _QueuePageState extends State<QueuePage> {
  String query = '';

  List<AppointmentDto> visible(List<dynamic> source) {
    final items = source.whereType<AppointmentDto>().where((a) {
      final haystack =
          '${a.patientName ?? ''} ${a.complaint ?? ''}'.toLowerCase();
      final matchesQuery =
          query.trim().isEmpty || haystack.contains(query.toLowerCase());
      final matchesFilter = a.isQueueActionable;
      return matchesQuery && matchesFilter;
    }).toList();
    return items;
  }

  @override
  Widget build(BuildContext c) {
    final cubit = c.read<DoctorCubit>();
    final s = c.watch<DoctorCubit>().state;
    final appointments = visible(s.queue);
    final body = <Widget>[
      CacheStatusBar(
          offline: s.offline,
          refreshing: s.refreshing,
          lastUpdated: s.lastUpdatedAt),
      // Always takes this place: an error coming or going would otherwise
      // rebuild everything below it, the typed search included.
      s.error != null && s.queue.isNotEmpty
          ? InlineError(s.error!, onRetry: cubit.loadAll)
          : const SizedBox.shrink(),
      _DoctorProfileBar(
          profile: s.profile,
          duty: s.duty,
          updating: s.dutyUpdating,
          onDutyChanged: (_) => cubit.toggleDuty(),
          actions: [
            IconButton(
                tooltip: 'Write an article',
                icon: const Icon(Icons.edit_note_outlined),
                onPressed: () => openDoctorArticleEditor(c, cubit.repo.api)),
            ..._notificationBellActions(c)
          ]),
      Appear(
          child: _QnaBanner(
              unansweredCount: s.questions
                  .whereType<QnaDto>()
                  .where((q) => q.status == 'OPEN')
                  .length,
              onTap: () => showDoctorQna(c))),
      Appear(
          index: 1,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
              child: Row(children: [
                const Expanded(
                    child: Text("Current and remaining today",
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w800))),
                InkWell(
                    onTap: cubit.loadAll,
                    child: Text('↻ Refresh',
                        style: TextStyle(
                            color: c.care.primaryDark,
                            fontSize: 11,
                            fontWeight: FontWeight.w700)))
              ]))),
      Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
          child: TextField(
              onChanged: (v) => setState(() => query = v),
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                  hintText: 'Search waiting patients, symptoms, vitals…',
                  hintStyle: TextStyle(fontSize: 13),
                  prefixIcon: Icon(Icons.search, size: 18),
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 10)))),
      Appear(
          index: 2,
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              child: Row(children: [
                Expanded(
                    child: OutlinedButton.icon(
                        icon: const Icon(Icons.history),
                        label: const Text('Consultation History'),
                        onPressed: () => Navigator.push(
                            c,
                            MaterialPageRoute(
                                builder: (_) =>
                                    const ConsultationHistoryPage())))),
              ])))
    ];
    if (s.error != null && s.queue.isEmpty) {
      body.add(ErrorPanel(s.error!, onRetry: cubit.loadAll));
    } else if (s.queue.isEmpty) {
      body.add(const Appear(
          index: 3,
          child: Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: Text('No scheduled consultations')))));
    } else {
      body.addAll([
        for (final (i, a) in appointments.indexed)
          Appear(index: 3 + i, child: AppointmentCard(a))
      ]);
    }
    return Scaffold(
        appBar: AppBar(toolbarHeight: 0, elevation: 0),
        body: s.loading && s.queue.isEmpty
            ? const Skeleton()
            : RefreshIndicator(
                onRefresh: cubit.loadAll, child: ListView(children: body)));
  }
}

class ConsultationHistoryPage extends StatefulWidget {
  const ConsultationHistoryPage({super.key});
  @override
  State<ConsultationHistoryPage> createState() => _ConsultationHistoryState();
}

class _ConsultationHistoryState extends State<ConsultationHistoryPage> {
  final items = <AppointmentDto>[];
  bool loading = false, hasMore = true;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool reset = false}) async {
    if (loading) return;
    setState(() => loading = true);
    try {
      final rows = await context
          .read<DoctorCubit>()
          .repo
          .consultationHistory(offset: reset ? 0 : items.length);
      if (mounted) {
        setState(() {
          if (reset) items.clear();
          items.addAll(rows);
          hasMore = rows.length == 100;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => error =
            e is ApiException ? e.userMessage : 'Unable to load history.');
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Consultation History')),
      body: SafeArea(
          child: RefreshIndicator(
              onRefresh: () => load(reset: true),
              child: ListView(padding: const EdgeInsets.all(18), children: [
                Text(
                    'Your past encounters. Closed chat consultations remain available as read-only history.',
                    style: TextStyle(height: 1.4, color: context.care.slate)),
                const SizedBox(height: 14),
                // Always takes this place, so the rows below keep theirs and
                // do not appear again.
                error != null
                    ? ErrorPanel(error!, onRetry: () => load())
                    : const SizedBox.shrink(),
                for (final (i, a) in items.indexed)
                  Appear(
                      index: i,
                      child: _EncounterHistoryRow(
                          icon: Icons.assignment_outlined,
                          title: a.patientName ?? 'Patient',
                          subtitle:
                              '${a.isChat ? 'Chat' : 'Video'} consultation · ${_mediumDateTime(a.start?.toIso8601String())} · ${a.status.replaceAll('_', ' ').toLowerCase()}',
                          onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) =>
                                      EncounterHistoryPage(appointment: a))))),
                if (loading)
                  items.isEmpty
                      ? const Skeleton(padding: EdgeInsets.zero)
                      : const Center(child: CircularProgressIndicator()),
                if (!loading && items.isEmpty && error == null)
                  const Appear(
                      child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('No consultation history yet.'))),
                if (hasMore && !loading && items.isNotEmpty)
                  TextButton(
                      onPressed: () => load(),
                      child: const Text('Load more history'))
              ]))));
}

/// One past consultation or episode as a tappable glass row.
class _EncounterHistoryRow extends StatelessWidget {
  const _EncounterHistoryRow(
      {required this.icon,
      required this.title,
      required this.subtitle,
      required this.onTap});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
          container: true,
          button: true,
          child: GlassCard(
              radius: DoctorTokens.radius,
              padding: const EdgeInsets.all(12),
              onTap: onTap,
              child: Row(children: [
                GlassIconTile(icon, color: context.care.primaryInk),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(title,
                          style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: context.care.navy)),
                      const SizedBox(height: 2),
                      Text(subtitle,
                          style: TextStyle(
                              fontSize: 13,
                              height: 1.35,
                              color: context.care.slate)),
                    ])),
                const SizedBox(width: 6),
                Icon(Icons.chevron_right, color: context.care.textSub),
              ]))));
}

/// What the patient reported, or their intake note, on its own glass card.
class _EncounterHistoryNote extends StatelessWidget {
  const _EncounterHistoryNote(this.title, this.text);
  final String title, text;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: DoctorCard(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title,
            style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: context.care.navy)),
        const SizedBox(height: 4),
        Text(text, style: TextStyle(height: 1.4, color: context.care.slate)),
      ])));
}

/// The server accepts a doctor's prescription pages until 24 hours after a
/// consultation ends (`doctor_history_context_allowed`). The button is
/// offered only inside that window; the server still decides.
bool rxWindowOpen(AppointmentDto a, [DateTime? now]) {
  if (a.status != 'COMPLETED' || a.rxDecided) return false;
  final rx = a.rx;
  if (rx != null) {
    // The server's decision and deadline, against the server's clock.
    final closes = rx.closesAt;
    return rx.allowed &&
        (closes == null || (now ?? ServerClock.now()).toUtc().isBefore(closes));
  }
  final ended = DateTime.tryParse(a.completedAt ?? '') ?? a.end;
  if (ended == null) return false;
  return (now ?? ServerClock.now())
      .toUtc()
      .isBefore(ended.toUtc().add(const Duration(hours: 24)));
}

/// "Gap Audit Tester · Video · Nov 13 · 11:27 AM": tells apart several
/// consultations with the same patient.
String rxConsultationLabel(AppointmentDto a) =>
    '${a.patientName ?? 'Patient'} · ${a.isChat ? 'Chat' : 'Video'} · ${_mediumDateTime(a.start?.toIso8601String())}';

class EncounterHistoryPage extends StatefulWidget {
  const EncounterHistoryPage(
      {super.key, required this.appointment, this.previous});
  final AppointmentDto appointment;

  /// The doctor's other consultations with this patient, when the caller
  /// already has them; otherwise they are loaded from the history list.
  final List<AppointmentDto>? previous;
  @override
  State<EncounterHistoryPage> createState() => _EncounterHistoryState();
}

class _EncounterHistoryState extends State<EncounterHistoryPage> {
  late final Future<Json> details;
  late final Future<List<AppointmentDto>> others;
  @override
  void initState() {
    super.initState();
    final repo = context.read<DoctorCubit>().repo;
    details = repo.summary(widget.appointment.id);
    final a = widget.appointment;
    others = widget.previous != null
        ? Future.value(widget.previous)
        : a.patientId == null
            ? Future.value(const <AppointmentDto>[])
            : repo.consultationHistory().then((rows) => rows
                .where((x) => x.patientId == a.patientId && x.id != a.id)
                .toList());
  }

  /// Consultations with this patient that started before this one,
  /// newest first.
  List<AppointmentDto> _earlier(List<AppointmentDto> all) {
    final start = widget.appointment.start;
    final list = all
        .where((x) =>
            x.id != widget.appointment.id &&
            (start == null || x.start == null || x.start!.isBefore(start)))
        .toList()
      ..sort(
          (a, b) => (b.start ?? DateTime(0)).compareTo(a.start ?? DateTime(0)));
    return list;
  }

  Widget _previousSection() => FutureBuilder<List<AppointmentDto>>(
      future: others,
      builder: (context, snap) {
        final children = <Widget>[
          Padding(
              padding: const EdgeInsets.only(top: 20, bottom: 8),
              child: Text('Previous consultations with this patient',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: context.care.navy))),
        ];
        if (snap.connectionState != ConnectionState.done) {
          children.add(const Skeleton(
              count: 1, height: 68, radius: 16, padding: EdgeInsets.zero));
        } else if (snap.hasError) {
          children.add(const Text('Unable to load previous consultations.'));
        } else {
          final earlier = _earlier(snap.data ?? const []);
          if (earlier.isEmpty) {
            children.add(Text('No previous consultations.',
                style: TextStyle(color: context.care.slate)));
          }
          for (final (i, p) in earlier.indexed) {
            children.add(Appear(
                index: i,
                child: _EncounterHistoryRow(
                    icon: p.isChat
                        ? Icons.chat_bubble_outline
                        : Icons.videocam_outlined,
                    title:
                        '${p.isChat ? 'Chat' : 'Video'} consultation · ${_mediumDateTime(p.start?.toIso8601String())}',
                    subtitle: [
                      p.status.replaceAll('_', ' ').toLowerCase(),
                      if (p.number != null) p.number!
                    ].join(' · '),
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => EncounterHistoryPage(
                                    appointment: p,
                                    previous: [
                                      ...snap.data!.where((x) => x.id != p.id),
                                      widget.appointment
                                    ]))))));
          }
        }
        return Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: children);
      });

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Consultation history')),
      body: SafeArea(
          child: FutureBuilder<Json>(
              future: details,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  // What the list already knew is there at once.
                  return ListView(padding: const EdgeInsets.all(18), children: [
                    Appear(child: _encounterCard(context)),
                    const Skeleton(padding: EdgeInsets.only(top: 14)),
                  ]);
                }
                if (snapshot.hasError) {
                  return const Center(
                      child: Text(
                          'Unable to retrieve this encounter. Reopen to retry.'));
                }
                final data = snapshot.data!;
                final documents = findDocumentIds({
                  'documents': data['documents'],
                  'prescriptions': data['prescriptions']
                });
                return ListView(padding: const EdgeInsets.all(18), children: [
                  Appear(child: _encounterCard(context)),
                  if (data['chief_complaint'] != null)
                    Appear(
                        index: 1,
                        child: _EncounterHistoryNote(
                            'Reason for Visit', '${data['chief_complaint']}')),
                  if (data['clinical_notes'] != null)
                    Appear(
                        index: 2,
                        child: _EncounterHistoryNote('Patient’s intake note',
                            '${data['clinical_notes']}')),
                  const SizedBox(height: 16),
                  Appear(
                      index: 3,
                      child: OutlinedButton.icon(
                          icon: const Icon(Icons.forum_outlined),
                          label: const Text('View chat transcript'),
                          onPressed: () async {
                            try {
                              final chat = await context
                                  .read<DoctorCubit>()
                                  .repo
                                  .conversationForAppointment(
                                      widget.appointment);
                              if (context.mounted) {
                                Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                        builder: (_) =>
                                            ChatThreadPage(chat: chat)));
                              }
                            } catch (e) {
                              if (context.mounted) showError(context, e);
                            }
                          })),
                  if (rxWindowOpen(widget.appointment)) ...[
                    const SizedBox(height: 10),
                    Appear(
                        index: 4,
                        child: FilledButton.icon(
                            icon: const Icon(Icons.receipt_long),
                            label: const Text('Send prescription'),
                            onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (_) => ScannerPage(
                                        initialAppointment:
                                            widget.appointment))))),
                    Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                            'You can send a prescription up to 24 hours after the consultation ends.',
                            style: TextStyle(
                                fontSize: 12, color: context.care.textSub))),
                  ],
                  Padding(
                      padding: const EdgeInsets.only(top: 20, bottom: 8),
                      child: Text('Clinical attachments and prescriptions',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: context.care.navy))),
                  if (documents.isEmpty)
                    Text(
                        filesAccessEnded(data)
                            ? kFilesAccessEnded
                            : 'No clinical documents recorded.',
                        style: TextStyle(color: context.care.slate))
                  else
                    Appear(
                        index: 5,
                        child: DoctorCard(
                            padding: const EdgeInsets.all(6),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final (i, doc) in documents.indexed)
                                    Padding(
                                        padding: const EdgeInsets.all(4),
                                        child: DocumentButton(
                                            title: 'Document ${i + 1}',
                                            appointmentId:
                                                widget.appointment.id,
                                            documentId: doc.id,
                                            mimeType: doc.mimeType))
                                ]))),
                  _previousSection(),
                ]);
              })));

  /// Who the consultation was with, how and when.
  Widget _encounterCard(BuildContext context) {
    final a = widget.appointment;
    final detail = TextStyle(height: 1.4, color: context.care.slate);
    return DoctorCard(
        child: Row(children: [
      GlassIconTile(
          a.isChat ? Icons.chat_bubble_outline : Icons.videocam_outlined,
          color: context.care.primaryInk),
      const SizedBox(width: 12),
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(a.patientName ?? 'Patient',
            style: Theme.of(context).textTheme.titleLarge),
        Text(
            '${a.isChat ? 'Chat' : 'Video'} consultation · ${a.status.replaceAll('_', ' ').toLowerCase()}',
            style: detail),
        Text(_mediumDateTime(a.start?.toIso8601String()), style: detail),
      ])),
    ]));
  }
}

class _DoctorProfileBar extends StatelessWidget {
  const _DoctorProfileBar(
      {required this.profile,
      required this.duty,
      required this.updating,
      required this.onDutyChanged,
      this.actions = const []});
  final ProfileDto? profile;
  final bool duty, updating;
  final ValueChanged<bool> onDutyChanged;
  // QueuePage has no DoctorPageHeader (it uses this profile bar as its top
  // bar instead), so the shared notification bell is plugged in here rather
  // than duplicating DoctorPageHeader's layout for a single screen.
  final List<Widget> actions;

  static String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    return parts
        .where((p) => p.isNotEmpty)
        .take(2)
        .map((p) => p[0])
        .join()
        .toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final p = profile;
    return Container(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
        decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: context.glass.cardLine))),
        child: Row(children: [
          DoctorOwnPhoto(
              size: 42,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: context.care.primaryInk),
              fallback: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                      color: context.care.primaryLight,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: context.care.primaryInk)),
                  alignment: Alignment.center,
                  child: Text(p == null ? '' : _initials(p.name),
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: context.care.primaryDark)))),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(p?.name ?? 'Loading profile…',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(
                    p == null
                        ? ' '
                        : '${p.verified ? '✓  ' : ''}KMPDC Registration: ${p.license}',
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: context.care.primaryDark))
              ])),
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                  color: duty
                      ? context.care
                          .pick(const Color(0xFFECFDF5), CareDark.highlight)
                      : context.care.warningLight,
                  border: Border.all(
                      color: duty
                          ? context.care.pick(
                              const Color(0xFF10B981), CareDark.primaryText)
                          : context.care.warning),
                  borderRadius: BorderRadius.circular(20)),
              child: InkWell(
                  onTap: updating ? null : () => onDutyChanged(!duty),
                  child: Row(children: [
                    PulseDot(
                        size: 8,
                        color: duty
                            ? const Color(0xFF10B981)
                            : context.care.warningFill),
                    const SizedBox(width: 6),
                    Text(duty ? 'Online' : 'Break',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: duty
                                ? context.care.primaryDark
                                : context.care.pick(const Color(0xFFB45309),
                                    CareDark.onWarning)))
                  ]))),
          ...actions,
        ]));
  }
}

class _QnaBanner extends StatelessWidget {
  const _QnaBanner({required this.onTap, required this.unansweredCount});
  final VoidCallback onTap;
  final int unansweredCount;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
      child: Pressable(
          child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(16),
              child: _panel(context))));

  Widget _panel(BuildContext context) => Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          // Deep greens behind white text: the same in both themes.
          gradient: const LinearGradient(
              colors: [Color(0xFF064E3B), Color(0xFF047857)]),
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
                color: Color(0x22059669), blurRadius: 12, offset: Offset(0, 3))
          ]),
      child: Stack(children: [
        // Around "Answer", whose small text stays clear of the pattern.
        const Positioned(
            right: -36,
            top: -48,
            child: RepaintBoundary(
                child: CustomPaint(
                    size: Size.square(160),
                    painter: KenyanRingPainter(Color(0x24FFFFFF))))),
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
            child: _content(context)),
      ]));

  Widget _content(BuildContext context) => Row(children: [
        Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
                color: context.care.surface.withValues(alpha: .18),
                borderRadius: BorderRadius.circular(12)),
            alignment: Alignment.center,
            child: const Text('❓', style: TextStyle(fontSize: 18))),
        const SizedBox(width: 12),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Flexible(
                child: Text('Open Patient Q&A',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w800))),
            if (unansweredCount > 0) ...[
              const SizedBox(width: 6),
              Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                      color: context.care
                          .pick(const Color(0xFFFEF08A), CareDark.available),
                      borderRadius: BorderRadius.circular(4)),
                  child: Text('$unansweredCount Unanswered',
                      style: TextStyle(
                          color: context.care.pick(
                              const Color(0xFF854D0E), CareDark.onWarning),
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800)))
            ]
          ]),
          const SizedBox(height: 2),
          const Text('Review anonymous questions & publish verified advice',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white, fontSize: 10.5))
        ])),
        const SizedBox(width: 6),
        const Text('Answer →',
            style: TextStyle(
                color: Colors.white,
                fontSize: 10.5,
                fontWeight: FontWeight.w700))
      ]);
}

class AppointmentCard extends StatelessWidget {
  const AppointmentCard(this.a, {super.key});
  final AppointmentDto a;
  @override
  Widget build(BuildContext c) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
      child: DoctorCard(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (a.hasActiveConsultation)
          Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color:
                      c.care.pick(const Color(0xFFDCFCE7), CareDark.highlight),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF86EFAC))),
              child: Row(children: [
                Icon(Icons.videocam,
                    color: c.care
                        .pick(const Color(0xFF166534), CareDark.primaryText)),
                const SizedBox(width: 8),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('Active Consultation',
                          style: TextStyle(
                              color: c.care.pick(const Color(0xFF166534),
                                  CareDark.primaryText),
                              fontWeight: FontWeight.w800)),
                      Text(
                          a.isWaitingForReconnect
                              ? (a.patientPresent == false &&
                                      a.doctorPresent == true
                                  ? 'The patient is reconnecting. You can rejoin now.'
                                  : a.patientPresent == true &&
                                          a.doctorPresent == false
                                      ? 'You are disconnected. Rejoin to continue the consultation.'
                                      : 'The room is empty. Either participant can rejoin now.')
                              : 'The consultation is still active.',
                          style: TextStyle(
                              color: c.care.pick(const Color(0xFF166534),
                                  CareDark.primaryText),
                              fontSize: 11)),
                    ])),
                FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF16A34A)),
                    onPressed: () => _callScreenGuard.push(
                        c, (_) => AgoraPage(appointmentId: a.id)),
                    child: const Text('Rejoin'))
              ])),
        Row(children: [
          CircleAvatar(
              radius: 20,
              backgroundColor: _avatarColors(c, a.patientId ?? a.id).$1,
              child: Text(_initials(a.patientName ?? 'Patient'),
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: _avatarColors(c, a.patientId ?? a.id).$2))),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(a.patientName ?? 'Patient',
                    style: const TextStyle(
                        fontSize: 13.5, fontWeight: FontWeight.w700)),
                Text(a.isChat ? 'Chat consultation' : 'Video consultation',
                    style: TextStyle(fontSize: 11, color: c.care.textSub))
              ])),
          StatusChip(_timeLabel(a.start),
              color: c.care.pick(const Color(0xFFECFDF5), CareDark.highlight),
              textColor: c.care.primaryDark)
        ]),
        const SizedBox(height: 9),
        Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
                color: c.glass.capsule,
                border: Border.all(color: c.glass.capsuleLine),
                borderRadius: BorderRadius.circular(10)),
            child: Text(
                'Chief Complaint: ${a.complaint ?? 'Consultation details are available from the backend.'}',
                style: TextStyle(
                    fontSize: 11.5, color: c.care.muted, height: 1.35))),
        const SizedBox(height: 10),
        ConsultationActions(appointment: a)
      ])));

  static String _initials(String name) => name
      .trim()
      .split(RegExp(r'\s+'))
      .take(2)
      .map((part) => part.isEmpty ? '' : part[0])
      .join()
      .toUpperCase();
  static String _timeLabel(DateTime? time) {
    if (time == null) return 'Scheduled';
    final local = kenyaTime(time);
    final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
    return '$hour:${local.minute.toString().padLeft(2, '0')} ${local.hour >= 12 ? 'PM' : 'AM'}';
  }
}

class ConsultationActions extends StatefulWidget {
  const ConsultationActions({super.key, required this.appointment});
  final AppointmentDto appointment;
  @override
  State<ConsultationActions> createState() => _ConsultationActionsState();
}

class _ConsultationActionsState extends State<ConsultationActions> {
  bool busy = false;
  Future<void> openChat() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final chat = await context
          .read<DoctorCubit>()
          .repo
          .conversationForAppointment(widget.appointment);
      if (mounted) {
        await Navigator.push(context,
            MaterialPageRoute(builder: (_) => ChatThreadPage(chat: chat)));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.appointment;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (a.canStart)
        FilledButton.icon(
            onPressed: busy || !a.isQueueActionable || a.joinBlocked
                ? null
                : a.isChat
                    ? openChat
                    : () => _callScreenGuard.push(
                        context, (_) => AgoraPage(appointmentId: a.id)),
            icon:
                Icon(a.isChat ? Icons.chat_outlined : Icons.videocam_outlined),
            label: Text(
                busy
                    ? 'Opening consultation...'
                    : (a.joinLockedLabel ?? a.startLabel),
                textAlign: TextAlign.center)),
      if (!a.canStart) Text(a.status.replaceAll('_', ' ')),
      Wrap(spacing: 8, children: [
        if (a.isChat && !a.canStart && a.conversationId != null)
          TextButton(
              onPressed: busy ? null : openChat,
              child: const Text('View consultation history')),
        if (a.modality == 'VIDEO' && a.conversationId != null)
          TextButton(
              onPressed: busy ? null : openChat,
              child: const Text('Follow-up messages')),
        if (rxDispatchAllowed(a))
          TextButton(
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => ScannerPage(initialAppointment: a))),
              child: const Text('Write prescription')),
      ]),
    ]);
  }
}

DateTime _calendarDate(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);

bool _sameDate(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _timeRange(DateTime? start, DateTime? end) {
  if (start == null || end == null) return 'Time unavailable';
  final local = kenyaTime(start);
  final localEnd = kenyaTime(end);
  final duration = end.difference(start).inMinutes;
  return '${_shortTime(local.toIso8601String())} – '
      '${_shortTime(localEnd.toIso8601String())} (${duration}m)';
}
