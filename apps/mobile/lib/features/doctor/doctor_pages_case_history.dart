// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Patient case history: the earlier visits a doctor may see because of the
// current one, and what was recorded at each (redesigned for the product
// owner, 2026-12-24; before, a visit opened as raw data in a dialog). Part of
// doctor_pages.dart.
part of 'doctor_pages.dart';

String _caseText(dynamic value) => value == null ? '' : '$value'.trim();

DateTime? _caseDate(Json e) =>
    DateTime.tryParse(_caseText(e['date'] ?? e['scheduled_at']));

/// The visit's pages: photographed prescriptions, or the "none needed" entry.
List<Json> _casePages(Json e) => [
      for (final value in [
        e['prescription_pages'],
        e['prescriptions'],
        e['prescription']
      ])
        if (value is List)
          for (final page in value.whereType<Map>())
            Map<String, dynamic>.from(page)
        else if (value is Map)
          Map<String, dynamic>.from(value)
    ];

/// One earlier visit in a list, on the case history page and in Patient
/// Details.
class CaseHistoryCard extends StatelessWidget {
  const CaseHistoryCard(
      {super.key, required this.episode, required this.appointmentId});
  final Json episode;

  /// The current visit, which gives access to this one.
  final String appointmentId;

  @override
  Widget build(BuildContext context) {
    final e = episode;
    final care = context.care;
    final date = _caseDate(e);
    final id = _caseText(e['historical_consultation_id']);
    final reason = _caseText(e['presenting_problem'] ?? e['summary']);
    final files = int.tryParse(_caseText(e['document_count'])) ?? 0;
    final by = [_caseText(e['doctor_name']), _caseText(e['specialty'])]
        .where((x) => x.isNotEmpty)
        .join(' • ');
    return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: GlassCard(
            radius: 20,
            padding: const EdgeInsets.all(14),
            onTap: id.isEmpty
                ? null
                : () => openHistoryDetail(context, appointmentId, id),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _CaseDay(date),
              const SizedBox(width: 14),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(reason.isEmpty ? 'No reason recorded' : reason,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 15.5,
                            height: 1.3,
                            fontWeight: FontWeight.w800,
                            color: care.navy)),
                    if (by.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(by,
                          style: TextStyle(fontSize: 13, color: care.slate)),
                    ],
                    const SizedBox(height: 9),
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      _CaseStatus(_caseText(e['status'])),
                      if (e['prescription_available'] == true)
                        const _CaseChip(
                            Icons.receipt_long_outlined, 'Prescription'),
                      if (files > 0)
                        _CaseChip(Icons.attach_file,
                            files == 1 ? '1 file' : '$files files'),
                      if (e['files_access_ended'] == true)
                        const _CaseChip(Icons.lock_outline, 'Files closed'),
                    ]),
                    if (id.isEmpty) ...[
                      const SizedBox(height: 8),
                      Text('No consultation record',
                          style:
                              TextStyle(fontSize: 12.5, color: care.textSub)),
                    ],
                  ])),
              if (id.isNotEmpty)
                Padding(
                    padding: const EdgeInsets.only(left: 4, top: 14),
                    child:
                        Icon(Icons.chevron_right, size: 22, color: care.slate)),
            ])));
  }
}

/// A calendar leaf: day, month and year of a visit.
class _CaseDay extends StatelessWidget {
  const _CaseDay(this.date);
  final DateTime? date;
  @override
  Widget build(BuildContext context) {
    final t = date == null ? null : kenyaTime(date!);
    final ink = context.care.primaryInk;
    return Container(
        width: 56,
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
            color: context.glass.selected,
            borderRadius: BorderRadius.circular(14)),
        // Shrinks rather than overflowing at large text sizes.
        child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(t == null ? '–' : '${t.day}',
                  style: TextStyle(
                      fontSize: 21,
                      height: 1.1,
                      fontWeight: FontWeight.w800,
                      color: ink)),
              if (t != null) ...[
                Text(_rxMonths[t.month - 1],
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w700, color: ink)),
                Text('${t.year}',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: ink)),
              ],
            ])));
  }
}

class _CaseStatus extends StatelessWidget {
  const _CaseStatus(this.status);
  final String status;
  @override
  Widget build(BuildContext context) {
    final care = context.care;
    if (status.isEmpty) return const SizedBox.shrink();
    final words = status.replaceAll('_', ' ').toLowerCase();
    return StatusChip('${words[0].toUpperCase()}${words.substring(1)}',
        color: status == 'COMPLETED'
            ? care.primaryLight
            : care.pick(const Color(0xFFDCE6E1), CareDark.border),
        textColor: status == 'COMPLETED' ? care.primaryDark : care.slate);
  }
}

class _CaseChip extends StatelessWidget {
  const _CaseChip(this.icon, this.text);
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
          color: context.glass.capsule,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: context.glass.capsuleLine)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: context.care.slate),
        const SizedBox(width: 5),
        Flexible(
            child: Text(text,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: context.care.slate))),
      ]));
}

/// Every earlier visit of the patient of [appointmentId], newest first.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.appointmentId});
  final String appointmentId;
  @override
  State<HistoryPage> createState() => _HistoryState();
}

class _HistoryState extends State<HistoryPage> {
  static const _pageSize = 25;
  bool loading = true, loadingMore = false, hasMore = false;
  String? error;
  List<Json> episodes = [];
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (mounted) setState(() => loading = true);
    try {
      episodes =
          await context.read<DoctorCubit>().repo.history(widget.appointmentId);
      hasMore = episodes.length >= _pageSize;
      error = null;
    } on ApiException catch (e) {
      error = e.userMessage;
    } catch (_) {
      error = 'History is not available for this consultation.';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _more() async {
    if (loadingMore) return;
    setState(() => loadingMore = true);
    try {
      final next = await context
          .read<DoctorCubit>()
          .repo
          .history(widget.appointmentId, offset: episodes.length);
      episodes = [...episodes, ...next];
      hasMore = next.length >= _pageSize;
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
      appBar: AppBar(title: const Text('Patient Case History')),
      body: SafeArea(
          child: loading
              ? const Skeleton(
                  height: 112, radius: 20, padding: EdgeInsets.all(18))
              : error != null
                  ? ErrorPanel(error!, onRetry: load)
                  : RefreshIndicator(onRefresh: load, child: _list(c))));

  Widget _list(BuildContext c) => ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
          children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.shield_outlined, size: 16, color: c.care.textSub),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(
                      'You can see this because of your consultation with the patient. Access ends when its window closes.',
                      style: TextStyle(
                          fontSize: 12.5, height: 1.4, color: c.care.textSub))),
            ]),
            const SizedBox(height: 14),
            if (episodes.isEmpty)
              Appear(
                  child: Padding(
                      padding: const EdgeInsets.only(top: 48),
                      child: Column(children: [
                        GlassIconTile(Icons.history, color: c.care.primaryInk),
                        const SizedBox(height: 14),
                        Text(
                            'No earlier consultations you are authorised to see.',
                            textAlign: TextAlign.center,
                            style:
                                TextStyle(fontSize: 15, color: c.care.slate)),
                      ])))
            else
              for (final (i, e) in episodes.indexed)
                Appear(
                    key:
                        ValueKey('case-${e['historical_appointment_id'] ?? i}'),
                    index: i,
                    child: CaseHistoryCard(
                        episode: e, appointmentId: widget.appointmentId)),
            if (hasMore)
              TextButton(
                  onPressed: loadingMore ? null : _more,
                  child: Text(
                      loadingMore ? 'Loading…' : 'Load earlier consultations')),
          ]);
}

/// Opens the visit [episode] of the patient of [appointment].
Future<void> openHistoryDetail(
        BuildContext c, String appointment, String episode) =>
    Navigator.push(
        c,
        MaterialPageRoute<void>(
            builder: (_) =>
                CaseVisitPage(appointmentId: appointment, episodeId: episode)));

/// What was recorded at one earlier visit.
class CaseVisitPage extends StatefulWidget {
  const CaseVisitPage(
      {super.key, required this.appointmentId, required this.episodeId});
  final String appointmentId, episodeId;
  @override
  State<CaseVisitPage> createState() => _CaseVisitState();
}

class _CaseVisitState extends State<CaseVisitPage> {
  late Future<Json> _detail = _load();

  Future<Json> _load() => context
      .read<DoctorCubit>()
      .repo
      .historyDetail(widget.appointmentId, widget.episodeId);

  @override
  Widget build(BuildContext c) => Scaffold(
      appBar: AppBar(title: const Text('Past Visit')),
      body: SafeArea(
          child: FutureBuilder<Json>(
              future: _detail,
              builder: (c, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Skeleton(
                      count: 3,
                      height: 128,
                      radius: 22,
                      padding: EdgeInsets.all(18));
                }
                final failed = snap.error;
                if (failed != null) {
                  return ErrorPanel(
                      failed is ApiException
                          ? failed.userMessage
                          : 'This visit could not be opened.',
                      onRetry: () => setState(() {
                            _detail = _load();
                          }));
                }
                return _visit(c, snap.data!);
              })));

  Widget _visit(BuildContext c, Json d) {
    final care = c.care;
    final date = _caseDate(d);
    final reason = _caseText(d['presenting_problem']);
    final note = _caseText(d['clinical_notes']);
    final pages = _casePages(d);
    final none = pages.where((p) => p['is_no_rx_required'] == true).firstOrNull;
    final advice = {
      for (final p in pages)
        if (_caseText(p['doctor_notes']).isNotEmpty)
          _caseText(p['doctor_notes'])
    };
    final ended = filesAccessEnded(d);
    final visit = _caseText(d['historical_appointment_id']);
    final prescriptions =
        ended ? const <DocumentRef>[] : findDocumentIds(pages);
    final uploads =
        ended ? const <DocumentRef>[] : findDocumentIds(d['documents']);
    Widget file(DocumentRef doc, IconData icon, String title) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: DocumentButton(
            title: title,
            icon: icon,
            appointmentId: visit,
            currentAppointmentId: widget.appointmentId,
            documentId: doc.id,
            mimeType: doc.mimeType));
    final by = [_caseText(d['doctor_name']), _caseText(d['specialty'])]
        .where((x) => x.isNotEmpty)
        .join(' • ');
    final sections = <Widget>[
      GlassCard(
          hero: true,
          radius: 24,
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            _CaseDay(date),
            const SizedBox(width: 14),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(
                      date == null
                          ? 'Date not recorded'
                          : _mediumDateTime(date.toIso8601String()),
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: care.navy)),
                  if (by.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(by,
                        style: TextStyle(fontSize: 13.5, color: care.slate)),
                  ],
                  const SizedBox(height: 8),
                  _CaseStatus(_caseText(d['status'])),
                ])),
          ])),
      _CaseSection(
          icon: Icons.medical_services_outlined,
          title: 'Reason for Visit',
          child: Text(reason.isEmpty ? 'No reason recorded' : reason,
              style: TextStyle(
                  fontSize: 15,
                  height: 1.4,
                  fontWeight: FontWeight.w700,
                  color: care.navy))),
      if (note.isNotEmpty)
        _CaseSection(
            icon: Icons.assignment_outlined,
            title: 'Patient’s intake note',
            child: _CaseQuote(note)),
      _CaseSection(
          icon: Icons.receipt_long_outlined,
          title: 'Prescription',
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (none != null)
              Text(
                  _caseText(none['no_rx_reason']).isEmpty
                      ? 'No prescription was needed.'
                      : 'No prescription was needed: ${_caseText(none['no_rx_reason'])}',
                  style:
                      TextStyle(fontSize: 14, height: 1.45, color: care.slate))
            else if (ended && pages.isNotEmpty)
              Text(kFilesAccessEnded,
                  style:
                      TextStyle(fontSize: 14, height: 1.45, color: care.slate))
            else if (prescriptions.isEmpty)
              Text('No prescription recorded.',
                  style: TextStyle(fontSize: 14, color: care.slate)),
            for (final (i, doc) in prescriptions.indexed)
              file(doc, Icons.receipt_long_outlined,
                  'Prescription page ${i + 1}'),
            for (final text in advice) ...[
              const SizedBox(height: 14),
              Text('Advice given',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: care.textSub)),
              const SizedBox(height: 6),
              _CaseQuote(text),
            ],
          ])),
      _CaseSection(
          icon: Icons.folder_open_outlined,
          title: 'Patient’s files',
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (uploads.isEmpty)
              Text(ended ? kFilesAccessEnded : 'No files for this visit.',
                  style:
                      TextStyle(fontSize: 14, height: 1.45, color: care.slate)),
            for (final (i, doc) in uploads.indexed)
              file(doc, Icons.insert_drive_file_outlined, 'File ${i + 1}'),
          ])),
    ];
    return ListView(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
        children: [
          for (final (i, section) in sections.indexed)
            Appear(
                index: i,
                child: Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: section)),
        ]);
  }
}

class _CaseSection extends StatelessWidget {
  const _CaseSection(
      {required this.icon, required this.title, required this.child});
  final IconData icon;
  final String title;
  final Widget child;
  @override
  Widget build(BuildContext context) => GlassCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, size: 20, color: context.care.primaryInk),
          const SizedBox(width: 10),
          Expanded(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: context.care.slate))),
        ]),
        const SizedBox(height: 10),
        child,
      ]));
}

/// Someone's own words.
class _CaseQuote extends StatelessWidget {
  const _CaseQuote(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(
          border:
              Border(left: BorderSide(color: context.care.primary, width: 3))),
      child: Text(text,
          style: TextStyle(
              fontSize: 14.5, height: 1.5, color: context.care.fieldText)));
}
