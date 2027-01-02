// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import '../../core/time/server_clock.dart';
import '../../core/widgets/care_splash.dart';
import '../../core/widgets/hold_to_confirm.dart';
import '../../core/theme/care_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/legal/care_legal_page.dart';
import '../../core/l10n/doctor_locale.dart';
import '../../core/theme/care_theme.dart';
import '../../core/widgets/appearance_switch.dart';
import '../../core/widgets/afya_auth_widgets.dart';
import '../../core/widgets/motion.dart';
import '../../core/widgets/nav_icons.dart';
import '../../core/widgets/pill_bottom_nav.dart';
import '../../core/widgets/ready_artwork.dart';
import '../../core/cache/saved_content.dart';
import '../../core/device/light_mode.dart';
import '../home/first_pages.dart';
import '../auth/auth_cubit.dart';
import '../home/home_pages.dart' show BoardActionRow;
import '../../core/network/api_client.dart';
import '../../core/media/first_photo.dart';
import '../../core/widgets/person_photo.dart';
import '../../core/network/keep_fresh.dart';
import '../../core/notifications/battery_optimization.dart';
import '../../core/notifications/local_notification_service.dart';
import '../../core/notifications/unread_chats.dart';
import '../../core/notifications/background_sync_worker.dart';
import '../../core/notifications/push_notification_service.dart';
import '../notifications/notification_cubit.dart';
import '../notifications/notification_repository.dart';
import '../onboarding/peer_onboarding_page.dart';
import 'peer_chats.dart';
import 'peer_notifications.dart';
import 'peer_profile_photo.dart';
import 'peer_questions.dart';
import 'peer_repository.dart';
import 'peer_requests.dart';
import 'peer_schedule.dart';
import 'peer_ui.dart';

export 'peer_chats.dart';
export 'peer_notifications.dart';
export 'peer_questions.dart';
export 'peer_requests.dart';
export 'peer_schedule.dart';

/// Peer Navigator side of the Care app, built to the Care-app peer
/// references in `docs/design/peer-navigator/care-app/` (Home, Support
/// Requests, Request Details, Schedule & Availability, Chats, Chat, Profile,
/// Notifications) and backed by the Peer Navigator API. A peer sees a patient
/// only as "Amina M.", an age band and the topic they wrote.

// ---------------------------------------------------------------------------
// Entry: approval gate, then the shell
// ---------------------------------------------------------------------------

/// Signed-in Peer Navigator: shows the approval state until an Admin
/// approves the account, then the five tabs.
class PeerApp extends StatefulWidget {
  const PeerApp(
      {super.key,
      required this.repo,
      this.notifications,
      this.onboardingStore});
  final PeerRepository repo;

  /// Where the per-account onboarding flag lives; without it (tests, design
  /// previews) no onboarding is shown.
  final TokenStore? onboardingStore;

  /// The own-inbox notifications (defaults to the shared repository).
  final NotificationRepository? notifications;
  @override
  State<PeerApp> createState() => _PeerAppState();
}

class _PeerAppState extends State<PeerApp> {
  /// The server's answer; until it is here, what an approved account's phone
  /// kept of the last one, so that the app does not open on an empty page.
  PeerProfile? _profile;
  Object? _error;
  late final NotificationRepository _notifications =
      widget.notifications ?? NotificationRepository(widget.repo.api);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  void _reload() {
    setState(() => _profile = _error = null);
    unawaited(_load());
  }

  Future<void> _load() async {
    var answered = false;
    unawaited(widget.repo.savedProfile().then((saved) {
      if (mounted && !answered && (saved?.approved ?? false)) {
        setState(() => _profile = saved);
      }
    }));
    try {
      final profile = await widget.repo.profile();
      answered = true;
      if (mounted) setState(() => _profile = profile);
      unawaited(_sendFirstPhoto());
    } catch (e) {
      answered = true;
      if (!mounted) return;
      // Without a connection the saved pages stay, as they do for Doctors. A
      // refusal closes them.
      final status = e is ApiException ? e.status : null;
      final refused = status != null && status >= 400 && status < 500;
      if (_profile == null || refused) {
        setState(() {
          _profile = null;
          _error = e;
        });
      }
    }
  }

  /// The picture chosen while signing up, also while the account is reviewed.
  Future<void> _sendFirstPhoto() async {
    await FirstPhoto.current?.send(ownPeerPhotoPath,
        existing: widget.repo.photo, upload: widget.repo.uploadPhoto);
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    if (profile == null) {
      final error = _error;
      return error == null
          ? const CareSplash(restoring: false)
          : _Message(
              icon: Icons.cloud_off_outlined,
              title: 'Unable to load your account',
              body: peerErrorText(error),
              action: 'Retry',
              onAction: _reload);
    }
    if (!profile.approved) {
      return _ApprovalGate(profile: profile, onRefresh: _reload);
    }
    final shell = PeerShell(
        repo: widget.repo, profile: profile, notifications: _notifications);
    final store = widget.onboardingStore;
    // Once per approved Peer Navigator account on this phone
    // (product-owner instruction, 2026-11-20).
    return store == null
        ? shell
        : PeerOnboardingGate(
            store: store,
            account: profile.id.isEmpty ? null : profile.id,
            child: shell);
  }
}

class _ApprovalGate extends StatelessWidget {
  const _ApprovalGate({required this.profile, required this.onRefresh});
  final PeerProfile profile;
  final VoidCallback onRefresh;
  @override
  Widget build(BuildContext context) {
    final (title, body) = switch (profile.approvalStatus) {
      'REJECTED' => (
          'Application not approved',
          profile.approvalNote ??
              'Your Peer Navigator application was not approved.'
        ),
      'SUSPENDED' => (
          'Account paused',
          profile.approvalNote ??
              'Your Peer Navigator account is paused. Contact AfyaMkononi support.'
        ),
      _ => (
          'Application under review',
          'Thank you for registering as a Peer Navigator. An AfyaMkononi Admin '
              'will review your application. You can start supporting people '
              'once it is approved.'
        ),
    };
    return _Message(
        icon: profile.approvalStatus == 'PENDING'
            ? Icons.hourglass_top_rounded
            : Icons.info_outline,
        title: title,
        body: body,
        action: 'Refresh status',
        onAction: onRefresh,
        secondary: 'Sign out',
        onSecondary: () => context.read<AuthCubit>().logout());
  }
}

class _Message extends StatelessWidget {
  const _Message(
      {required this.icon,
      required this.title,
      required this.body,
      required this.action,
      required this.onAction,
      this.secondary,
      this.onSecondary});
  final IconData icon;
  final String title, body, action;
  final VoidCallback onAction;
  final String? secondary;
  final VoidCallback? onSecondary;
  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: context.care.screen,
      body: SafeArea(
          child: Center(
              child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Appear(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const AfyaLogoMark(size: 58),
                    const SizedBox(height: 22),
                    Icon(icon, size: 42, color: context.care.peerGreenInk),
                    const SizedBox(height: 12),
                    Text(title,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            color: context.care.navy)),
                    const SizedBox(height: 8),
                    Text(body,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 14.5,
                            height: 1.45,
                            color: context.care.grey)),
                    const SizedBox(height: 22),
                    AfyaPrimaryButton(label: action, onPressed: onAction),
                    if (secondary != null)
                      TextButton(
                          onPressed: onSecondary, child: Text(secondary!)),
                  ]))))));
}

// ---------------------------------------------------------------------------
// Shell
// ---------------------------------------------------------------------------

class PeerShell extends StatefulWidget {
  const PeerShell(
      {super.key,
      required this.repo,
      required this.profile,
      required this.notifications});
  final PeerRepository repo;
  final PeerProfile profile;
  final NotificationRepository notifications;
  @override
  State<PeerShell> createState() => _PeerShellState();
}

class _PeerShellState extends State<PeerShell> {
  int tab = 0;

  /// Phone notifications for Peer Navigators, delivered as for doctors: a
  /// one-minute poll that shows each new item on the phone, the background
  /// sync worker, and push registration (bug audit Care H4: peers only had
  /// the in-app list, so a new request or message never reached the phone).
  late final NotificationCubit _alerts = NotificationCubit(widget.notifications)
    ..load()
    ..startPolling(interval: const Duration(minutes: 1));
  PushNotificationService? _push;

  /// The number on Chats.
  late final _unread =
      UnreadChats([() async => unreadPeerChats(await widget.repo.chats())]);
  late final StreamSubscription<void> _messageNotices;

  @override
  void initState() {
    super.initState();
    _alerts; // starts the poll now
    // Every new message also makes a notice.
    _messageNotices = _alerts.stream
        .map((s) => s.items
            .where((n) => n.type == 'NEW_CHAT_MESSAGE')
            .map((n) => n.id)
            .firstOrNull)
        .distinct()
        .listen((_) => unawaited(_unread.refresh()));
    WidgetsBinding.instance.addPostFrameCallback((_) => _makeReady());
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        // The Care app's max-importance channels, for peers too.
        await LocalNotificationService.init();
        if (mounted) {
          await BatteryOptimization.ensureReady(context,
              requestPermission: LocalNotificationService.requestPermission);
        }
      } catch (_) {/* best effort; the Home banner remains */}
      // Each step on its own: one failing must not stop the others.
      unawaited(cancelBackgroundSync());
      if (!mounted) return;
      try {
        _push = PushNotificationService(
            repository: widget.notifications,
            onNotificationReceived: _alerts.load);
        await _push!.initialize();
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    unawaited(_messageNotices.cancel());
    _unread.dispose();
    unawaited(_alerts.close());
    unawaited(_push?.dispose());
    super.dispose();
  }

  /// Gets the other pages ready once Home itself is on screen.
  Future<void> _makeReady() async {
    if (!mounted) return;
    _unread.start();
    // A weak phone keeps its memory free; there each page unpacks its own.
    if (!LightMode.on) {
      await readyArtwork(context,
          folders: const ['assets/peer/'],
          dark: Theme.of(context).brightness == Brightness.dark);
    }
    if (!mounted || !SavedContent.keeps) return;
    await preparePeerPages(widget.repo, still: () => mounted);
  }

  /// Bumped to make the Schedule tab open on "Create Slots" or "My Schedule".
  int scheduleMode = 0, scheduleVersion = 0;
  static const _items = <(NavIcon, String)>[
    (NavIcon.home, 'Home'),
    (NavIcon.requests, 'Requests'),
    (NavIcon.appointments, 'Schedule'),
    (NavIcon.chats, 'Chats'),
    (NavIcon.profile, 'Profile'),
  ];

  final _seen = PeerSeen();

  void go(int i) => setState(() => tab = i);
  void openSchedule(int mode) => setState(() {
        tab = 2;
        scheduleMode = mode;
        scheduleVersion++;
      });

  Future<void> openNotifications() =>
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => PeerNotificationsPage(
              repo: widget.repo, notifications: widget.notifications)));

  @override
  Widget build(BuildContext context) {
    final pages = [
      PeerHomeTab(
          repo: widget.repo,
          profile: widget.profile,
          notifications: widget.notifications,
          onOpenTab: go,
          onOpenSchedule: openSchedule,
          onOpenNotifications: openNotifications),
      PeerRequestsTab(
          repo: widget.repo, onSetAvailability: () => openSchedule(0)),
      PeerScheduleTab(
          key: ValueKey('schedule-$scheduleVersion'),
          repo: widget.repo,
          initialMode: scheduleMode),
      PeerChatsTab(repo: widget.repo, onViewRequests: () => go(1), seen: _seen),
      PeerProfileTab(
          repo: widget.repo,
          profile: widget.profile,
          onManageSlots: () => openSchedule(1)),
    ];
    return Scaffold(
        backgroundColor: context.care.screen,
        // The glass nav bar shows the page scrolling under it.
        extendBody: true,
        body: SafeArea(bottom: false, child: pages[tab]),
        bottomNavigationBar: SafeArea(
            top: false,
            child: ValueListenableBuilder(
                valueListenable: _unread,
                builder: (context, _, __) => PillBottomNav(
                        items: [
                          for (final item in _items)
                            PillNavItem(item.$1, item.$2,
                                unread: item.$1 == NavIcon.chats
                                    ? _unread.total
                                    : 0,
                                key: ValueKey('peer-tab-${item.$2}')),
                        ],
                        selected: tab,
                        onSelected: go,
                        activeColor: context.care.peerGreenInk,
                        activeFill: context.care.mint.withValues(alpha: .6),
                        inactiveColor: context.care.navy))));
  }
}

// ---------------------------------------------------------------------------
// Home (reference 01)
// ---------------------------------------------------------------------------

class PeerHomeTab extends StatefulWidget {
  const PeerHomeTab(
      {super.key,
      required this.repo,
      required this.profile,
      required this.notifications,
      required this.onOpenTab,
      required this.onOpenSchedule,
      required this.onOpenNotifications});
  final PeerRepository repo;
  final PeerProfile profile;
  final NotificationRepository notifications;
  final ValueChanged<int> onOpenTab;
  final ValueChanged<int> onOpenSchedule;
  final Future<void> Function() onOpenNotifications;
  @override
  State<PeerHomeTab> createState() => _PeerHomeTabState();
}

class _PeerHomeTabState extends State<PeerHomeTab> {
  late Future<(List<PeerInboxItem>, List<PeerChatSummary>)> _load = _fetch();
  int _unreadNotices = 0;

  /// Open questions waiting for a Peer Navigator; null until known.
  late int? _waiting = widget.repo.savedQuestions('OPEN')?.length;

  @override
  void initState() {
    super.initState();
    _loadUnread();
    _loadWaiting();
  }

  Future<void> _loadWaiting() async {
    try {
      final n = (await widget.repo.questions('OPEN')).length;
      if (mounted) setState(() => _waiting = n);
    } catch (_) {/* the card simply shows no count */}
  }

  Future<void> _openQuestions() async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PeerQuestionsPage(repo: widget.repo)));
    _loadWaiting();
  }

  Future<void> _loadUnread() async {
    try {
      final n = await widget.notifications.unreadCount();
      if (mounted) setState(() => _unreadNotices = n);
    } catch (_) {/* the bell simply shows no dot */}
  }

  /// Both at once: one after the other took twice as long.
  Future<(List<PeerInboxItem>, List<PeerChatSummary>)> _fetch() async {
    final both = await Future.wait<Object>(
        [widget.repo.requests(), widget.repo.chats()]);
    return (both[0] as List<PeerInboxItem>, both[1] as List<PeerChatSummary>);
  }

  /// The counts as last seen on this phone.
  (List<PeerInboxItem>, List<PeerChatSummary>)? get _saved {
    final requests = widget.repo.savedRequests, chats = widget.repo.savedChats;
    return requests == null || chats == null ? null : (requests, chats);
  }

  /// Brings the open page up to date; a failure leaves it as it is.
  Future<void> _refreshQuietly() async {
    _loadUnread();
    _loadWaiting();
    try {
      final data = await _fetch();
      if (mounted) {
        setState(() {
          _load = peerFresh(data);
        });
      }
    } catch (_) {/* the next time */}
  }

  Future<void> _refresh() async {
    setState(() {
      _load = _fetch();
    });
    _loadUnread();
    _loadWaiting();
    await _load;
  }

  @override
  Widget build(BuildContext context) {
    final first = widget.profile.fullName.split(' ').first;
    return KeepFresh(
        refresh: _refreshQuietly,
        child: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(padding: peerTabEnd(context), children: [
              // Brand bar: logo, bell with unread dot, initials.
              Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
                  child: Row(children: [
                    const AfyaLogoMark(size: 44),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text('AfyaMkononi',
                            style: TextStyle(
                                fontSize: 25,
                                fontWeight: FontWeight.w800,
                                color: context.care.navy))),
                    IconButton(
                        key: const ValueKey('peer-bell'),
                        tooltip: 'Notifications',
                        onPressed: () async {
                          await widget.onOpenNotifications();
                          _loadUnread();
                        },
                        icon: Stack(clipBehavior: Clip.none, children: [
                          Icon(Icons.notifications_none_rounded,
                              size: 30, color: context.care.navy),
                          if (_unreadNotices > 0)
                            Positioned(
                                right: 0,
                                top: 0,
                                child: Container(
                                    key: const ValueKey('peer-bell-dot'),
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                        color: const Color(0xFF16A34A),
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                            color: context.care.surface,
                                            width: 1.5)))),
                        ])),
                    const SizedBox(width: 6),
                    PeerOwnPhoto(
                        repo: widget.repo,
                        size: 46,
                        fallback: CircleAvatar(
                            radius: 23,
                            backgroundColor: context.care.peerGreen,
                            child: Text(peerInitials(widget.profile.fullName),
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 16)))),
                  ])),
              // Welcome hero with the three-friends illustration.
              Appear(
                  child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
                      child: Container(
                          height: 168,
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(26),
                              gradient: LinearGradient(colors: [
                                context.care.pick(const Color(0xFFE9F7EE),
                                    CareDark.highlightSoft),
                                context.care.pick(
                                    const Color(0xFFDDF3E5), CareDark.highlight)
                              ])),
                          child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                    flex: 11,
                                    child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            20, 18, 4, 14),
                                        child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              FittedBox(
                                                  key: const ValueKey(
                                                      'peer-home-welcome'),
                                                  fit: BoxFit.scaleDown,
                                                  alignment:
                                                      Alignment.centerLeft,
                                                  child: Text(
                                                      'Welcome,\n$first 👋',
                                                      style: TextStyle(
                                                          fontSize: 23,
                                                          height: 1.2,
                                                          fontWeight:
                                                              FontWeight.w800,
                                                          color: context
                                                              .care.navy))),
                                              const SizedBox(height: 8),
                                              Container(
                                                  width: 34,
                                                  height: 4,
                                                  decoration: BoxDecoration(
                                                      color: const Color(
                                                          0xFF14AD5D),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              2))),
                                              const SizedBox(height: 8),
                                              Text(
                                                  'Thank you for supporting others on their health journey.',
                                                  maxLines: 3,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                      fontSize: 12.5,
                                                      height: 1.4,
                                                      color:
                                                          context.care.grey)),
                                            ]))),
                                Expanded(
                                    flex: 9,
                                    child: Image.asset(
                                        context.care.illustration(
                                            'assets/peer/hero_people.webp'),
                                        fit: BoxFit.cover,
                                        alignment: Alignment.centerLeft)),
                              ])))),
              PeerLoader<(List<PeerInboxItem>, List<PeerChatSummary>)>(
                  future: _load,
                  // Pull to refresh shows its own progress, and the counts only
                  // open a tab, so they stay and roll to their new values.
                  keepShown: true,
                  last: _saved,
                  onRetry: () => setState(() {
                        _load = _fetch();
                      }),
                  builder: (data) {
                    final (requests, chats) = data;
                    final now = ServerClock.now();
                    final pending = requests.where((r) => r.isPending);
                    final today = requests.where((r) =>
                        r.status == 'ACCEPTED' && peerSameDay(r.start, now));
                    final unread = chats.fold<int>(0, (n, c) => n + c.unread);
                    Widget kpi(
                            IconData icon, int value, String label, int tab) =>
                        Expanded(
                            child: Appear(
                                index: tab - 1,
                                child: PeerCard(
                                    key: ValueKey('peer-kpi-$tab'),
                                    wave: true,
                                    padding:
                                        const EdgeInsets.fromLTRB(6, 16, 6, 18),
                                    onTap: () => widget.onOpenTab(tab),
                                    child: Column(children: [
                                      Container(
                                          width: 52,
                                          height: 48,
                                          decoration: BoxDecoration(
                                              color: context.care.mint,
                                              borderRadius:
                                                  BorderRadius.circular(14)),
                                          child: Icon(icon,
                                              size: 26,
                                              color:
                                                  context.care.peerGreenInk)),
                                      const SizedBox(height: 10),
                                      RollingNumber(value,
                                          style: TextStyle(
                                              fontSize: 32,
                                              height: 1.1,
                                              fontWeight: FontWeight.w800,
                                              color: context.care.navy)),
                                      const SizedBox(height: 4),
                                      Text(label,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                              fontSize: 13.5,
                                              height: 1.25,
                                              color: context.care.grey)),
                                    ]))));
                    return Padding(
                        padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
                        child: IntrinsicHeight(
                            child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                              kpi(Icons.mail_outline_rounded, pending.length,
                                  'Pending\nRequests', 1),
                              const SizedBox(width: 10),
                              kpi(Icons.calendar_today_outlined, today.length,
                                  'Accepted\nSessions\nToday', 2),
                              const SizedBox(width: 10),
                              kpi(Icons.chat_bubble_outline_rounded, unread,
                                  'Unread\nChats', 3),
                            ])));
                  }),
              // Mission card.
              Appear(
                  index: 2,
                  child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 18, 14, 0),
                      child: PeerCard(
                          color: context.care.pick(
                              const Color(0xFFE8F7EE), CareDark.highlightSoft),
                          wave: true,
                          padding: const EdgeInsets.fromLTRB(14, 16, 16, 18),
                          child: IntrinsicHeight(
                              child: Row(children: [
                            Image.asset('assets/peer/mission_people.webp',
                                width: 62, fit: BoxFit.contain),
                            const SizedBox(width: 10),
                            VerticalDivider(
                                width: 1,
                                thickness: 1.2,
                                color: context.care.mintLine),
                            const SizedBox(width: 14),
                            Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Text('Support. Guide. Connect. Follow Up.',
                                      style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w800,
                                          color: context.care.navy)),
                                  const SizedBox(height: 6),
                                  Text(
                                      'Be a trusted peer, share experiences, and help others stay on their health journey.',
                                      style: TextStyle(
                                          fontSize: 12.5,
                                          height: 1.4,
                                          color: context.care.grey)),
                                ])),
                          ]))))),
              Appear(
                  index: 3,
                  child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 24, 18, 12),
                      child: Text('Quick Actions',
                          style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                              color: context.care.navy)))),
              Builder(builder: (context) {
                const labels = [
                  'Manage\nAvailability',
                  'Create\nSupport Slots'
                ];
                final tiles = _QuickAction.layout(context, labels);
                return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: IntrinsicHeight(
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                          Expanded(
                              child: Appear(
                                  index: 4,
                                  child: _QuickAction(
                                      key: const ValueKey(
                                          'peer-quick-availability'),
                                      icon: Icons.event_available_outlined,
                                      label: labels[0],
                                      chevron: tiles.chevron,
                                      fit: tiles.fit,
                                      onTap: () => widget.onOpenSchedule(1)))),
                          const SizedBox(width: 10),
                          Expanded(
                              child: Appear(
                                  index: 5,
                                  child: _QuickAction(
                                      key: const ValueKey('peer-quick-slots'),
                                      icon: Icons.add_circle_outline_rounded,
                                      label: labels[1],
                                      chevron: tiles.chevron,
                                      fit: tiles.fit,
                                      onTap: () => widget.onOpenSchedule(0)))),
                        ])));
              }),
              // The same row as on the doctors' Home.
              Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: BoardActionRow(
                      key: const ValueKey('peer-open-questions'),
                      index: 6,
                      icon: Icons.question_answer_outlined,
                      title: 'Open questions',
                      subtitle: switch (_waiting) {
                        null => 'Answer anonymous community questions',
                        0 => 'No unanswered questions',
                        final n => '$n unanswered',
                      },
                      onTap: _openQuestions)),
            ])));
  }
}

class _QuickAction extends StatelessWidget {
  const _QuickAction(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap,
      this.chevron = true,
      this.fit = 1.0});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool chevron;
  final double fit;

  /// The pair of tiles decides together (same chevron, same size): the
  /// longest word of any label must fit its line whole. On narrow phones the
  /// decorative chevron goes first, then the text shrinks (tiles stay
  /// tappable either way).
  static ({bool chevron, double fit}) layout(
      BuildContext context, List<String> labels) {
    final style = _style(context);
    var longest = 0.0;
    for (final word in labels.expand((l) => l.split(RegExp(r'\s+')))) {
      final painter = TextPainter(
          text: TextSpan(text: word, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1)
        ..layout();
      if (painter.width > longest) longest = painter.width;
      painter.dispose();
    }
    // 14 px page padding each side and a 10 px gap between the tiles;
    // inside: 24 px padding, 34 px icon + 10 px gap, 6 px gap + 30 px chevron.
    final room = (MediaQuery.sizeOf(context).width - 38) / 2 - 104;
    final chevron = longest <= room;
    final space = chevron ? room : room + 36;
    return (
      chevron: chevron,
      fit: longest > space ? (space / longest).clamp(0.8, 1.0) : 1.0
    );
  }

  static TextStyle _style(BuildContext context) =>
      DefaultTextStyle.of(context).style.merge(TextStyle(
          fontSize: 15,
          height: 1.25,
          fontWeight: FontWeight.w700,
          color: context.care.navy));

  @override
  Widget build(BuildContext context) => PeerCard(
      wave: true,
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(14, 18, 10, 18),
      child: Row(children: [
        Icon(icon, size: 34, color: context.care.peerGreenInk),
        const SizedBox(width: 10),
        Expanded(
            child: Text(label,
                style: _style(context).copyWith(fontSize: 15 * fit))),
        if (chevron) ...[
          const SizedBox(width: 6),
          Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                  color: context.care.mint, shape: BoxShape.circle),
              child: Icon(Icons.chevron_right_rounded,
                  size: 22, color: context.care.navy)),
        ],
      ]));
}

// ---------------------------------------------------------------------------
// Profile (reference 07)
// ---------------------------------------------------------------------------

class PeerProfileTab extends StatefulWidget {
  const PeerProfileTab(
      {super.key,
      required this.repo,
      required this.profile,
      required this.onManageSlots});
  final PeerRepository repo;
  final PeerProfile profile;
  final VoidCallback onManageSlots;
  @override
  State<PeerProfileTab> createState() => _PeerProfileTabState();
}

class _PeerProfileTabState extends State<PeerProfileTab> {
  late PeerProfile p = widget.profile;

  @override
  void didUpdateWidget(PeerProfileTab old) {
    super.didUpdateWidget(old);
    // The app opened with the saved profile, and the server's is here now.
    if (!identical(old.profile, widget.profile)) p = widget.profile;
  }

  /// Edits one field in a dialog and saves it.
  Future<void> _edit(
      {required String title,
      required String initial,
      required int maxLength,
      int lines = 1,
      String? requiredMessage,
      required Future<PeerProfile> Function(String value) save}) async {
    final value = await peerPromptText(context,
        title: title,
        initial: initial,
        maxLength: maxLength,
        lines: lines,
        fieldKey: const ValueKey('peer-profile-edit-field'));
    if (value == null) return;
    if (requiredMessage != null && value.trim().length < 2) {
      if (mounted) peerToast(context, requiredMessage);
      return;
    }
    try {
      final updated = await save(value.trim());
      if (mounted) setState(() => p = updated);
    } catch (e) {
      if (mounted) peerToast(context, peerErrorText(e));
    }
  }

  /// Peers serve Kisumu or Nairobi only, so the county is picked, not typed.
  Future<void> _editCounty() async {
    final value = await showDialog<String>(
        context: context,
        builder: (c) =>
            SimpleDialog(title: const Text('Location (county)'), children: [
              RadioGroup<String>(
                  groupValue: p.county,
                  onChanged: (v) => Navigator.pop(c, v),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final county in peerCounties)
                      RadioListTile<String>(
                          key: ValueKey('peer-county-$county'),
                          value: county,
                          activeColor: context.care.peerGreen,
                          title: Text(county)),
                  ])),
            ]));
    if (value == null || value == p.county) return;
    try {
      final updated = await widget.repo.updateProfile(county: value);
      if (mounted) setState(() => p = updated);
    } catch (e) {
      if (mounted) peerToast(context, peerErrorText(e));
    }
  }

  void _openLegal() {
    final route =
        MaterialPageRoute(builder: (_) => const CareLegalPage(peer: true));
    Navigator.of(context).push(route);
  }

  Widget _row(int index,
          {required Key key,
          required IconData icon,
          required String title,
          required String value,
          Widget? trailing,
          VoidCallback? onTap,
          Color color = Colors.white}) =>
      Appear(
          index: index,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: PeerCard(
                  key: key,
                  color: color,
                  radius: 20,
                  onTap: onTap,
                  padding: const EdgeInsets.fromLTRB(14, 16, 14, 16),
                  child: Row(children: [
                    Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                            color: color == Colors.white
                                ? context.care.mintSoft
                                : context.care.mint,
                            borderRadius: BorderRadius.circular(14)),
                        child: Icon(icon,
                            size: 26, color: context.care.peerGreenInk)),
                    const SizedBox(width: 14),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(title,
                              style: TextStyle(
                                  fontSize: 16.5,
                                  fontWeight: FontWeight.w800,
                                  color: context.care.navy)),
                          const SizedBox(height: 3),
                          Text(value,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 14, color: context.care.grey)),
                        ])),
                    if (trailing != null) trailing,
                  ]))));

  Widget _pillButton(String label, IconData icon, VoidCallback onTap,
          {Key? key}) =>
      OutlinedButton.icon(
          key: key,
          style: OutlinedButton.styleFrom(
              foregroundColor: context.care.peerGreenInk,
              backgroundColor: context.care.surface,
              side: BorderSide(color: context.care.peerGreenInk, width: 1.3),
              shape: const StadiumBorder(),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              textStyle: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800)),
          onPressed: onTap,
          icon: Icon(icon, size: 19),
          label: Text(label));

  @override
  Widget build(BuildContext context) =>
      ListView(padding: peerTabEnd(context), children: [
        const PeerHeader(
            title: 'My Profile',
            subtitle: 'View and manage your peer navigator profile'),
        Appear(
            child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: PeerCard(
                    color: context.care
                        .pick(const Color(0xFFEAF7EF), CareDark.highlightSoft),
                    wave: true,
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
                    child: Row(children: [
                      PeerProfilePhotoPicker(
                          repo: widget.repo,
                          size: 72,
                          fallback: Container(
                              width: 72,
                              height: 72,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                  color: context.care.pick(
                                      const Color(0xFFD6F1E1),
                                      CareDark.highlight),
                                  shape: BoxShape.circle),
                              child: Text(peerInitials(p.fullName),
                                  style: TextStyle(
                                      fontSize: 27,
                                      fontWeight: FontWeight.w800,
                                      color: context.care.peerGreenInk)))),
                      const SizedBox(width: 16),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(p.fullName,
                                style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    color: context.care.navy)),
                            const SizedBox(height: 2),
                            Text('Peer Navigator',
                                style: TextStyle(
                                    fontSize: 15, color: context.care.grey)),
                            const SizedBox(height: 8),
                            const PeerStatusPill('ACCEPTED', label: 'Approved'),
                          ])),
                    ])))),
        _row(1,
            key: const ValueKey('peer-profile-location'),
            icon: Icons.location_on_outlined,
            title: 'Location',
            value: p.county,
            trailing:
                Icon(Icons.chevron_right_rounded, color: context.care.navy),
            onTap: _editCounty),
        _row(2,
            key: const ValueKey('peer-profile-organization'),
            icon: Icons.apartment_rounded,
            title: 'Facility / Organization',
            value: p.organization ?? 'Not set',
            trailing:
                Icon(Icons.chevron_right_rounded, color: context.care.navy),
            onTap: () => _edit(
                title: 'Facility / Organization',
                initial: p.organization ?? '',
                maxLength: 150,
                // Required since 2026-12-05: it can be changed, not cleared.
                requiredMessage: 'Enter your facility or organization.',
                save: (v) => widget.repo.updateProfile(organization: v))),
        _row(3,
            key: const ValueKey('peer-profile-about'),
            icon: Icons.person_outline_rounded,
            title: 'About You',
            value: (p.bio ?? '').trim().isEmpty ? 'Not set' : p.bio!,
            trailing: _pillButton(
                'Edit',
                Icons.edit_outlined,
                key: const ValueKey('peer-profile-edit-about'),
                () => _edit(
                    title: 'About you (shown to patients)',
                    initial: p.bio ?? '',
                    maxLength: 500,
                    lines: 4,
                    save: (v) => widget.repo.updateProfile(bio: v)))),
        _row(4,
            key: const ValueKey('peer-profile-availability'),
            icon: Icons.calendar_month_outlined,
            title: 'Availability',
            value: 'Create and manage your support slots.',
            color: context.care.pick(const Color(0xFFEDF8F1), CareDark.subtle),
            trailing: _pillButton(
                'Manage Slots',
                Icons.event_note_outlined,
                key: const ValueKey('peer-profile-manage-slots'),
                widget.onManageSlots)),
        _row(5,
            key: const ValueKey('peer-profile-legal'),
            icon: Icons.policy_outlined,
            title: 'Legal, privacy & account',
            value: 'Privacy policy, terms, delete account',
            trailing:
                Icon(Icons.chevron_right_rounded, color: context.care.navy),
            onTap: _openLegal),
        if (careDarkModeEnabled)
          _row(6,
              key: const ValueKey('peer-profile-appearance'),
              icon: Icons.contrast,
              title: doctorL10n(context).appearanceTitle,
              value: appearanceSummary(context),
              trailing: const AppearanceSwitch()),
        Appear(
            index: 7,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Pressable(
                    child: Material(
                        color: context.care.redSoft,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                            side: BorderSide(
                                color: context.care.pick(
                                    const Color(0xFFF3B7B7),
                                    const Color(0x66F47C7C)))),
                        child: InkWell(
                            key: const ValueKey('peer-sign-out'),
                            borderRadius: BorderRadius.circular(18),
                            onTap: () => confirmSignOut(context,
                                () => context.read<AuthCubit>().logout()),
                            child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 20, vertical: 20),
                                child: Row(children: [
                                  Icon(Icons.logout_rounded,
                                      color: context.care.red, size: 26),
                                  const SizedBox(width: 16),
                                  Text('Sign Out',
                                      style: TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w800,
                                          color: context.care.red)),
                                ]))))))),
      ]);
}
