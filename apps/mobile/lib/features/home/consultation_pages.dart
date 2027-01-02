// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/theme/care_colors.dart';
import '../../core/theme/care_glass.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/widgets/doctor_widgets.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/kenyan_ring.dart';
import '../../core/widgets/motion.dart';
import '../doctor/doctor_cubit.dart';
import '../doctor/doctor_models.dart';
import '../doctor/doctor_pages.dart';
import 'home_pages.dart';
import '../../app.dart' show DoctorShell;

/// Patient Details (panel 4) and Waiting Room (panel 5) of the Doctor
/// reference board, redesigned on frosted glass (product owner, 2026-12-24).
/// Presentation over existing repository calls; the join window, call screen
/// and chat are the same ones the app already had.

AppointmentDto? _find(DoctorState s, String id) {
  for (final a in s.queue.whereType<AppointmentDto>()) {
    if (a.id == id) return a;
  }
  return null;
}

void _go(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));

class _PatientHeader extends StatelessWidget {
  const _PatientHeader(this.name, this.line);
  final String name, line;
  @override
  Widget build(BuildContext context) => Row(children: [
        InitialsAvatar(name, size: 68),
        const SizedBox(width: 14),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name,
              style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: context.care.navy)),
          const SizedBox(height: 3),
          Text(line,
              style: TextStyle(fontSize: 14, color: context.care.fieldText))
        ]))
      ]);
}

/// The glass panel along the bottom that holds a page's main action.
class _ActionPanel extends StatelessWidget {
  const _ActionPanel({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
      width: double.infinity,
      decoration: BoxDecoration(
          color: context.glass.nav,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: context.glass.navLine))),
      child: SafeArea(
          top: false,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
              child: child)));
}

/// One of the equal actions under the main button. Without [onTap] it is
/// faded, but its label stays readable.
class _PanelAction extends StatelessWidget {
  const _PanelAction(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final on = onTap != null;
    final alpha = on ? 1.0 : .6;
    return Expanded(
        child: Semantics(
            container: true,
            button: true,
            enabled: on,
            child: Pressable(
                enabled: on,
                child: Material(
                    color: on ? context.glass.capsule : Colors.transparent,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(color: context.glass.capsuleLine)),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                        onTap: onTap,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 56),
                            child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 4, vertical: 9),
                                child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(icon,
                                          size: 22,
                                          color: context.care.primaryInk
                                              .withValues(alpha: alpha)),
                                      const SizedBox(height: 4),
                                      Text(label,
                                          textAlign: TextAlign.center,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 12.5,
                                              height: 1.2,
                                              fontWeight: FontWeight.w700,
                                              color: context.care.navy
                                                  .withValues(alpha: alpha)))
                                    ]))))))));
  }
}

/// Wide green button with a leading icon (panels 4 and 5).
class BoardIconButton extends StatelessWidget {
  const BoardIconButton(
      {super.key, required this.icon, required this.label, this.onPressed});
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
          // 52 px, and taller when large text needs a second line.
          style: FilledButton.styleFrom(
              minimumSize: const Size(0, 52),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8)),
          onPressed: onPressed,
          icon: Icon(icon, size: 22),
          label: Text(label,
              textAlign: TextAlign.center,
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))));
}

// ----------------------------------------------------- Patient Details

/// Who the consultation is with: the avatar inside a faint Kenyan ring, the
/// appointment number, and how it is held and where it stands.
class _PatientHero extends StatelessWidget {
  const _PatientHero(this.a);
  final AppointmentDto a;
  @override
  Widget build(BuildContext context) {
    final (status, fill, ink) = appointmentPill(a, context.care);
    final name = a.patientName ?? 'Patient';
    return GlassCard(
        hero: true,
        radius: 24,
        padding: EdgeInsets.zero,
        // Keeps the ring inside the card.
        child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Stack(clipBehavior: Clip.none, children: [
                          Positioned(
                              left: -20,
                              top: -20,
                              child: CustomPaint(
                                  size: const Size.square(104),
                                  painter:
                                      KenyanRingPainter(context.glass.ring))),
                          InitialsAvatar(name, size: 64)
                        ]),
                        const SizedBox(width: 20),
                        // The board also prints sex, age and a patient number.
                        // The server does not give a doctor those, so they are
                        // absent.
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(name,
                                  style: TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.w800,
                                      color: context.care.navy)),
                              if (a.number != null)
                                Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text('Appointment ${a.number}',
                                        style: TextStyle(
                                            fontSize: 14,
                                            color: context.care.fieldText)))
                            ]))
                      ]),
                      const SizedBox(height: 18),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        _HeroChip(
                            a.isChat
                                ? 'Chat Consultation'
                                : 'Video Consultation',
                            icon: a.isChat
                                ? Icons.chat_bubble_outline
                                : Icons.videocam_outlined),
                        _HeroChip(status, fill: fill, ink: ink)
                      ])
                    ]))));
  }
}

/// A small pill: clear glass, or filled with a status colour.
class _HeroChip extends StatelessWidget {
  const _HeroChip(this.label, {this.icon, this.fill, this.ink});
  final String label;
  final IconData? icon;
  final Color? fill, ink;
  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
          color: fill ?? context.glass.capsule,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: fill ?? context.glass.capsuleLine)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: 16, color: context.care.primaryInk),
          const SizedBox(width: 6)
        ],
        Flexible(
            child: Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: ink ?? context.care.navy)))
      ]));
}

/// One fact on glass: icon, label, value. [wide] puts the icon beside the
/// words, otherwise it sits above them.
class _FactCard extends StatelessWidget {
  const _FactCard(this.icon, this.label, this.value, {this.wide = true});
  final IconData icon;
  final String label, value;
  final bool wide;
  @override
  Widget build(BuildContext context) {
    final tile = GlassIconTile(icon, color: context.care.primaryInk);
    final words =
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 12.5, color: context.care.slate)),
      const SizedBox(height: 2),
      Text(value,
          style: TextStyle(
              fontSize: 15,
              height: 1.35,
              fontWeight: FontWeight.w700,
              color: context.care.navy))
    ]);
    return GlassCard(
        radius: 18,
        padding: const EdgeInsets.all(14),
        child: wide
            ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                tile,
                const SizedBox(width: 12),
                Expanded(child: words)
              ])
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [tile, const SizedBox(height: 10), words]));
  }
}

/// Date and time side by side, or one above the other on a narrow phone or
/// with large text.
class _WhenCards extends StatelessWidget {
  const _WhenCards(this.a);
  final AppointmentDto a;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (c, box) {
        final stacked = box.maxWidth < 300 ||
            MediaQuery.textScalerOf(c).scale(15) > 15 * 1.3;
        final date = _FactCard(Icons.calendar_today_outlined, 'Date',
            appointmentDateLabel(a.start),
            wide: stacked);
        final time = _FactCard(
            Icons.schedule,
            'Time',
            // The line never breaks between the clock and its AM or PM.
            appointmentTimeRange(a).replaceAll(RegExp(' (?=[AP]M)'), '\u00A0'),
            wide: stacked);
        return stacked
            ? Column(children: [date, const SizedBox(height: 12), time])
            : IntrinsicHeight(
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                    Expanded(child: date),
                    const SizedBox(width: 12),
                    Expanded(child: time)
                  ]));
      });
}

/// The patient's own words, set as a quotation.
class _IntakeNote extends StatelessWidget {
  const _IntakeNote(this.note);
  final String note;
  @override
  Widget build(BuildContext context) => GlassCard(
      radius: 18,
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          GlassIconTile(Icons.assignment_outlined,
              color: context.care.primaryInk),
          const SizedBox(width: 12),
          Expanded(
              child: Text('Patient’s intake note',
                  style: TextStyle(fontSize: 12.5, color: context.care.slate)))
        ]),
        const SizedBox(height: 12),
        Container(
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
                border: Border(
                    left: BorderSide(width: 3, color: context.care.primary))),
            child: Text(note,
                style: TextStyle(
                    fontSize: 15, height: 1.5, color: context.care.navy)))
      ]));
}

class PatientDetailsPage extends StatefulWidget {
  const PatientDetailsPage({super.key, required this.appointmentId});
  final String appointmentId;
  @override
  State<PatientDetailsPage> createState() => _PatientDetailsState();
}

class _PatientDetailsState extends State<PatientDetailsPage> {
  int tab = 0;
  bool opening = false, _looking = false;
  Future<Json>? _summary;
  Future<List<Json>>? _history;

  DoctorRepositoryAccess get _repo =>
      DoctorRepositoryAccess(context.read<DoctorCubit>());

  @override
  void initState() {
    super.initState();
    // Shown once the booking is found; a failure before that waits for it.
    _summary = _repo.summary(widget.appointmentId)..ignore();
    // From a notification the booking can be newer than the list on the phone.
    if (_find(context.read<DoctorCubit>().state, widget.appointmentId) ==
        null) {
      _looking = true;
      unawaited(_look());
    }
  }

  Future<void> _look() async {
    if (!_looking) setState(() => _looking = true);
    final cubit = context.read<DoctorCubit>();
    // A load already under way may have asked before this booking was made.
    if (cubit.state.loading || cubit.state.refreshing) {
      await cubit.stream.firstWhere((s) => !s.loading && !s.refreshing,
          orElse: () => cubit.state);
    }
    if (!mounted) return;
    if (_find(cubit.state, widget.appointmentId) == null) {
      await cubit.loadQueue();
    }
    if (mounted) setState(() => _looking = false);
  }

  Future<void> _open(AppointmentDto a) async {
    if (!a.isChat) {
      _go(context, WaitingRoomPage(appointmentId: a.id));
      return;
    }
    await _openChat(a);
  }

  Future<void> _openChat(AppointmentDto a) async {
    if (opening) return;
    setState(() => opening = true);
    try {
      final chat = await _repo.conversation(a);
      if (mounted) _go(context, ChatThreadPage(chat: chat));
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    final s = c.watch<DoctorCubit>().state;
    final a = _find(s, widget.appointmentId);
    return Scaffold(
        body: SafeArea(
            // The panel at the bottom keeps clear of the system bar itself.
            bottom: false,
            child: Column(children: [
              BoardTitleBar('Patient Details', onBack: () => Navigator.pop(c)),
              if (a == null)
                Expanded(
                    child: _looking || s.loading || s.refreshing
                        ? const Skeleton(
                            count: 3,
                            padding: EdgeInsets.fromLTRB(18, 4, 18, 0))
                        : s.error != null
                            ? ErrorPanel(s.error!, onRetry: _look)
                            : Center(
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                    const _Empty(Icons.event_busy_outlined,
                                        'This appointment is no longer listed.'),
                                    TextButton(
                                        onPressed: () => DoctorShell.switchTab(
                                            DoctorShell.appointments),
                                        child:
                                            const Text('See my appointments'))
                                  ])))
              else ...[
                Expanded(
                    child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Appear(child: _PatientHero(a)),
                              const SizedBox(height: 16),
                              Appear(index: 1, child: _tabs(c)),
                              const SizedBox(height: 16),
                              switch (tab) {
                                0 => _overview(a),
                                1 => Appear(
                                    key: const ValueKey(1),
                                    child: _historyTab()),
                                _ => Appear(
                                    key: const ValueKey(2),
                                    child: _filesTab(a)),
                              }
                            ]))),
                _ActionPanel(child: _actions(c, a))
              ]
            ])));
  }

  Widget _tabs(BuildContext c) => SlidingTabs(
      labels: const ['Overview', 'History', 'Files'],
      index: tab,
      onChanged: (i) => setState(() {
            tab = i;
            if (i == 1) {
              _history ??= _repo.history(widget.appointmentId);
            }
          }),
      track: c.glass.capsule,
      trackLine: c.glass.capsuleLine,
      pill: c.care.primary,
      active: Colors.white,
      inactive: c.care.fieldText);

  Widget _actions(BuildContext c, AppointmentDto a) => Column(children: [
        BoardIconButton(
            icon: a.isChat ? Icons.chat_outlined : Icons.videocam,
            label: opening ? 'Opening…' : 'Open Consultation',
            onPressed: opening || !a.canStart ? null : () => _open(a)),
        const SizedBox(height: 10),
        // Up to three labels side by side, limited like the labels of a
        // bottom navigation bar so that each word stays whole.
        MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.3,
            child: IntrinsicHeight(
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  if (!a.isChat && a.conversationId != null) ...[
                    _PanelAction(Icons.chat_bubble_outline, 'Messages',
                        opening ? null : () => _openChat(a)),
                    const SizedBox(width: 8)
                  ],
                  _PanelAction(
                      Icons.receipt_long_outlined,
                      'Prescription',
                      // Prescribing opens once the consultation has started.
                      rxDispatchAllowed(a)
                          ? () => _go(c, ScannerPage(initialAppointment: a))
                          : null),
                  const SizedBox(width: 8),
                  _PanelAction(Icons.fact_check_outlined, 'Record outcome',
                      () => _go(c, ConsultationPage(appointment: a)))
                ])))
      ]);

  Widget _overview(AppointmentDto a) => Column(
          key: const ValueKey(0),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Appear(index: 1, child: _WhenCards(a)),
            const SizedBox(height: 12),
            // The list of visits does not carry the reason, only the visit's
            // own record does (edge cases 2027-01-01, EC-07).
            FutureBuilder<Json>(
                future: _summary,
                builder: (_, snap) {
                  final reason =
                      '${snap.data?['chief_complaint'] ?? ''}'.trim();
                  return Appear(
                      index: 2,
                      child: _FactCard(
                          Icons.medical_services_outlined,
                          'Reason for Visit',
                          reason.isNotEmpty
                              ? reason
                              : snap.connectionState != ConnectionState.done
                                  ? 'Loading…'
                                  : snap.hasError
                                      ? 'This could not be loaded. Open the visit again when you are online.'
                                      : 'Not provided'));
                }),
            FutureBuilder<Json>(
                future: _summary,
                builder: (_, snap) {
                  final notes = snap.data?['clinical_notes'];
                  // "Key Information" on the board is a structured clinical
                  // summary the server does not hold. What exists is the
                  // patient's own intake note, labelled as that.
                  return notes == null || '$notes'.trim().isEmpty
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child:
                              Appear(index: 3, child: _IntakeNote('$notes')));
                }),
            if (!a.canStart)
              Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text(
                      'Status: ${a.status.replaceAll('_', ' ').toLowerCase()}',
                      style: TextStyle(color: context.care.slate))),
          ]);

  Widget _historyTab() => FutureBuilder<List<Json>>(
      future: _history,
      builder: (c, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Skeleton(count: 3, padding: EdgeInsets.zero);
        }
        if (snap.hasError) {
          return ErrorPanel('History is not available for this consultation.',
              onRetry: () => setState(() {
                    _history = _repo.history(widget.appointmentId);
                  }));
        }
        final episodes = snap.data!;
        if (episodes.isEmpty) {
          return const _Empty(Icons.history,
              'No earlier consultations you are authorised to see.');
        }
        return Column(children: [
          for (final (i, e) in episodes.indexed)
            Appear(
                index: i,
                child: CaseHistoryCard(
                    episode: e, appointmentId: widget.appointmentId))
        ]);
      });

  Widget _filesTab(AppointmentDto a) => FutureBuilder<Json>(
      future: _summary,
      builder: (_, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Skeleton(count: 3, padding: EdgeInsets.zero);
        }
        if (snap.hasError) {
          return ErrorPanel('Files could not be loaded.',
              onRetry: () => setState(() {
                    _summary = _repo.summary(widget.appointmentId);
                  }));
        }
        final docs = findDocumentIds({
          'documents': snap.data!['documents'],
          'prescriptions': snap.data!['prescriptions']
        });
        if (docs.isEmpty) {
          return _Empty(
              Icons.folder_open_outlined,
              filesAccessEnded(snap.data!)
                  ? kFilesAccessEnded
                  : 'No files for this consultation.');
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final (i, d) in docs.indexed)
            Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: DocumentButton(
                    title: 'Document ${i + 1}',
                    appointmentId: a.id,
                    documentId: d.id,
                    mimeType: d.mimeType))
        ]);
      });
}

class _Empty extends StatelessWidget {
  const _Empty(this.icon, this.text);
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 36, 16, 24),
      child: Column(children: [
        GlassIconTile(icon, color: context.care.primaryInk),
        const SizedBox(height: 14),
        Text(text,
            textAlign: TextAlign.center,
            style:
                TextStyle(fontSize: 15, height: 1.4, color: context.care.slate))
      ]));
}

/// Thin named access to the repository calls these screens use, so the
/// screens read plainly.
class DoctorRepositoryAccess {
  const DoctorRepositoryAccess(this.cubit);
  final DoctorCubit cubit;
  Future<Json> summary(String id) => cubit.repo.summary(id);
  Future<List<Json>> history(String id) => cubit.repo.history(id);
  Future<ChatDto> conversation(AppointmentDto a) =>
      cubit.repo.conversationForAppointment(a);
}

// -------------------------------------------------------- Waiting Room

class WaitingRoomPage extends StatelessWidget {
  const WaitingRoomPage({super.key, required this.appointmentId});
  final String appointmentId;
  @override
  Widget build(BuildContext c) {
    final a = _find(c.watch<DoctorCubit>().state, appointmentId);
    // The server reports presence only for a session that has started.
    final present = a?.patientPresent == true;
    return Scaffold(
        body: SafeArea(
            // The panel at the bottom keeps clear of the system bar itself.
            bottom: false,
            child: Column(children: [
              BoardTitleBar('Waiting Room', onBack: () => Navigator.pop(c)),
              Expanded(
                  child: a == null
                      ? Center(
                          child: Text('This appointment is no longer listed.',
                              style: TextStyle(color: c.care.slate)))
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(22, 10, 22, 18),
                          children: [
                              const Appear(child: _WaitingArt()),
                              const SizedBox(height: 18),
                              Appear(
                                  index: 1,
                                  child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        if (present) ...[
                                          PulseDot(color: c.care.primaryInk),
                                          const SizedBox(width: 10)
                                        ],
                                        Flexible(
                                            child: Text(
                                                present
                                                    ? 'Patient is waiting'
                                                    : 'Waiting Room',
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                    fontSize: 21,
                                                    fontWeight: FontWeight.w800,
                                                    color: c.care.navy)))
                                      ])),
                              const SizedBox(height: 16),
                              Appear(
                                  index: 2,
                                  child: GlassCard(
                                      radius: 18,
                                      padding: const EdgeInsets.all(14),
                                      child: _PatientHeader(
                                          a.patientName ?? 'Patient',
                                          present
                                              ? 'In the consultation room'
                                              : appointmentTimeRange(a)))),
                              const SizedBox(height: 12),
                              Appear(
                                  index: 3,
                                  child: GlassCard(
                                      radius: 18,
                                      padding: const EdgeInsets.all(14),
                                      tint: c.care.pick(const Color(0xFFE6F3E6),
                                          CareDark.highlightSoft),
                                      child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Icon(Icons.info_outline,
                                                size: 22,
                                                color: c.care.primaryInk),
                                            const SizedBox(width: 10),
                                            Expanded(
                                                child: Text(
                                                    a.joinBlocked
                                                        ? (a.joinLockedLabel ??
                                                            'The consultation room is not open.')
                                                        : present
                                                            ? 'The patient is in the waiting room. Start the consultation when you are ready.'
                                                            : 'The room is open. Start the consultation when you are ready; the patient can join at any time.',
                                                    style: TextStyle(
                                                        fontSize: 14,
                                                        height: 1.4,
                                                        color:
                                                            c.care.fieldText)))
                                          ]))),
                            ])),
              if (a != null)
                _ActionPanel(
                    child: BoardIconButton(
                        icon: Icons.videocam,
                        label: a.hasActiveConsultation
                            ? 'Rejoin Consultation'
                            : 'Start Consultation',
                        onPressed: a.joinBlocked || !a.canStart
                            ? null
                            : () => openConsultationCall(c, a.id)))
            ])));
  }
}

/// Stand-in for the board's waiting-room illustration, drawn natively until
/// a high-resolution image is supplied.
class _WaitingArt extends StatelessWidget {
  const _WaitingArt();
  @override
  Widget build(BuildContext context) => Center(
      child: Container(
          width: 210,
          height: 170,
          decoration: BoxDecoration(
              color: context.care
                  .pick(const Color(0xFFDFF1E6), CareDark.highlight),
              borderRadius: const BorderRadius.all(Radius.elliptical(105, 85))),
          alignment: Alignment.center,
          child: Container(
              width: 132,
              height: 96,
              decoration: BoxDecoration(
                  color: const Color(0xFF2F80ED),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: context.care
                          .pick(const Color(0xFF1B4F9C), CareDark.info),
                      width: 5)),
              child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.account_circle, size: 44, color: Colors.white),
                    Icon(Icons.videocam, size: 22, color: Colors.white),
                  ]))));
}
