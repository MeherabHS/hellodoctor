// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/time/server_clock.dart';
import '../../../core/widgets/appear.dart';
import '../../../core/network/chat_live.dart';
import '../../../core/network/screen_refresh.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/afya_widgets.dart';
import '../../../core/widgets/consultation_chat_day.dart';
import '../../../core/widgets/patient_widgets.dart';
import '../../../core/widgets/person_photo.dart';
import '../../../l10n/app_localizations.dart';
import '../booking/booking_repository.dart';
import '../directory/patient_directory_page.dart';
import '../home/home_cubit.dart';
import '../home/home_models.dart';
import '../modules/afya_module_widgets.dart';
import '../peer/peer_pages.dart';
import '../peer/peer_repository.dart';
import '../profile/family_profiles_cubit.dart';
import '../profile/profile_cubit.dart';
import 'chat_repository.dart';
import 'consultation_chat_page.dart';
import 'consultation_status_page.dart';
import '../../../core/widgets/empty_art.dart';
import '../../../core/widgets/unread_badge.dart';
import '../../../core/notifications/unread_chats.dart';

/// The Messages tab body. `context` must sit under `_SignedInRoot`'s
/// providers (it is called from `PatientShell.build`).
Widget buildPatientMessagesTab(BuildContext context, {bool active = true}) {
  final home = context.read<HomeCubit>().repo;
  final family = context.read<FamilyProfilesCubit>();
  final userId = context.read<ProfileCubit>().state.profile?.userId;
  return PatientChatListPage(
      active: active,
      repo: ChatRepository(home.api, connectivity: home.connectivity),
      peerRepo:
          PatientPeerRepository(home.api, connectivity: home.connectivity),
      familyProfilesCubit: family,
      myUserId: userId,
      onBook: (context) => Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => PatientDirectoryPage(
                  api: home.api,
                  cache: home.cache,
                  connectivity: home.connectivity!,
                  familyProfilesCubit: family,
                  initialModality: 'chat'))));
}

class PatientChatListPage extends StatefulWidget {
  const PatientChatListPage(
      {super.key,
      required this.repo,
      required this.familyProfilesCubit,
      required this.onBook,
      this.peerRepo,
      this.myUserId,
      this.active = true});
  final ChatRepository repo;

  /// False while the shell shows another tab (this one stays alive there).
  final bool active;

  /// Peer Navigator chats, listed with the doctor chats (they never close,
  /// so they always sit under Active).
  final PatientPeerRepository? peerRepo;
  final FamilyProfilesCubit familyProfilesCubit;
  final void Function(BuildContext) onBook;
  final String? myUserId;
  @override
  State<PatientChatListPage> createState() => _PatientChatListPageState();
}

class _PatientChatListPageState extends State<PatientChatListPage> {
  List<AppointmentSummaryDto> appointments = [];
  List<PeerChatSummaryDto> peerChats = [];
  bool loading = true, past = false, hasMore = false, loadingMore = false;
  int pageDepth = 1;
  String? error;

  /// When the server last gave this list; null while it is a saved copy.
  DateTime? _answered;
  late final ScreenRefresh _screenRefresh;
  late final LiveChatHook _live;
  int generation = 0;
  StreamSubscription<FamilyProfilesState>? profileSubscription;

  /// The consultation chat can no longer be messaged.
  bool chatWindowClosed(AppointmentSummaryDto a) =>
      a.chatLocked == true ||
      (a.chatExpiresAt?.isBefore(ServerClock.now()) ?? false);

  /// A finished consultation stays under Active for as long as the patient may
  /// still write in its chat (product owner, 2026-12-28).
  bool isPast(AppointmentSummaryDto a) =>
      const [
        'CANCELLED',
        'EXPIRED',
        'PREMATURE_TERMINATION',
        'DISPUTED',
      ].contains(a.status) ||
      (a.status == 'COMPLETED' && a.chatExpiresAt == null) ||
      chatWindowClosed(a);

  /// Which consultations have their place in Messages: every chat one; a video
  /// one once somebody wrote in its chat, or while it is open for questions
  /// after the call.
  bool _listed(AppointmentSummaryDto a) =>
      a.modality == 'CHAT' ||
      a.chatHasMessages ||
      _withMessages.contains(a.id) ||
      (const ['IN_CONSULTATION', 'COMPLETED'].contains(a.status) && !isPast(a));
  @override
  void initState() {
    super.initState();
    _showSaved();
    refresh();
    _screenRefresh = ScreenRefresh(refresh,
        interval: const Duration(seconds: 30),
        networkChanges: widget.repo.connectivity?.changes,
        hasError: () => error != null,
        enabled: () => widget.active && !past);
    // New messages update the list (unread state, order) at once.
    _live = LiveChatHook(
        wants: (nudge) => nudge.isResync || nudge.kind == 'CHAT',
        onNudge: () {
          unawaited(_screenRefresh.run().catchError((Object _) {}));
          unawaited(UnreadChats.current?.refresh());
        });
    String? profileId = widget.familyProfilesCubit.state.activeProfileId;
    profileSubscription = widget.familyProfilesCubit.stream.listen((s) {
      if (s.activeProfileId != profileId) {
        profileId = s.activeProfileId;
        setState(() {
          generation++;
          pageDepth = 1;
          hasMore = false;
          loadingMore = false;
          _showSaved();
        });
        refresh();
      }
    });
  }

  /// The active profile's chats as last seen, until the new answer comes in.
  void _showSaved() {
    final saved = widget.repo.savedConsultations(
        profileId: widget.familyProfilesCubit.state.activeProfileId);
    final active = widget.familyProfilesCubit.state.activeProfile;
    appointments = saved ?? [];
    _answered = null;
    peerChats = active == null || active.isSelf
        ? widget.peerRepo?.savedChats ?? []
        : [];
    loading = saved == null;
  }

  @override
  void didUpdateWidget(covariant PatientChatListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active == widget.active) return;
    // The shell keeps this tab alive; while another tab shows, it lets go of
    // the live socket and stops polling, and catches up when shown again.
    _live.setHeld(widget.active);
    if (widget.active) {
      unawaited(_screenRefresh.run().catchError((Object _) {}));
      _screenRefresh.reschedule();
    }
  }

  @override
  void dispose() {
    generation++;
    _live.dispose();
    _screenRefresh.dispose();
    profileSubscription?.cancel();
    super.dispose();
  }

  Future<void> refresh({bool older = false}) async {
    final version = ++generation;
    final profileId = widget.familyProfilesCubit.state.activeProfileId;
    final depth = older ? pageDepth + 1 : pageDepth;
    if (older) setState(() => loadingMore = true);
    try {
      final next = older
          ? List<AppointmentSummaryDto>.from(appointments)
          : <AppointmentSummaryDto>[];
      var more = false;
      for (var page = older ? pageDepth : 0; page < depth; page++) {
        final batch = await widget.repo
            .consultationPage(profileId: profileId, offset: page * 100);
        if (!mounted || version != generation) return;
        next.addAll(batch);
        more = batch.length == 100;
        if (!more) break;
      }
      final peers = await _peerChats();
      if (mounted && version == generation) {
        setState(() {
          peerChats = peers;
          appointments = next;
          _answered = DateTime.now();
          pageDepth = (next.length / 100).ceil().clamp(1, depth);
          hasMore = more;
          loadingMore = false;
          error = null;
          loading = false;
        });
      }
    } catch (_) {
      if (mounted && version == generation) {
        setState(() {
          loadingMore = false;
          error =
              'Unable to load consultations. Check your connection and retry.';
          loading = false;
        });
      }
    }
  }

  /// The account holder's peer chats; none while a dependant is active.
  /// A peer-chat failure never hides the doctor chats.
  Future<List<PeerChatSummaryDto>> _peerChats() async {
    final peer = widget.peerRepo;
    final active = widget.familyProfilesCubit.state.activeProfile;
    if (peer == null || (active != null && !active.isSelf)) return const [];
    try {
      return await peer.chats();
    } catch (_) {
      return peerChats;
    }
  }

  Future<void> _openPeer(PeerChatSummaryDto c) async {
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => PatientPeerChatPage(
                repo: widget.peerRepo!,
                familyProfilesCubit: context.read<FamilyProfilesCubit>(),
                bookingRepo: BookingRepository(widget.repo.api,
                    connectivity: widget.repo.connectivity),
                chatId: c.id,
                requestId: c.requestId,
                peerName: c.peerName,
                requestStatus: c.requestStatus,
                callClosed: c.callClosed,
                myUserId: widget.myUserId)));
    if (mounted) refresh();
  }

  /// The red number beside a chat, also said to screen readers.
  Widget _unreadBadge(AppLocalizations l, int count) => Semantics(
      label: count > 0 ? l.unreadMessages(count) : null,
      child: UnreadBadge(count));

  Widget _peerCard(AppLocalizations l, PeerChatSummaryDto c) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: AfyaCard(
          key: ValueKey('peer-chat-${c.id}'),
          onTap: () => _openPeer(c),
          padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
          child: Row(children: [
            PersonPhoto(
                api: widget.repo.api,
                path: peerRequestCounterpartPhotoPath(c.requestId),
                size: 46,
                fallback: AfyaInitialsAvatar(name: c.peerName, size: 46)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.peerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: PatientTokens.navy)),
                    if ((c.lastMessage ?? '').isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(c.lastMessage!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12.5, color: PatientTokens.ink)),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          StatusChip(peerStatusLabel(l, c.requestStatus)),
                          Text(l.messagesPeerSupport,
                              style: const TextStyle(
                                  fontSize: 11.5,
                                  color: PatientTokens.textSub)),
                        ]),
                  ]),
            ),
            _unreadBadge(l, c.unread),
            const Icon(Icons.chevron_right_rounded, color: PatientTokens.navy),
          ]),
        ),
      );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screenRefresh.attach(context);
  }

  String _statusLabel(AppLocalizations l, String status,
          {bool lapsed = false}) =>
      switch (status) {
        _ when lapsed => l.apptStatusLapsed,
        'CONFIRMED' => l.appointmentStatusConfirmed,
        'WAITING' => l.appointmentStatusWaiting,
        'IN_CONSULTATION' => l.appointmentStatusInConsultation,
        'COMPLETED' => l.appointmentStatusCompleted,
        'CANCELLED' => l.appointmentStatusCancelled,
        'EXPIRED' => l.appointmentStatusExpired,
        'DISPUTED' => l.appointmentStatusDisputed,
        'PREMATURE_TERMINATION' => l.appointmentStatusPrematureTermination,
        _ => status.replaceAll('_', ' ').toLowerCase(),
      };

  /// One tap opens the chat itself. A booking that was cancelled, or whose
  /// time passed unstarted, opens the page that says so.
  bool _hasChat(AppointmentSummaryDto a) =>
      !a.lapsed &&
      const ['CONFIRMED', 'WAITING', 'IN_CONSULTATION', 'COMPLETED']
          .contains(a.status);

  Future<void> _open(AppointmentSummaryDto a) async {
    final repo = BookingRepository(widget.repo.api,
        connectivity: widget.repo.connectivity);
    final answered = _answered;
    final current = error == null &&
        answered != null &&
        DateTime.now().difference(answered) < const Duration(minutes: 1);
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => _hasChat(a)
                ? ConsultationChatPage(
                    appointment: a,
                    isCurrent: current,
                    repo: repo,
                    familyProfilesCubit: widget.familyProfilesCubit,
                    myUserId: widget.myUserId)
                : ConsultationStatusPage(
                    appointment: a,
                    statusIsCurrent: current,
                    repo: repo,
                    familyProfilesCubit: widget.familyProfilesCubit,
                    myUserId: widget.myUserId)));
    if (mounted) refresh();
  }

  /// Messages inbox. There is no reference panel for this screen; the layout
  /// is derived from the reference's design language (title block, pill
  /// tabs, soft cards, pill call-to-action) and needs visual review.
  ///
  /// A card shows what the consultations endpoint returns (doctor, specialty
  /// and status) and how many of the doctor's messages wait to be read. It has
  /// no message preview or time because the API does not provide them.
  @override
  Widget build(BuildContext context) =>
      UnreadChatsBuilder(builder: (context, unread) => _page(context, unread));

  /// Video consultations with messages to read, listed although they are not
  /// chat consultations: the number on the bar must lead somewhere. They stay
  /// while this page is alive, so that one does not vanish once it was read.
  final _withMessages = <String>{};

  Widget _page(BuildContext context, UnreadChats? unread) {
    final l = AppLocalizations.of(context);
    int waiting(AppointmentSummaryDto a) => unread?.ofAppointment(a.id) ?? 0;
    for (final a in appointments) {
      if (a.modality != 'CHAT' && waiting(a) > 0) _withMessages.add(a.id);
    }
    final chats = appointments.where(_listed);
    final visible = chats.where((a) => isPast(a) == past).toList();
    final waitingInPast =
        chats.where(isPast).fold<int>(0, (n, a) => n + waiting(a));
    return Scaffold(
        backgroundColor: PatientTokens.bg,
        body: SafeArea(
            // The page slides behind the bar.
            bottom: false,
            child: RefreshIndicator(
                onRefresh: refresh,
                child: ListView(
                    padding: clearBottomBar(
                        context, const EdgeInsets.fromLTRB(20, 16, 20, 24)),
                    children: appearAll([
                      Text(l.navMessages,
                          style: const TextStyle(
                              fontSize: 24,
                              letterSpacing: -.3,
                              fontWeight: FontWeight.w800,
                              color: PatientTokens.text)),
                      const SizedBox(height: 2),
                      Text(l.messagesSubtitle,
                          style: const TextStyle(
                              fontSize: 13, color: PatientTokens.greetingSub)),
                      const SizedBox(height: 16),
                      AfyaSegmentedTabs(
                          expand: true,
                          labels: [
                            l.messagesTabActive,
                            waitingInPast > 0
                                ? '${l.messagesTabPast} ($waitingInPast)'
                                : l.messagesTabPast,
                          ],
                          selected: past ? 1 : 0,
                          onSelected: (i) {
                            setState(() => past = i == 1);
                            if (i == 0) unawaited(_screenRefresh.run());
                          }),
                      const SizedBox(height: 16),
                      if (loading)
                        const Padding(
                            padding: EdgeInsets.symmetric(vertical: 8),
                            child: Column(children: [
                              SkeletonBlock(height: 76),
                              SizedBox(height: 12),
                              SkeletonBlock(height: 76),
                            ])),
                      if (error != null)
                        InlineError(l.messagesLoadError, onRetry: refresh),
                      if (!loading &&
                          error == null &&
                          visible.isEmpty &&
                          (past || peerChats.isEmpty) &&
                          !hasMore)
                        AfyaUnavailableNote(
                            icon: Icons.chat_bubble_outline_rounded,
                            character: AfyaCharacter.doctor,
                            title: l.messagesEmptyTitle,
                            body: l.messagesEmptyBody),
                      if (!past)
                        for (final c in peerChats) _peerCard(l, c),
                      for (final a in visible)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: AfyaCard(
                            onTap: () => _open(a),
                            padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
                            child: Row(children: [
                              PersonPhoto(
                                  api: widget.repo.api,
                                  path: appointmentCounterpartPhotoPath(a.id),
                                  size: 46,
                                  fallback: AfyaInitialsAvatar(
                                      name: a.doctorDisplayName.replaceFirst(
                                          RegExp(r'^Dr\.?\s*'), ''),
                                      size: 46)),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(a.doctorDisplayName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w700,
                                              color: PatientTokens.navy)),
                                      const SizedBox(height: 2),
                                      Text(a.primarySpecialty,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 12.5,
                                              color: PatientTokens.ink)),
                                      const SizedBox(height: 2),
                                      Text(consultationChatTime(l, a.startTime),
                                          style: const TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                              color:
                                                  PatientTokens.primaryDark)),
                                      const SizedBox(height: 6),
                                      Wrap(
                                          spacing: 8,
                                          runSpacing: 4,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            // A chat whose window has closed
                                            // reads "Expired", whatever the
                                            // appointment status says.
                                            chatWindowClosed(a)
                                                ? StatusChip(
                                                    l.chatStatusExpired,
                                                    color:
                                                        const Color(0xFFF1F3F5),
                                                    textColor:
                                                        const Color(0xFF5B6B78))
                                                : StatusChip(_statusLabel(
                                                    l, a.status,
                                                    lapsed: a.lapsed)),
                                            Text(
                                                a.modality == 'CHAT'
                                                    ? l.messagesChatConsultation
                                                    : l
                                                        .messagesVideoConsultation,
                                                style: const TextStyle(
                                                    fontSize: 11.5,
                                                    color:
                                                        PatientTokens.textSub)),
                                          ]),
                                    ]),
                              ),
                              _unreadBadge(l, waiting(a)),
                              const Icon(Icons.chevron_right_rounded,
                                  color: PatientTokens.navy),
                            ]),
                          ),
                        ),
                      if (hasMore)
                        TextButton(
                            onPressed:
                                loadingMore ? null : () => refresh(older: true),
                            child: Text(loadingMore
                                ? l.messagesLoading
                                : l.messagesLoadMore)),
                      const SizedBox(height: 8),
                      AfyaPillButton(
                          label: l.messagesBookChat,
                          picture: 'bookchat',
                          onPressed: () => widget.onBook(context)),
                    ])))));
  }
}
