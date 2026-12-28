// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/network/screen_refresh.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/network/api_client.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../l10n/app_localizations.dart';
import '../chat/chat_repository.dart';
import '../chat/patient_chat_page.dart';
import '../consultation/consultation_scene.dart';
import '../consultation/post_consultation_page.dart';
import '../directory/directory_repository.dart';
import '../modules/afya_module_widgets.dart';
import '../grievance/grievance_modal.dart';
import '../grievance/grievance_repository.dart';
import '../home/home_models.dart';
import '../profile/family_profiles_cubit.dart';
import '../video/agora_call_page.dart';
import 'booking_repository.dart';
import 'join_eligibility.dart';
import 'pre_consult_intake_modal.dart';
import 'waiting_room_cubit.dart';
import '../../../core/widgets/appear.dart';

/// `docs/design/prototype/index.html` view-10 — "Scheduled Consultation" / Waiting Room.
/// Video consultations only: a chat consultation opens its chat directly
/// (product owner, 2026-12-26).
///
/// Deliberately does NOT reproduce the prototype's "Attached Prescriptions &
/// Records" gallery card: no backend endpoint lists the documents already
/// attached to a given appointment (only upload and single-document-by-id
/// download exist today) — rendering it from stale, session-local state
/// would be misleading once the patient has navigated away and back.
/// Skipped rather than faked, per CLAUDE.md's "No Phantom Completions" rule.
///
/// Also deliberately has no Cancel action of any kind — explicit product
/// decision: a booked consultation is never patient-cancellable. Status
/// polling lives in [WaitingRoomCubit]; this page owns only the
/// permission-check UI and navigation, which don't need a cubit.
class WaitingRoomPage extends StatefulWidget {
  const WaitingRoomPage(
      {super.key,
      required this.appointment,
      required this.repo,
      required this.familyProfilesCubit,
      this.myUserId,
      this.joinNow = false});
  final AppointmentSummaryDto appointment;

  /// Straight on to the call: the person was in it and chose to go back.
  final bool joinNow;
  final BookingRepository repo;
  final FamilyProfilesCubit familyProfilesCubit;

  /// The signed-in account's own `users.id` — threaded through to
  /// [PatientChatPage] so it can tell which side of the thread a bubble
  /// belongs to. `null` only degrades which side messages render on, never
  /// access to the conversation itself (that's RLS-enforced server-side).
  final String? myUserId;

  @override
  State<WaitingRoomPage> createState() => _WaitingRoomPageState();
}

class _WaitingRoomPageState extends State<WaitingRoomPage> {
  late final WaitingRoomCubit _cubit;
  late final ChatRepository _chatRepo;
  late final GrievanceRepository _grievanceRepo;
  late final ScreenRefresh _screenRefresh;
  bool _checkingPermissions = false;
  Map<Permission, PermissionStatus>? _permissionResult;
  bool _openingChat = false;
  Timer? _ticker;
  bool _wasLocked = false;

  @override
  void initState() {
    super.initState();
    if (widget.joinNow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _joinCall();
      });
    }
    _cubit = WaitingRoomCubit(
      widget.repo,
      appointmentId: widget.appointment.id,
      initialStatus: widget.appointment.status,
      initialJoin: widget.appointment.join,
      trackJoin: true,
    );
    // Drives the countdown and, the moment the window opens, re-validates with
    // the server instead of trusting the local clock alone.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      final join = _cubit.state.join;
      if (!mounted || join == null) return;
      final locked = join.gate() == JoinGateState.locked;
      if (locked) {
        setState(() {});
      } else if (_wasLocked) {
        setState(() {});
        unawaited(_cubit.poll());
      }
      _wasLocked = locked;
    });
    _chatRepo =
        ChatRepository(widget.repo.api, connectivity: widget.repo.connectivity);
    _grievanceRepo = GrievanceRepository(widget.repo.api);
    // Every 15 seconds, like the other screens; every 5 while the room is
    // open, so "your doctor has joined" shows soon after it happens.
    _screenRefresh = ScreenRefresh(_cubit.poll,
        interval: const Duration(seconds: 15),
        intervalFor: () => Duration(
            seconds: _cubit.state.join?.isOpen() == true &&
                    !_cubit.state.doctorInCall
                ? 5
                : 15),
        hasError: () => _cubit.pollFailed,
        networkChanges: widget.repo.connectivity?.changes,
        enabled: () => !_cubit.state.terminal);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screenRefresh.attach(context);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _screenRefresh.dispose();
    _cubit.close();
    super.dispose();
  }

  Future<void> _testPermissions() async {
    setState(() => _checkingPermissions = true);
    try {
      final result = await [Permission.camera, Permission.microphone].request();
      if (!mounted) return;
      setState(() => _permissionResult = result);
    } finally {
      if (mounted) setState(() => _checkingPermissions = false);
    }
  }

  void _openPostConsultation(WaitingRoomState state) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PostConsultationPage(
        appointment: widget.appointment,
        clinicalOutcome: state.clinicalOutcome,
        completedAt: state.completedAt == null
            ? null
            : DateTime.tryParse(state.completedAt!),
        repo: widget.repo,
        familyProfilesCubit: widget.familyProfilesCubit,
      ),
    ));
  }

  void _joinCall() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AgoraCallPage(
        appointmentId: widget.appointment.id,
        scheduledStartTime: widget.appointment.startTime,
        repo: widget.repo,
        // In-call chat: the consultation's own conversation.
        loadChat: () async => PatientChatPage(
          conversation:
              await _chatRepo.conversationForAppointment(widget.appointment.id),
          doctorDisplayName: widget.appointment.doctorDisplayName,
          repo: _chatRepo,
          myUserId: widget.myUserId,
        ),
      ),
    ));
  }

  /// Resolves the appointment's conversation (gap #3) and opens it. A 404
  /// here is real and expected before `CONFIRMED` — the conversation is only
  /// created once payment is confirmed (`process_payment_webhook`) — shown
  /// as an honest message, not a generic error.
  Future<void> _openChat() async {
    if (_openingChat) return;
    setState(() => _openingChat = true);
    try {
      final conversation =
          await _chatRepo.conversationForAppointment(widget.appointment.id);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PatientChatPage(
          conversation: conversation,
          doctorDisplayName: widget.appointment.doctorDisplayName,
          repo: _chatRepo,
          myUserId: widget.myUserId,
        ),
      ));
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.status == 404
              ? AppLocalizations.of(context).chatOpensOnceConfirmed
              : e.userMessage)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AppLocalizations.of(context).chatUnableToOpen)));
    } finally {
      if (mounted) setState(() => _openingChat = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final appointment = widget.appointment;
    final l10n = AppLocalizations.of(context);
    return BlocProvider.value(
      value: _cubit,
      child: Scaffold(
        backgroundColor: PatientTokens.bg,
        body: SafeArea(
          child: Column(children: [
            // Product owner's waiting-room design: illustrated banner.
            const ConsultationHeader(art: 'waiting_room_header', wideArt: true),
            // Outside the list, so it is seen however far that is scrolled.
            BlocBuilder<WaitingRoomCubit, WaitingRoomState>(
                buildWhen: (a, b) => a.doctorIsWaiting != b.doctorIsWaiting,
                builder: (context, state) => state.doctorIsWaiting
                    ? _DoctorIsWaiting(
                        doctorName: appointment.doctorDisplayName,
                        onJoin: _joinCall)
                    : const SizedBox.shrink()),
            Expanded(
              child: BlocBuilder<WaitingRoomCubit, WaitingRoomState>(
                builder: (context, state) {
                  return Appear(
                      child: ListView(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
                    children: [
                      if (state.doctorIsWaiting)
                        const SizedBox.shrink()
                      else if (const ['CONFIRMED', 'WAITING']
                          .contains(state.status)) ...[
                        Row(children: [
                          const SizedBox(
                              width: 34,
                              height: 34,
                              child: CircularProgressIndicator(
                                  strokeWidth: 4,
                                  color: PatientTokens.primary,
                                  backgroundColor: PatientTokens.primaryLight)),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(l10n.waitingTitle,
                                      style: const TextStyle(
                                          fontSize: 19,
                                          fontWeight: FontWeight.w800,
                                          color: PatientTokens.navy)),
                                  const SizedBox(height: 2),
                                  Text(l10n.waitingBody,
                                      style: const TextStyle(
                                          fontSize: 13,
                                          height: 1.35,
                                          color: PatientTokens.textSub)),
                                ]),
                          ),
                        ]),
                        const SizedBox(height: 14),
                      ] else ...[
                        Text(l10n.waitingRoomVideoTitle,
                            style: const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: PatientTokens.navy)),
                        const SizedBox(height: 12),
                      ],
                      ConsultationDoctorCard(
                          appointment: appointment,
                          photos: DirectoryRepository(widget.repo.api),
                          verifiedLabel: l10n.waitingVerifiedDoctor,
                          trailing: StatusChip(
                              waitingRoomStatusLabel(l10n, state.status))),
                      const SizedBox(height: 12),
                      if (state.status == 'COMPLETED')
                        Column(children: [
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                                color: const Color(0xFFF0FDF4),
                                borderRadius: BorderRadius.circular(
                                    PatientTokens.cardRadius),
                                border:
                                    Border.all(color: const Color(0xFFA7F3D0))),
                            child: Text(l10n.waitingRoomCompletedBanner,
                                style:
                                    const TextStyle(color: Color(0xFF065F46))),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: () => _openPostConsultation(state),
                              style: FilledButton.styleFrom(
                                  backgroundColor: PatientTokens.primary,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 13)),
                              child: Text(l10n.waitingRoomViewSummary),
                            ),
                          ),
                        ])
                      else if (state.terminal)
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                              color: PatientTokens.surfaceAlt,
                              borderRadius: BorderRadius.circular(
                                  PatientTokens.cardRadius)),
                          child: Text(
                              l10n.waitingRoomTerminalBanner(
                                  waitingRoomStatusLabel(l10n, state.status)
                                      .toLowerCase()),
                              style: const TextStyle(
                                  color: PatientTokens.textSub)),
                        )
                      else if (!const [
                        'CONFIRMED',
                        'WAITING',
                        'IN_CONSULTATION'
                      ].contains(state.status))
                        Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(l10n.waitingRoomNotActive))
                      else ...[
                        Text(l10n.waitingConnectionTitle,
                            style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: PatientTokens.navy)),
                        const SizedBox(height: 10),
                        _ConnectionTiles(
                            permissions: _permissionResult,
                            checking: _checkingPermissions,
                            online: widget.repo.connectivity?.isOffline != true,
                            onCheck: _testPermissions),
                        const SizedBox(height: 14),
                        // Pre-consultation documents (product owner,
                        // 2026-11-13): saved to Health Records under this
                        // consultation.
                        AfyaInfoCard(
                            icon: Icons.upload_file_rounded,
                            title: l10n.waitingRoomUploadTitle,
                            body: l10n.waitingRoomUploadBody),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                            onPressed: () => showModalBottomSheet<void>(
                                context: context,
                                isScrollControlled: true,
                                builder: (_) => PreConsultIntakeModal(
                                    doctorName: appointment.doctorDisplayName,
                                    appointmentId: appointment.id,
                                    repo: widget.repo)),
                            icon: const Icon(Icons.attach_file_rounded),
                            label: Text(l10n.waitingRoomUploadAction)),
                        const SizedBox(height: 14),
                        // Said once: the card above has the button now.
                        if (!state.doctorIsWaiting) ...[
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                                color: const Color(0xFFF0FDF4),
                                borderRadius: BorderRadius.circular(
                                    PatientTokens.cardRadius),
                                border:
                                    Border.all(color: const Color(0xFFA7F3D0))),
                            child: Row(children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: const BoxDecoration(
                                    color: Color(0xFF10B981),
                                    shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(l10n.waitingRoomVideoCallsYou,
                                          style: const TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w800,
                                              color: Color(0xFF065F46))),
                                      const SizedBox(height: 2),
                                      Text(l10n.waitingRoomVideoCallsYouDetail,
                                          style: const TextStyle(
                                              fontSize: 10,
                                              color: Color(0xFF047857))),
                                    ]),
                              ),
                            ]),
                          ),
                          const SizedBox(height: 14),
                          if (state.join != null)
                            _JoinGateNotice(join: state.join!, l10n: l10n),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed:
                                  joinIsOpen(state.join) ? _joinCall : null,
                              style: FilledButton.styleFrom(
                                  backgroundColor: PatientTokens.primary,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 13)),
                              icon: const Icon(Icons.videocam),
                              label: Text(l10n.waitingRoomJoinVideoCall),
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                        // The follow-up chat comes with every confirmed
                        // video consultation.
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _openingChat ? null : _openChat,
                            icon: _openingChat
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2))
                                : const Icon(Icons.chat_bubble_outline,
                                    size: 16),
                            label: Text(l10n.waitingRoomOpen24hChat),
                          ),
                        ),
                        const SizedBox(height: 14),
                        AfyaInfoCard(
                            icon: Icons.info_outline_rounded,
                            title: l10n.waitingKeepOpenTitle,
                            body: l10n.waitingKeepOpenBody),
                        const SizedBox(height: 14),
                        OutlinedButton.icon(
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: const Icon(Icons.call_end_rounded, size: 22),
                            label: Text(l10n.waitingLeave),
                            style: OutlinedButton.styleFrom(
                                foregroundColor: PatientTokens.urgentIcon,
                                side: const BorderSide(
                                    color: PatientTokens.urgentIcon,
                                    width: 1.5),
                                minimumSize: const Size.fromHeight(52),
                                shape: const StadiumBorder())),
                        const SizedBox(height: 18),
                        Center(
                          child: TextButton.icon(
                            onPressed: () => showGrievanceModal(
                              context,
                              appointmentId: widget.appointment.id,
                              doctorName: widget.appointment.doctorDisplayName,
                              repo: _grievanceRepo,
                            ),
                            icon: const Icon(Icons.report_problem_outlined,
                                size: 14, color: PatientTokens.danger),
                            label: Text(l10n.waitingRoomReportIssue,
                                style: const TextStyle(
                                    fontSize: 11, color: PatientTokens.danger)),
                          ),
                        ),
                      ],
                    ],
                  ));
                },
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The doctor is in the call: the one thing to do now, above everything else
/// (product owner, 2026-12-28).
class _DoctorIsWaiting extends StatelessWidget {
  const _DoctorIsWaiting({required this.doctorName, required this.onJoin});
  final String doctorName;
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Semantics(
        container: true,
        liveRegion: true,
        child: Container(
            key: const Key('doctor-is-waiting'),
            margin: const EdgeInsets.fromLTRB(18, 10, 18, 4),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: PatientTokens.primaryLight,
                borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
                border: Border.all(color: PatientTokens.primary, width: 1.5)),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    const CircleAvatar(
                        radius: 23,
                        backgroundColor: PatientTokens.primary,
                        child: Icon(Icons.videocam_rounded,
                            size: 26, color: Colors.white)),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(l.waitingDoctorInTitle,
                              style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: PatientTokens.navy)),
                          const SizedBox(height: 2),
                          Text(l.waitingDoctorInBody(doctorName),
                              style: const TextStyle(
                                  fontSize: 13.5,
                                  height: 1.35,
                                  color: PatientTokens.ink)),
                        ])),
                  ]),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                      onPressed: onJoin,
                      style: FilledButton.styleFrom(
                          backgroundColor: PatientTokens.primary,
                          padding: const EdgeInsets.symmetric(vertical: 13)),
                      icon: const Icon(Icons.videocam),
                      label: Text(l.waitingRoomJoinVideoCall)),
                ])));
  }
}

/// A consultation status in plain words. Covers every status the waiting
/// room can end on (bug audit F11: two of them showed raw codes such as
/// PREMATURE_TERMINATION).
String waitingRoomStatusLabel(AppLocalizations l10n, String status) =>
    switch (status) {
      'CONFIRMED' => l10n.apptStatusConfirmed,
      'WAITING' => l10n.apptStatusWaiting,
      'IN_CONSULTATION' => l10n.apptStatusInConsultation,
      'COMPLETED' => l10n.apptStatusCompleted,
      'CANCELLED' => l10n.apptStatusCancelled,
      'EXPIRED' => l10n.apptStatusExpired,
      'PREMATURE_TERMINATION' => l10n.appointmentStatusPrematureTermination,
      'DISPUTED' => l10n.appointmentStatusDisputed,
      _ => status,
    };

/// Camera, microphone and internet readiness (waiting-room design). Camera
/// and microphone show the real permission state once checked; tapping
/// either asks the system for both. Internet reflects the connectivity hint.
class _ConnectionTiles extends StatelessWidget {
  const _ConnectionTiles(
      {required this.permissions,
      required this.checking,
      required this.online,
      required this.onCheck});
  final Map<Permission, PermissionStatus>? permissions;
  final bool checking, online;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    Widget tile(IconData icon, String name, bool? ok, String state,
        {VoidCallback? onTap}) {
      final good = ok == true;
      final color = ok == null
          ? PatientTokens.navInactive
          : good
              ? PatientTokens.primary
              : PatientTokens.danger;
      return Expanded(
        child: Material(
          color: good ? const Color(0xFFF0FBF5) : PatientTokens.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                  color:
                      good ? const Color(0xFFBFE8D2) : PatientTokens.border)),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, size: 26, color: color),
                  if (ok != null) ...[
                    const SizedBox(width: 6),
                    Icon(
                        good ? Icons.check_circle_rounded : Icons.error_rounded,
                        size: 20,
                        color: color),
                  ],
                ]),
                const SizedBox(height: 6),
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: PatientTokens.navy)),
                Text(state,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12, color: PatientTokens.textSub)),
              ]),
            ),
          ),
        ),
      );
    }

    bool? granted(Permission p) => permissions?[p]?.isGranted;
    String label(bool? ok) => checking
        ? '…'
        : ok == null
            ? l.waitingTapToCheck
            : ok
                ? l.waitingReady
                : l.waitingNotAllowed;
    final cam = granted(Permission.camera),
        mic = granted(Permission.microphone);
    return IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        tile(Icons.videocam_outlined, l.waitingCamera, cam, label(cam),
            onTap: checking ? null : onCheck),
        const SizedBox(width: 8),
        tile(Icons.mic_none_rounded, l.waitingMicrophone, mic, label(mic),
            onTap: checking ? null : onCheck),
        const SizedBox(width: 8),
        tile(Icons.wifi_rounded, l.waitingInternet, online,
            online ? l.waitingConnected : l.waitingNoConnection),
      ]),
    );
  }
}

class _JoinGateNotice extends StatelessWidget {
  const _JoinGateNotice({required this.join, required this.l10n});
  final JoinEligibility join;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final gate = join.gate();
    if (gate == JoinGateState.open) return const SizedBox.shrink();
    final String text;
    switch (gate) {
      case JoinGateState.locked:
        text =
            '${l10n.waitingRoomOpensAt(formatEatDateTime(join.joinOpenAt))} · ${l10n.waitingRoomOpensIn(formatCountdown(join.untilOpen()))}';
      case JoinGateState.closed:
        text = l10n.waitingRoomWindowClosed;
      default:
        text = join.reason == 'NEEDS_REVIEW'
            ? l10n.waitingRoomNeedsReview
            : l10n.waitingRoomJoinUnavailable;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        key: const Key('join-gate-notice'),
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: PatientTokens.surface,
            borderRadius: BorderRadius.circular(PatientTokens.cardRadius),
            border: Border.all(color: PatientTokens.border)),
        child: Row(children: [
          const Icon(Icons.lock_clock, size: 18, color: PatientTokens.textSub),
          const SizedBox(width: 8),
          Expanded(
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700))),
        ]),
      ),
    );
  }
}
