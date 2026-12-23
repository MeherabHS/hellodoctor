// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Consultation detail, history and documents. Part of doctor_pages.dart.
part of 'doctor_pages.dart';

class ConsultationPage extends StatefulWidget {
  const ConsultationPage({super.key, required this.appointment});
  final AppointmentDto appointment;
  @override
  State<ConsultationPage> createState() => _ConsultationState();
}

class _ConsultationState extends State<ConsultationPage> {
  Json? summary;
  bool loading = true, completing = false, refreshing = false, offline = false;
  DateTime? lastUpdated;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
    unawaited(_ackOpen());
  }

  Future<void> _ackOpen() async {
    try {
      await context
          .read<DoctorCubit>()
          .repo
          .acknowledgeConsultation(widget.appointment.id);
    } catch (_) {
      // Best-effort display acknowledgement; backend access remains authoritative.
    }
  }

  Future<void> load() async {
    final repo = context.read<DoctorCubit>().repo;
    final cached = await repo.cachedSummary(widget.appointment.id);
    if (cached != null) {
      summary = cached;
      if (mounted) {
        setState(() {
          loading = false;
          refreshing = true;
          offline = false;
          error = null;
        });
      }
    } else if (mounted) {
      setState(() {
        loading = true;
        refreshing = false;
        error = null;
      });
    }
    try {
      summary = await repo.summary(widget.appointment.id);
      if (mounted) {
        setState(() {
          error = null;
          refreshing = false;
          offline = false;
          lastUpdated = DateTime.now().toUtc();
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          error = e.userMessage;
          refreshing = false;
          offline = summary != null && (repo.isOffline || e.status == null);
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          error = 'Consultation details are unavailable.';
          refreshing = false;
          offline = summary != null && repo.isOffline;
        });
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> complete(String outcome, {String? noRxReason}) async {
    if (completing) return;
    setState(() => completing = true);
    final doctorCubit = context.read<DoctorCubit>();
    final repo = doctorCubit.repo;
    try {
      if (outcome == 'COMPLETED_NO_RX') {
        await repo.completeNoRx(widget.appointment.id, noRxReason!);
      } else {
        await repo.complete(widget.appointment.id, outcome);
      }
      await doctorCubit.loadAll();
      if (mounted) {
        showMessage(context, 'Consultation completed by the server.');
      }
    } catch (e) {
      if (mounted) {
        showError(context, e,
            conflict: 'This consultation has already been completed.');
      }
    } finally {
      if (mounted) setState(() => completing = false);
    }
  }

  Future<void> chooseCompletion() async {
    final choice = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
                title: const Text('Complete consultation'),
                content:
                    const Text('Choose the outcome recorded by the server.'),
                actions: [
                  // No referral or escalation (product owner, 2026-11-24):
                  // every consultation ends with or without a prescription.
                  TextButton(
                      onPressed: () =>
                          Navigator.pop(dialogContext, 'COMPLETED_NO_RX'),
                      child: const Text('Complete without Rx')),
                  FilledButton(
                      onPressed: () =>
                          Navigator.pop(dialogContext, 'COMPLETED_WITH_RX'),
                      child: const Text('Complete with Rx')),
                ]));
    if (!mounted || choice == null) return;
    if (choice == 'COMPLETED_NO_RX') {
      final value = await askNoRxReason(context);
      if (value == null) return;
      await complete(choice, noRxReason: value);
    } else if (choice == 'COMPLETED_WITH_RX') {
      // "With Rx" means the Rx is dispatched: the scanner sends the pages
      // and completes the consultation itself, so it is never completed
      // WITH_RX without a prescription on the server.
      final sent = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
              builder: (_) => ScannerPage(
                  initialAppointment: widget.appointment,
                  closeOnDispatch: true)));
      if (sent == true && mounted) Navigator.pop(context);
    } else {
      await complete(choice);
    }
  }

  @override
  Widget build(BuildContext c) {
    final doctorOffline = c.watch<DoctorCubit>().state.offline;
    if (loading) {
      return const Scaffold(
          body: SafeArea(child: Skeleton(padding: EdgeInsets.all(18))));
    }
    // The full error page only when nothing is saved: saved details stay
    // on screen with the error above them, which is what makes them useful
    // offline (bug audit Care L2: any error hid them).
    if (error != null && summary == null) {
      return Scaffold(
          appBar: AppBar(title: const Text('Consultation Notes')),
          body: ErrorPanel(error!, onRetry: load));
    }
    return Scaffold(
        appBar: AppBar(title: const Text('Consultation Notes')),
        body: ListView(padding: const EdgeInsets.all(18), children: [
          CacheStatusBar(
              offline: offline,
              refreshing: refreshing,
              lastUpdated: lastUpdated),
          // Always takes this place, so an error coming or going does not
          // make the cards below appear again.
          error != null
              ? InlineError(error!, onRetry: load)
              : const SizedBox.shrink(),
          Appear(child: _patientCard(c)),
          const SizedBox(height: 12),
          // Panel 7 also draws clinical notes, diagnosis, plan and
          // follow-up fields. Nothing on the server stores them, so
          // they are not offered: typing them here would lose them.
          Appear(
              index: 1,
              child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                      color: c.care.noticeBg,
                      borderRadius: BorderRadius.circular(12)),
                  child: Text(
                      'Record the consultation outcome below. Written clinical notes, diagnosis, plan and follow-up cannot be saved in the app yet.',
                      style: TextStyle(
                          fontSize: 13.5,
                          height: 1.4,
                          color: c.care.fieldText)))),
          const SizedBox(height: 12),
          Appear(index: 2, child: _outcomeCard(c, doctorOffline)),
        ]));
  }

  /// Who the consultation is with and what they reported.
  Widget _patientCard(BuildContext c) {
    final a = widget.appointment;
    final name = a.patientName ?? 'Patient';
    final (avatar, ink) = _avatarColors(c, a.patientId ?? a.id);
    final detail = TextStyle(height: 1.4, color: c.care.slate);
    return DoctorCard(
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      CircleAvatar(
          radius: 22,
          backgroundColor: avatar,
          child: Text(_personInitials(name),
              style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
      const SizedBox(width: 12),
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(name,
            style: TextStyle(
                fontSize: 18, fontWeight: FontWeight.w800, color: c.care.navy)),
        Text('Status: ${a.status}', style: detail),
        if (summary?['chief_complaint'] != null)
          Text('Chief complaint: ${summary!['chief_complaint']}',
              style: detail),
        if (summary?['clinical_notes'] != null)
          Text('Patient intake note: ${summary!['clinical_notes']}',
              style: detail),
      ])),
    ]));
  }

  Widget _outcomeCard(BuildContext c, bool doctorOffline) {
    final a = widget.appointment;
    return DoctorCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(
            onPressed: () => showModalBottomSheet(
                context: c,
                isScrollControlled: true,
                builder: (_) => HistoryPage(appointmentId: a.id)),
            icon: const Icon(Icons.history),
            label: const Text('Patient history')),
        FilledButton.icon(
            onPressed: a.joinBlocked
                ? null
                : () => _callScreenGuard.push(
                    c, (_) => AgoraPage(appointmentId: a.id)),
            icon: const Icon(Icons.video_call),
            label: Text(a.joinLockedLabel ?? 'Join video call')),
        OutlinedButton.icon(
            onPressed: rxDispatchAllowed(a)
                ? () => Navigator.push(
                    c,
                    MaterialPageRoute(
                        builder: (_) => ScannerPage(initialAppointment: a)))
                : null,
            icon: const Icon(Icons.receipt_long),
            label: const Text('Prescription'))
      ]),
      const SizedBox(height: 12),
      if (offline || doctorOffline)
        Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
                'Internet connection is required to complete this consultation.',
                style: TextStyle(color: c.care.danger))),
      SizedBox(
          width: double.infinity,
          child: FilledButton(
              onPressed: completing || offline || doctorOffline
                  ? null
                  : chooseCompletion,
              child: completing
                  ? const CircularProgressIndicator()
                  : const Text('Complete consultation')))
    ]));
  }
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.appointmentId});
  final String appointmentId;
  @override
  State<HistoryPage> createState() => _HistoryState();
}

class _HistoryState extends State<HistoryPage> {
  bool loading = true;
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
      error = null;
    } on ApiException catch (e) {
      error = e.userMessage;
    } catch (_) {
      error = 'History is not available for this consultation.';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    Widget body;
    if (loading) {
      body = const Skeleton(padding: EdgeInsets.all(18));
    } else if (error != null) {
      body = ErrorPanel(error!, onRetry: load);
    } else if (episodes.isEmpty) {
      body = const Appear(
          child: Center(child: Text('No authorized historical episodes.')));
    } else {
      body = ListView(padding: const EdgeInsets.all(18), children: [
        for (final (i, e) in episodes.indexed)
          Appear(
              index: i,
              child: _EncounterHistoryRow(
                  icon: Icons.assignment_outlined,
                  title: textOf(
                      e['date'] ??
                          e['scheduled_at'] ??
                          e['historical_consultation_id'],
                      'Episode'),
                  subtitle: textOf(e['summary'] ?? e['presenting_problem'],
                      'Summary available'),
                  onTap: () => openHistoryDetail(
                      c,
                      widget.appointmentId,
                      textOf(e['historical_consultation_id'] ??
                          e['historical_appointment_id'] ??
                          e['id']))))
      ]);
    }
    return SizedBox(
        height: MediaQuery.sizeOf(c).height * .85,
        child: Scaffold(
            appBar: AppBar(title: const Text('Patient History')), body: body));
  }
}

Future<void> openHistoryDetail(
    BuildContext c, String appointment, String episode) async {
  try {
    final detail =
        await c.read<DoctorCubit>().repo.historyDetail(appointment, episode);
    if (c.mounted) {
      final ended = filesAccessEnded(detail);
      final documents = ended ? const <DocumentRef>[] : findDocumentIds(detail);
      final historicalAppointment = textOf(detail['historical_appointment_id']);
      showDialog(
          context: c,
          builder: (_) => AlertDialog(
              title: const Text('Historical episode'),
              content: SingleChildScrollView(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(const JsonEncoder.withIndent('  ').convert(detail)),
                    if (ended) const Text(kFilesAccessEnded),
                    for (final doc in documents)
                      DocumentButton(
                          appointmentId: historicalAppointment,
                          currentAppointmentId: appointment,
                          documentId: doc.id,
                          mimeType: doc.mimeType)
                  ]))));
    }
  } catch (e) {
    if (c.mounted) showError(c, e);
  }
}

String? findDocumentId(dynamic value) {
  if (value is Map) {
    for (final key in const ['document_id', 'prescription_document_id']) {
      if (value[key] != null) return value[key].toString();
    }
    if (value['id'] != null &&
        (value['mime_type'] != null || value['security_status'] != null)) {
      return value['id'].toString();
    }
    if (value['id'] != null && value['rx_number'] != null) {
      return value['id'].toString();
    }
    for (final child in value.values) {
      final found = findDocumentId(child);
      if (found != null) return found;
    }
  } else if (value is List) {
    for (final child in value) {
      final found = findDocumentId(child);
      if (found != null) return found;
    }
  }
  return null;
}

/// A clinical document's id paired with its backend-declared mime type
/// (Remediation E2) — carried through so [DocumentButton] can route to a
/// safe in-app viewer instead of an external application, the same way the
/// Patient app's Health Vault already routes on its own declared `mimeType`.
/// A doctor can open a consultation's files for 20 days after it ends; after
/// that the server withholds them and reports `files_access_ended`.
const kFilesAccessEnded =
    'Access to this consultation’s files ended 20 days after it.';

bool filesAccessEnded(Map<String, dynamic> data) =>
    data['files_access_ended'] == true;

class DocumentRef {
  const DocumentRef(this.id, this.mimeType);
  final String id;
  final String? mimeType;
}

List<DocumentRef> findDocumentIds(dynamic value) {
  final seen = <String>{};
  final refs = <DocumentRef>[];
  void visit(dynamic node) {
    if (node is Map) {
      if (node['id'] != null &&
          node['is_no_rx_required'] != true &&
          (node['mime_type'] != null || node['security_status'] != null)) {
        final id = node['id'].toString();
        if (seen.add(id)) {
          refs.add(DocumentRef(id, node['mime_type']?.toString()));
        }
      }
      for (final child in node.values) {
        visit(child);
      }
    } else if (node is List) {
      for (final child in node) {
        visit(child);
      }
    }
  }

  visit(value);
  return refs;
}

class DocumentButton extends StatefulWidget {
  const DocumentButton(
      {super.key,
      required this.appointmentId,
      required this.documentId,
      this.currentAppointmentId,
      this.mimeType});
  final String appointmentId, documentId;
  final String? currentAppointmentId;

  /// The backend-declared mime type for this document (Remediation E2).
  /// `null` means the backend did not report one — the safe default is to
  /// refuse to preview rather than guess or fall back to an external
  /// application.
  final String? mimeType;
  @override
  State<DocumentButton> createState() => _DocumentButtonState();
}

class _DocumentButtonState extends State<DocumentButton> {
  bool busy = false;

  /// Fetches the document's bytes and cross-checks the server's own
  /// authoritative `Content-Type` response header against the mime type
  /// declared in the document listing. A mismatch means the listing and the
  /// actual stored object disagree about what this file is — refuse to
  /// render either way rather than trusting either source alone
  /// (Remediation E2's "MIME-type validation before choosing a renderer").
  Future<Uint8List> _loadVerifiedBytes(DoctorRepository repo) async {
    final result = await repo.fetchDocumentBytes(
        widget.appointmentId, widget.documentId,
        currentAppointmentId: widget.currentAppointmentId);
    final declared = widget.mimeType;
    if (declared != null &&
        result.contentType != null &&
        declared.toLowerCase() != result.contentType) {
      throw const ApiException(
          409, 'This document could not be verified and was not opened.');
    }
    return result.bytes;
  }

  @override
  Widget build(BuildContext c) => TextButton.icon(
      onPressed: busy
          ? null
          : () async {
              setState(() => busy = true);
              try {
                final repo = c.read<DoctorCubit>().repo;
                final mime = widget.mimeType?.toLowerCase();
                if (mime == 'image/jpeg' || mime == 'image/png') {
                  if (c.mounted) {
                    await Navigator.push(
                        c,
                        MaterialPageRoute(
                            builder: (_) => ClinicalImageViewer(
                                load: () => _loadVerifiedBytes(repo))));
                  }
                } else if (mime == 'application/pdf') {
                  if (c.mounted) {
                    await Navigator.push(
                        c,
                        MaterialPageRoute(
                            builder: (_) => ClinicalPdfViewer(
                                load: () => _loadVerifiedBytes(repo))));
                  }
                } else if (mounted) {
                  showMessage(
                      c, 'This document type cannot be previewed in the app.');
                }
              } catch (e) {
                if (mounted) showError(context, e);
              } finally {
                if (mounted) setState(() => busy = false);
              }
            },
      icon: const Icon(Icons.open_in_new),
      label: Text(busy ? 'Opening…' : 'Open authorized document'));
}
