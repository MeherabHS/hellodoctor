// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/theme/care_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../app.dart';
import '../../core/l10n/doctor_locale.dart';
import '../../core/theme/care_theme.dart';
import '../../core/legal/care_legal_page.dart';
import '../../core/time/kenya_time.dart';
import '../../core/widgets/afya_auth_widgets.dart';
import '../../core/widgets/appearance_switch.dart';
import '../../core/widgets/doctor_widgets.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/kenyan_ring.dart';
import '../../core/widgets/motion.dart';
import '../../core/theme/care_glass.dart';
import '../auth/auth_cubit.dart';
import '../doctor/articles_page.dart';
import '../doctor/doctor_cubit.dart';
import '../doctor/doctor_models.dart';
import '../doctor/doctor_pages.dart';
import '../doctor/profile_photo_avatar.dart';
import '../notifications/notification_center_page.dart';
import '../notifications/notification_cubit.dart';
import '../settings/notification_settings_page.dart';
import '../settings/settings_pages.dart';
import 'consultation_pages.dart';

/// Screens for the four-tab shell of the Doctor reference board: Home
/// (panel 2), Appointments (panel 3), Patients (panel 8) and More. They are
/// presentation over the existing [DoctorCubit] state; no request is added.

const _wordmark = Color(0xFF0E4A4A);
const _greetingBg = Color(0xFFDAEDE9); // board, panel 2 greeting card
const _pillBg = Color(0xFFE2F3E8);

/// Dark counterparts of this file's own colours (light values unchanged).
extension on CareColors {
  Color get wordmark => pick(_wordmark, CareDark.wordmark);
  Color get greetingBg => pick(_greetingBg, CareDark.highlight);
  Color get pillBg => pick(_pillBg, CareDark.highlight);
}

String personInitials(String name) => name
    .trim()
    .split(RegExp(r'\s+'))
    .where((p) => p.isNotEmpty && p.toLowerCase() != 'dr.' && p != 'Dr')
    .take(2)
    .map((p) => p[0])
    .join()
    .toUpperCase();

String _clock(DateTime utc) {
  final t = kenyaTime(utc);
  final hour = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$hour:${t.minute.toString().padLeft(2, '0')} ${t.hour >= 12 ? 'PM' : 'AM'}';
}

String appointmentTimeRange(AppointmentDto a) {
  if (a.start == null) return 'Time unavailable';
  return a.end == null
      ? _clock(a.start!)
      : '${_clock(a.start!)} – ${_clock(a.end!)}';
}

bool _isToday(DateTime? utc) {
  if (utc == null) return false;
  final a = kenyaTime(utc), b = kenyaTime(DateTime.now());
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

const _open = ['CONFIRMED', 'WAITING'];

/// Wording of the status pill (panel 3). Anything the board does not name
/// is shown as the server's own status, never as "Upcoming".
(String, Color, Color) appointmentPill(AppointmentDto a,
        [CareColors c = CareColors.light]) =>
    switch (a.status) {
      // Recorded as missed by the server: never shown as "Upcoming".
      _ when a.isMissed => ('Missed', c.roseLight, c.danger),
      'CONFIRMED' || 'WAITING' => ('Upcoming', c.pillBg, c.primaryDark),
      'IN_CONSULTATION' => (
          'In Progress',
          c.warningLight,
          c.pick(const Color(0xFFB45309), CareDark.onWarning)
        ),
      'COMPLETED' => ('Completed', c.surfaceSubtle, c.slate),
      _ => (
          a.status.replaceAll('_', ' ').toLowerCase(),
          c.surfaceSubtle,
          c.slate
        ),
    };

List<AppointmentDto> _appointments(DoctorState s) => s.queue
    .whereType<AppointmentDto>()
    .toList()
  ..sort((a, b) => (a.start ?? DateTime(0)).compareTo(b.start ?? DateTime(0)));

void _push(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));

/// Initials avatar. Patients have no photographs in this system, so the
/// portraits drawn on the board are not reproduced for real people.
class InitialsAvatar extends StatelessWidget {
  const InitialsAvatar(this.name, {super.key, this.size = 46});
  final String name;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration:
          BoxDecoration(color: context.care.greetingBg, shape: BoxShape.circle),
      child: Text(personInitials(name),
          style: TextStyle(
              fontSize: size * .36,
              fontWeight: FontWeight.w800,
              color: context.care.primaryDark)));
}

/// Back-arrow title bar used by panels 3–11.
class BoardTitleBar extends StatelessWidget {
  const BoardTitleBar(this.title,
      {super.key, this.onBack, this.actions = const []});
  final String title;
  final VoidCallback? onBack;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 10, 6),
      child: Row(children: [
        if (onBack != null)
          IconButton(
              onPressed: onBack,
              tooltip: 'Back',
              icon: Icon(Icons.arrow_back, color: context.care.navy))
        else
          const SizedBox(width: 14, height: 48),
        const SizedBox(width: 6),
        Expanded(
            child: Text(title,
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: context.care.navy))),
        ...actions
      ]));
}

// ---------------------------------------------------------------- Home

/// The Home header: menu (opens More), the AfyaMkononi logo and wordmark,
/// the notification bell and the profile initials. Shared by Home and the
/// Consultation Schedule so both carry the same original logo bar.
class DoctorTopBar extends StatelessWidget {
  const DoctorTopBar({super.key, required this.onMenu});
  final VoidCallback onMenu;
  @override
  Widget build(BuildContext c) {
    final profile = c.watch<DoctorCubit>().state.profile;
    final unread = c.watch<NotificationCubit>().state.unreadCount;
    return Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
        child: Row(children: [
          IconButton(
              onPressed: onMenu,
              tooltip: 'More',
              icon: Icon(Icons.menu, color: c.care.navy)),
          // Scales down rather than overflowing on narrow phones or at
          // large text sizes.
          Expanded(
              child: Center(
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const AfyaLogoMark(size: 34),
                        const SizedBox(width: 6),
                        Text('AfyaMkononi',
                            style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: c.care.wordmark)),
                      ])))),
          NotificationBellAction(
              unreadCount: unread,
              onTap: () => _push(c, const NotificationCenterPage())),
          InkWell(
              customBorder: const CircleBorder(),
              onTap: () => _push(c, const ProfilePage()),
              child: DoctorOwnPhoto(
                  size: 34,
                  fallback: Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: c.care.primary, shape: BoxShape.circle),
                      child: Text(
                          profile == null ? '' : personInitials(profile.name),
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: Colors.white))))),
        ]));
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.onOpenTab});

  /// Switches the shell to another bottom tab (1 Appointments, 2 Patients,
  /// 3 More).
  final ValueChanged<int> onOpenTab;

  static String _greetingName(String fullName) {
    final parts = fullName
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty && p.toLowerCase() != 'dr.' && p != 'Dr')
        .toList();
    return parts.isEmpty ? 'Doctor' : 'Dr. ${parts.first}';
  }

  @override
  Widget build(BuildContext c) {
    final cubit = c.read<DoctorCubit>();
    final s = c.watch<DoctorCubit>().state;
    final all = _appointments(s);
    final now = DateTime.now();
    final today = all.where((a) => _isToday(a.start)).toList();
    final upcoming = all
        .where((a) =>
            _open.contains(a.status) && (a.end == null || a.end!.isAfter(now)))
        .length;
    final inProgress = all.where((a) => a.status == 'IN_CONSULTATION').length;
    final completed = today.where((a) => a.status == 'COMPLETED').length;
    final profile = s.profile;
    final openQuestions =
        s.questions.whereType<QnaDto>().where((q) => q.status == 'OPEN').length;

    return Scaffold(
        body: SafeArea(
            bottom: false,
            child: RefreshIndicator(
                onRefresh: cubit.loadAll,
                child: ListView(
                    // Ends above the floating bottom bar.
                    padding: EdgeInsets.only(
                        bottom: MediaQuery.paddingOf(c).bottom),
                    children: [
                      DoctorTopBar(onMenu: () => onOpenTab(3)),
                      CacheStatusBar(
                          offline: s.offline,
                          refreshing: s.refreshing,
                          lastUpdated: null),
                      if (s.error != null)
                        InlineError(s.error!, onRetry: cubit.loadAll),
                      Padding(
                          padding:
                              const EdgeInsets.fromLTRB(18, 10, 18, 14),
                          child: GlassCard(
                              hero: true,
                              live: true,
                              radius: 24,
                              padding:
                                  const EdgeInsets.fromLTRB(19, 17, 19, 17),
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                        'Hello ${_greetingName(profile?.name ?? '')}',
                                        style: TextStyle(
                                            fontSize: 22,
                                            fontWeight: FontWeight.w800,
                                            color: c.care.navy)),
                                    const SizedBox(height: 4),
                                    Text(
                                        s.loading && all.isEmpty
                                            ? 'Loading your consultations…'
                                            : today.length == 1
                                                ? 'You have 1 consultation today.'
                                                : 'You have ${today.length} consultations today.',
                                        style: TextStyle(
                                            fontSize: 16,
                                            color: c.care.slate)),
                                  ]))),
                      Appear(
                          index: 1,
                          child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 18),
                              child: Column(children: [
                                Row(children: [
                                  Expanded(
                                      child: _CounterTile(
                                          Icons.calendar_today_outlined,
                                          today.length,
                                          'Today')),
                                  const SizedBox(width: 11),
                                  Expanded(
                                      child: _CounterTile(Icons.schedule,
                                          upcoming, 'Upcoming')),
                                ]),
                                const SizedBox(height: 11),
                                Row(children: [
                                  Expanded(
                                      child: _CounterTile(
                                          Icons.videocam_outlined,
                                          inProgress,
                                          'In Progress')),
                                  const SizedBox(width: 11),
                                  Expanded(
                                      child: _CounterTile(
                                          Icons.check_circle_outline,
                                          completed,
                                          'Completed')),
                                ]),
                              ]))),
                      // Not on the board: the duty switch the app already has.
                      // Kept on Home by product-owner decision (2026-11-13).
                      Appear(
                          index: 2,
                          child: Padding(
                              padding: const EdgeInsets.fromLTRB(18, 15, 18, 0),
                              child: _BoardCard(
                                  child: Row(children: [
                                PulseDot(
                                color: s.duty
                                    ? c.care.primaryInk
                                    : c.care.warning),
                                const SizedBox(width: 10),
                                Expanded(
                                    child: Text(
                                        s.duty
                                            ? 'Online — available for consultations'
                                            : 'On break — not taking consultations',
                                        style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: c.care.navy))),
                                Switch(
                                    value: s.duty,
                                    activeTrackColor: c.care.primary,
                                    onChanged: s.dutyUpdating
                                        ? null
                                        : (_) => cubit.toggleDuty())
                              ])))),
                      Padding(
                          padding:
                              const EdgeInsets.fromLTRB(18, 18, 18, 10),
                          child: Text('Quick Actions',
                              style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: c.care.navy))),
                      Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
                          child: Column(children: [
                            BoardActionRow(
                                index: 3,
                                icon: Icons.event_available_outlined,
                                title: 'My Appointments',
                                subtitle: 'View and manage consultations',
                                onTap: () => onOpenTab(1)),
                            // Added by product-owner instruction (2026-11-13);
                            // not on the reference board. Kept second so it is
                            // visible without scrolling.
                            BoardActionRow(
                                index: 4,
                                icon: Icons.question_answer_outlined,
                                title: 'Open questions',
                                subtitle: openQuestions > 0
                                    ? '$openQuestions unanswered'
                                    : 'No unanswered questions',
                                onTap: () => showDoctorQna(c)),
                            // Chat consultations and consultation history:
                            // product-owner instruction (2026-11-13); history
                            // replaces "Patient Records".
                            BoardActionRow(
                                index: 5,
                                icon: Icons.chat_bubble_outline,
                                title: 'Chat Consultations',
                                subtitle: 'Open patient chats and reply',
                                onTap: () => _push(c, const ChatPage())),
                            BoardActionRow(
                                index: 6,
                                icon: Icons.calendar_month_outlined,
                                title: 'Availability',
                                subtitle: 'Set your consultation schedule',
                                onTap: () => DoctorShell.openSchedule(c)),
                            BoardActionRow(
                                index: 7,
                                icon: Icons.history,
                                title: 'Consultation History',
                                subtitle:
                                    'Past consultations, notes and documents',
                                onTap: () => onOpenTab(2)),
                          ])),
                    ]))));
  }
}

class _BoardCard extends StatelessWidget {
  const _BoardCard({required this.child, this.padding});
  final Widget child;
  final EdgeInsets? padding;
  @override
  Widget build(BuildContext context) => GlassCard(
      padding:
          padding ?? const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: child);
}

class _CounterTile extends StatelessWidget {
  const _CounterTile(this.icon, this.value, this.label);
  final IconData icon;
  final int value;
  final String label;
  @override
  Widget build(BuildContext context) => _BoardCard(
      padding: const EdgeInsets.symmetric(vertical: 15),
      child: Column(children: [
        Icon(icon, size: 25, color: context.care.primaryInk),
        const SizedBox(height: 4),
        RollingNumber(value,
            style: TextStyle(
                fontSize: 26,
                height: 1.1,
                fontWeight: FontWeight.w800,
                color: context.care.navy)),
        const SizedBox(height: 3),
        Text(label,
            style: TextStyle(fontSize: 15.5, color: context.care.slate)),
      ]));
}

/// Icon, title, subtitle and chevron (panel 2 quick actions, panel 10 rows).
class BoardActionRow extends StatelessWidget {
  const BoardActionRow(
      {super.key,
      required this.icon,
      required this.title,
      required this.subtitle,
      required this.onTap,
      this.color,
      this.trailing,
      this.index = 0});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback? onTap;

  /// The icon colour; the primary green by default.
  final Color? color;

  /// Replaces the chevron (e.g. the Appearance switch).
  final Widget? trailing;

  /// Its place in the list, for the entrance (see [Appear]).
  final int index;
  @override
  Widget build(BuildContext context) => Appear(
      index: index,
      child: Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: GlassCard(
          onTap: onTap,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
          child: Row(children: [
            GlassIconTile(icon, color: color ?? context.care.primaryInk),
            const SizedBox(width: 14),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: context.care.navy)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style:
                          TextStyle(fontSize: 15, color: context.care.slate)),
                ])),
            trailing ??
                Icon(Icons.chevron_right, color: context.care.navy, size: 24)
          ]))));
}

// -------------------------------------------------------- Appointments

class AppointmentsPage extends StatefulWidget {
  const AppointmentsPage(
      {super.key, required this.onBack, required this.onOpenSchedule});
  final VoidCallback onBack;

  /// Switches this tab to the consultation schedule.
  final VoidCallback onOpenSchedule;
  @override
  State<AppointmentsPage> createState() => _AppointmentsState();
}

/// The day as a timeline (redesigned for the product owner, 2026-12-24): the
/// next consultation on top, then each one on a rail beside its time.
class _AppointmentsState extends State<AppointmentsPage> {
  int tab = 0;

  /// The consultation under way, else the next one today still to be seen.
  static AppointmentDto? _next(List<AppointmentDto> today, DateTime now) {
    for (final a in today) {
      if (a.status == 'IN_CONSULTATION') return a;
    }
    for (final a in today) {
      if (_open.contains(a.status) &&
          !a.isMissed &&
          (a.end == null || a.end!.isAfter(now))) {
        return a;
      }
    }
    return null;
  }

  void _show(BuildContext c, AppointmentDto a) => _push(
      c,
      a.status == 'COMPLETED'
          ? EncounterHistoryPage(appointment: a)
          : PatientDetailsPage(appointmentId: a.id));

  @override
  Widget build(BuildContext c) {
    final cubit = c.read<DoctorCubit>();
    final s = c.watch<DoctorCubit>().state;
    final all = _appointments(s);
    final now = DateTime.now();
    final today = all.where((a) => _isToday(a.start)).toList();
    final upcoming = all
        .where((a) =>
            !_isToday(a.start) &&
            a.start != null &&
            a.start!.isAfter(now) &&
            (_open.contains(a.status) || a.status == 'IN_CONSULTATION'))
        .toList();
    final completed =
        all.where((a) => a.status == 'COMPLETED').toList().reversed.toList();
    final shown = [today, upcoming, completed][tab];
    final next = tab == 0 ? _next(today, now) : null;
    const empty = [
      'No consultations today',
      'No upcoming consultations',
      'No completed consultations yet'
    ];
    return Scaffold(
        body: SafeArea(
            bottom: false,
            child: Column(children: [
              BoardTitleBar('Appointments', onBack: widget.onBack, actions: [
                IconButton(
                    tooltip: 'Schedule',
                    onPressed: widget.onOpenSchedule,
                    icon:
                        Icon(Icons.edit_calendar_outlined, color: c.care.navy)),
                IconButton(
                    tooltip: 'Consultation chats',
                    onPressed: () => _push(c, const ChatPage()),
                    icon: Icon(Icons.chat_bubble_outline, color: c.care.navy))
              ]),
              Padding(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 10),
                  child: SlidingTabs(
                      labels: [
                        'Today (${today.length})',
                        'Upcoming',
                        'Completed'
                      ],
                      index: tab,
                      onChanged: (i) => setState(() => tab = i),
                      track: c.glass.capsule,
                      trackLine: c.glass.capsuleLine,
                      pill: c.care.primary,
                      active: Colors.white,
                      inactive: c.care.fieldText)),
              CacheStatusBar(
                  offline: s.offline,
                  refreshing: s.refreshing,
                  lastUpdated: null),
              if (s.error != null && all.isNotEmpty)
                InlineError(s.error!, onRetry: cubit.loadAll),
              Expanded(
                  child: s.loading && all.isEmpty
                      ? const Skeleton()
                      : RefreshIndicator(
                          onRefresh: cubit.loadAll,
                          child: ListView(
                              // Ends above the floating bottom bar.
                              padding: EdgeInsets.fromLTRB(18, 2, 18,
                                  24 + MediaQuery.paddingOf(context).bottom),
                              children: [
                                if (s.error != null && all.isEmpty)
                                  ErrorPanel(s.error!, onRetry: cubit.loadAll)
                                else if (shown.isEmpty)
                                  Appear(
                                      key: ValueKey('empty-$tab'),
                                      child: _NoAppointments(empty[tab]))
                                else ...[
                                  if (next != null)
                                    Appear(
                                        key: ValueKey('next-${next.id}'),
                                        child: _NextConsultation(next,
                                            onTap: () => _show(c, next))),
                                  for (final (i, a) in shown.indexed) ...[
                                    // Other days are grouped by date.
                                    if (tab != 0 &&
                                        (i == 0 ||
                                            appointmentDateLabel(a.start) !=
                                                appointmentDateLabel(
                                                    shown[i - 1].start)))
                                      _DayHeading(a.start, first: i == 0),
                                    Appear(
                                        key: ValueKey('$tab-${a.id}'),
                                        index: i + 1,
                                        child: AppointmentRow(a,
                                            first: i == 0,
                                            last: i == shown.length - 1,
                                            onTap: () => _show(c, a))),
                                  ]
                                ],
                                if (tab == 2)
                                  TextButton(
                                      onPressed: () => _push(
                                          c, const ConsultationHistoryPage()),
                                      child: const Text(
                                          'Open full consultation history'))
                              ])))
            ])));
  }
}

class _DayHeading extends StatelessWidget {
  const _DayHeading(this.day, {required this.first});
  final DateTime? day;
  final bool first;
  @override
  Widget build(BuildContext context) => Padding(
      padding: EdgeInsets.fromLTRB(2, first ? 4 : 12, 2, 8),
      child: Text(_isToday(day) ? 'Today' : appointmentDateLabel(day),
          style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: context.care.navy)));
}

class _NoAppointments extends StatelessWidget {
  const _NoAppointments(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.only(top: 64),
      child: Column(children: [
        GlassIconTile(Icons.event_available_outlined,
            color: context.care.primaryInk),
        const SizedBox(height: 14),
        Text(text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: context.care.slate)),
      ]));
}

/// The consultation to open next, on the deep green of the Q&A banner.
class _NextConsultation extends StatelessWidget {
  const _NextConsultation(this.a, {required this.onTap});
  final AppointmentDto a;
  final VoidCallback onTap;

  String get _when {
    if (a.status == 'IN_CONSULTATION') return 'In progress';
    final minutes = a.start?.difference(DateTime.now()).inMinutes;
    if (minutes == null) return 'Next consultation';
    if (minutes <= 0) return 'Starting now';
    if (minutes < 60) return 'Next • in $minutes min';
    return 'Next • at ${_clock(a.start!)}';
  }

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Pressable(
          child: Material(
              // Deep greens behind white text: the same in both themes.
              color: const Color(0xFF05664A),
              borderRadius: BorderRadius.circular(24),
              clipBehavior: Clip.antiAlias,
              child: Ink(
                  decoration: const BoxDecoration(
                      gradient: LinearGradient(
                          colors: [Color(0xFF064E3B), Color(0xFF047857)])),
                  child: InkWell(
                      onTap: onTap,
                      child: Stack(children: [
                        const Positioned(
                            right: -52,
                            top: -52,
                            child: IgnorePointer(
                                child: ExcludeSemantics(
                                    child: CustomPaint(
                                        size: Size.square(190),
                                        painter: KenyanRingPainter(
                                            Color(0x24FFFFFF)))))),
                        Padding(
                            padding: const EdgeInsets.all(18),
                            child: Row(children: [
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                    Row(children: [
                                      const PulseDot(
                                          color: Color(0xFFA7F3D0), size: 8),
                                      const SizedBox(width: 8),
                                      Flexible(
                                          child: Text(_when,
                                              style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color: Color(0xFFD1FAE5)))),
                                    ]),
                                    const SizedBox(height: 8),
                                    Text(a.patientName ?? 'Patient',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontSize: 21,
                                            height: 1.2,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.white)),
                                    const SizedBox(height: 6),
                                    Text(
                                        '${appointmentTimeRange(a)} • ${a.isChat ? 'Chat' : 'Video'}',
                                        style: const TextStyle(
                                            fontSize: 14, color: Colors.white)),
                                  ])),
                              const SizedBox(width: 12),
                              Container(
                                  width: 48,
                                  height: 48,
                                  decoration: const BoxDecoration(
                                      color: Colors.white,
                                      shape: BoxShape.circle),
                                  child: Icon(
                                      a.isChat
                                          ? Icons.chat_bubble_outline
                                          : Icons.videocam_outlined,
                                      size: 24,
                                      color: const Color(0xFF064E3B))),
                            ]))
                      ]))))));
}

/// One appointment: its time on a rail, and a card beside it.
class AppointmentRow extends StatelessWidget {
  const AppointmentRow(this.a,
      {super.key, required this.onTap, this.first = true, this.last = true});
  final AppointmentDto a;
  final VoidCallback onTap;

  /// Where the rail starts and ends.
  final bool first, last;

  @override
  Widget build(BuildContext context) {
    final (label, bg, fg) = appointmentPill(a, context.care);
    final name = a.patientName ?? 'Patient';
    final live = a.status == 'IN_CONSULTATION';
    final done = a.status == 'COMPLETED' || a.isMissed;
    final start = a.start == null ? null : _clock(a.start!).split(' ');
    final rail = context.glass.selectedLine;
    return IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
          width: 46,
          child: Align(
              alignment: Alignment.centerLeft,
              // Shrinks rather than overflowing at large text sizes.
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(start?.first ?? '–',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: context.care.navy)),
                    if (start != null)
                      Text(start.last,
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: context.care.textSub)),
                  ])))),
      SizedBox(
          width: 22,
          child: Column(children: [
            Expanded(
                child: Container(
                    width: 2, color: first ? Colors.transparent : rail)),
            if (live)
              PulseDot(color: context.care.primaryInk, size: 12)
            else
              Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: done ? rail : Colors.transparent,
                      border: Border.all(
                          color: done ? rail : context.care.primaryInk,
                          width: 2.5))),
            Expanded(
                child: Container(
                    width: 2, color: last ? Colors.transparent : rail)),
          ])),
      const SizedBox(width: 6),
      Expanded(
          child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: GlassCard(
                  radius: 18,
                  padding: const EdgeInsets.all(12),
                  onTap: onTap,
                  child: Row(children: [
                    InitialsAvatar(name, size: 44),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: context.care.navy)),
                          const SizedBox(height: 3),
                          Text(appointmentTimeRange(a),
                              style: TextStyle(
                                  fontSize: 13, color: context.care.fieldText)),
                          const SizedBox(height: 6),
                          Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 9, vertical: 4),
                                    decoration: BoxDecoration(
                                        color: bg,
                                        borderRadius:
                                            BorderRadius.circular(20)),
                                    child: Text(label,
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: fg))),
                                Row(mainAxisSize: MainAxisSize.min, children: [
                                  Icon(
                                      a.isChat
                                          ? Icons.chat_bubble_outline
                                          : Icons.videocam_outlined,
                                      size: 16,
                                      color: context.care.primaryInk),
                                  const SizedBox(width: 4),
                                  Text(a.isChat ? 'Chat' : 'Video',
                                      style: TextStyle(
                                          fontSize: 12.5,
                                          color: context.care.slate)),
                                ]),
                              ]),
                        ])),
                    Icon(Icons.chevron_right,
                        size: 22, color: context.care.slate),
                  ])))),
    ]));
  }
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec'
];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Mon, 16 Nov 2026" in Kenya time.
String appointmentDateLabel(DateTime? utc) {
  if (utc == null) return 'Date unavailable';
  final t = kenyaTime(utc);
  return '${_weekdays[t.weekday - 1]}, ${t.day} ${_months[t.month - 1]} ${t.year}';
}

// ---------------------------------------------------------------- More

class MorePage extends StatelessWidget {
  const MorePage({super.key, required this.onBack});
  final VoidCallback onBack;
  @override
  Widget build(BuildContext c) {
    final s = c.watch<DoctorCubit>().state;
    final open =
        s.questions.whereType<QnaDto>().where((q) => q.status == 'OPEN').length;
    return Scaffold(
        body: SafeArea(
            bottom: false,
            child: Column(children: [
              BoardTitleBar('More', onBack: onBack),
              Expanded(
                  child: ListView(
                      // Ends above the floating bottom bar.
                      padding: EdgeInsets.fromLTRB(
                          18, 4, 18, 24 + MediaQuery.paddingOf(c).bottom),
                      children: [
                    BoardActionRow(
                        index: 0,
                        icon: Icons.badge_outlined,
                        title: 'My Profile',
                        subtitle: 'Qualifications, license, experience',
                        onTap: () => _push(c, const MyProfilePage())),
                    BoardActionRow(
                        index: 1,
                        icon: Icons.calendar_month_outlined,
                        title: 'Availability & Schedule',
                        subtitle: 'Set your consultation slots',
                        onTap: () => DoctorShell.openSchedule(c)),
                    BoardActionRow(
                        index: 2,
                        icon: Icons.chat_bubble_outline,
                        title: 'Consultation Chats',
                        subtitle: 'Patient messages and follow-ups',
                        onTap: () => _push(c, const ChatPage())),
                    BoardActionRow(
                        index: 3,
                        icon: Icons.receipt_long_outlined,
                        title: 'Prescriptions',
                        subtitle: 'Capture and send a prescription',
                        onTap: () => _push(c, const ScannerPage())),
                    BoardActionRow(
                        index: 4,
                        icon: Icons.help_outline,
                        title:
                            'Answer HIV-related open questions from patients',
                        subtitle: open > 0
                            ? '$open unanswered'
                            : 'Anonymous questions awaiting a doctor’s answer',
                        onTap: () => showDoctorQna(c)),
                    BoardActionRow(
                        index: 5,
                        icon: Icons.article_outlined,
                        title: 'My Articles',
                        subtitle: 'Write and publish educational articles',
                        onTap: () => _push(
                            c,
                            DoctorArticlesPage(
                                api: c.read<DoctorCubit>().repo.api))),
                    BoardActionRow(
                        index: 6,
                        icon: Icons.notifications_outlined,
                        title: 'Notification Settings',
                        subtitle: 'Language, categories and quiet hours',
                        onTap: () =>
                            _push(c, const NotificationSettingsPage())),
                    if (careDarkModeEnabled)
                      BoardActionRow(
                          index: 7,
                          key: const ValueKey('more-appearance'),
                          icon: Icons.contrast,
                          title: doctorL10n(c).appearanceTitle,
                          subtitle: appearanceSummary(c),
                          onTap: null,
                          trailing: const AppearanceSwitch()),
                    BoardActionRow(
                        index: 8,
                        icon: Icons.lock_outline,
                        title: 'Security',
                        subtitle: 'Session and sign-out',
                        onTap: () =>
                            _push(c, const SecuritySettingsPage())),
                    BoardActionRow(
                        index: 9,
                        key: const ValueKey('more-legal-privacy'),
                        icon: Icons.policy_outlined,
                        title: 'Legal, privacy & account',
                        subtitle: 'Privacy policy, terms, delete account',
                        onTap: () =>
                            _push(c, const CareLegalPage(peer: false))),
                    const SizedBox(height: 4),
                    TextButton.icon(
                        onPressed: () => c.read<AuthCubit>().logout(),
                        icon: const Icon(Icons.logout),
                        label: const Text('Log out')),
                  ]))
            ])));
  }
}

// ---------------------------------------------------------- My Profile

/// Panel 10. The header and rows are real; "Consultation Settings" on the
/// board has nothing behind it, so that row opens the notification settings
/// the app does have and is named for what it opens.
class MyProfilePage extends StatelessWidget {
  const MyProfilePage({super.key});
  @override
  Widget build(BuildContext c) {
    final p = c.watch<DoctorCubit>().state.profile;
    return Scaffold(
        body: SafeArea(
            child: Column(children: [
          BoardTitleBar('My Profile', onBack: () => Navigator.pop(c)),
          Expanded(
              child: ListView(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
                  children: [
                Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: GlassCard(
                        padding: const EdgeInsets.all(14),
                        child: Row(children: [
                          const ProfilePhotoAvatar(radius: 36),
                          const SizedBox(width: 14),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(p?.name ?? 'Loading profile…',
                                    style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                        color: c.care.navy)),
                                if (p != null && p.specialty.isNotEmpty)
                                  Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(p.specialty,
                                          style: TextStyle(
                                              fontSize: 14,
                                              color: c.care.fieldText))),
                                if (p != null)
                                  Container(
                                      margin: const EdgeInsets.only(top: 8),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 5),
                                      decoration: BoxDecoration(
                                          color: p.verified
                                              ? c.care.pillBg
                                              : c.care.warningLight,
                                          borderRadius: BorderRadius.circular(8)),
                                      child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                                p.verified
                                                    ? Icons.verified
                                                    : Icons.hourglass_top,
                                                size: 16,
                                                color: p.verified
                                                    ? c.care.primaryInk
                                                    : c.care.warning),
                                            const SizedBox(width: 6),
                                            Text(
                                                p.verified
                                                    ? 'Verified Doctor'
                                                    : p.verificationLabel,
                                                style: TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.w700,
                                                    color: c.care.navy))
                                          ]))
                              ]))
                        ]))),
                BoardActionRow(
                    index: 1,
                    icon: Icons.badge_outlined,
                    title: 'Professional Profile',
                    subtitle: 'Qualifications, license, experience',
                    onTap: () => _push(c, const ProfilePage())),
                BoardActionRow(
                    index: 2,
                    icon: Icons.calendar_month_outlined,
                    title: 'Availability & Schedule',
                    subtitle: 'Set your consultation slots',
                    onTap: () => DoctorShell.openSchedule(c)),
                BoardActionRow(
                    index: 3,
                    icon: Icons.settings_outlined,
                    title: 'Notification Settings',
                    subtitle: 'Language, categories and quiet hours',
                    onTap: () => _push(c, const NotificationSettingsPage())),
                BoardActionRow(
                    index: 4,
                    icon: Icons.lock_outline,
                    title: 'Security',
                    subtitle: 'Session and sign-out',
                    onTap: () => _push(c, const SecuritySettingsPage())),
              ]))
        ])));
  }
}
