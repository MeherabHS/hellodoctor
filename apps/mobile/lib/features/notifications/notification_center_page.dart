// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/theme/care_colors.dart';
import '../../core/theme/care_glass.dart';
import '../../core/l10n/doctor_locale.dart';
import '../../core/notifications/notification_taps.dart';
import 'notification_navigation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/time/kenya_time.dart';
import '../../core/widgets/doctor_widgets.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/motion.dart';
import 'notification_cubit.dart';
import 'notification_models.dart';
import '../peer/peer_ui.dart' show PeerHeader;

const _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
];

/// Kenya time (EAT), as everywhere else in the Doctor app; never the
/// device's own timezone.
String _mediumDateTime(BuildContext context, DateTime utc) {
  final t = kenyaTime(utc);
  if (Localizations.localeOf(context).languageCode == 'sw') {
    final material = MaterialLocalizations.of(context);
    return '${material.formatMediumDate(t)} \u00b7 ${material.formatTimeOfDay(TimeOfDay.fromDateTime(t))}';
  }
  final hour = t.hour % 12 == 0 ? 12 : t.hour % 12;
  final minute = t.minute.toString().padLeft(2, '0');
  final suffix = t.hour >= 12 ? 'PM' : 'AM';
  return '${_monthNames[t.month - 1]} ${t.day} · $hour:$minute $suffix';
}

/// Full notification-inbox screen. Reuses `DoctorPageHeader` (no bespoke
/// header widget) and matches `QnaPage`'s existing loading/empty/error/
/// populated state-handling shape.
/// Groups a server notification type under the board's filter chips.
String notificationCategory(String type) {
  if (type == 'NEW_CHAT_MESSAGE') return 'messages';
  if (type.startsWith('BOOKING_') ||
      type.startsWith('CONSULTATION_') ||
      type == 'PRESCRIPTION_AVAILABLE' ||
      type == 'RX_WINDOW_CLOSING') {
    return 'appointments';
  }
  return 'system';
}

class NotificationCenterPage extends StatefulWidget {
  const NotificationCenterPage({super.key});
  @override
  State<NotificationCenterPage> createState() => _NotificationCenterPageState();
}

class _NotificationCenterPageState extends State<NotificationCenterPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => context.read<NotificationCubit>().load());
  }

  /// all | appointments | messages | system — a view filter only; nothing is
  /// requested differently.
  String _filter = 'all';

  final _tapGate = NotificationTapGate();
  Future<void> _handleTap(NotificationDto n) async {
    try {
      await openNotificationDestination(
          context, context.read<NotificationCubit>(), n.id, _tapGate,
          fromInbox: true);
    } catch (_) {}
  }

  @override
  void dispose() {
    _tapGate.dispose();
    super.dispose();
  }

  /// "Just now", "5 min ago", "3 h ago", else the EAT date and time.
  String _ago(BuildContext context, DateTime utc) {
    final l10n = doctorL10n(context);
    final minutes = DateTime.now().toUtc().difference(utc).inMinutes;
    if (minutes < 1) return l10n.notificationsJustNow;
    if (minutes < 60) return l10n.notificationsMinutesAgo(minutes);
    if (minutes < 12 * 60) return l10n.notificationsHoursAgo(minutes ~/ 60);
    return _mediumDateTime(context, utc);
  }

  /// Today / Yesterday / Earlier, in Kenya time.
  String _group(BuildContext context, DateTime utc) {
    final l10n = doctorL10n(context);
    final day = kenyaTime(utc);
    final today = kenyaTime(DateTime.now().toUtc());
    final diff = DateTime(today.year, today.month, today.day)
        .difference(DateTime(day.year, day.month, day.day))
        .inDays;
    return diff <= 0
        ? l10n.notificationsToday
        : diff == 1
            ? l10n.notificationsYesterday
            : l10n.notificationsEarlier;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = doctorL10n(context);
    final cubit = context.read<NotificationCubit>();
    final s = context.watch<NotificationCubit>().state;
    final all = [...s.items]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    const filters = ['all', 'appointments', 'messages', 'system'];
    final items = _filter == 'all'
        ? all
        : all.where((n) => notificationCategory(n.type) == _filter).toList();
    final groups = <String, List<NotificationDto>>{};
    for (final n in items) {
      groups.putIfAbsent(_group(context, n.createdAt), () => []).add(n);
    }
    final header = PeerHeader(
      title: l10n.notificationsTitle,
      subtitle: l10n.notificationsSubtitle,
      onBack: Navigator.of(context).canPop()
          ? () => Navigator.of(context).maybePop()
          : null,
    );
    // Position on the page, which staggers the entrance. The keys below keep
    // a refresh from playing it again for rows already shown.
    var order = 1;
    // The Peer Navigator notifications design (product owner, 2026-11-20).
    return Scaffold(
        body: SafeArea(
            bottom: false,
            child: s.loading && items.isEmpty
                ? Column(children: [
                    header,
                    const Expanded(
                        child: Skeleton(
                            height: 112,
                            radius: 20,
                            padding: EdgeInsets.fromLTRB(14, 4, 14, 0)))
                  ])
                : s.error != null && items.isEmpty
                    ? Column(children: [
                        header,
                        Expanded(
                            child: ErrorPanel(l10n.notificationsLoadError,
                                onRetry: cubit.load))
                      ])
                    : RefreshIndicator(
                        onRefresh: cubit.refresh,
                        child: ListView(
                            padding: const EdgeInsets.only(bottom: 24),
                            children: [
                              header,
                              if (s.unreadCount > 0)
                                Padding(
                                    padding:
                                        const EdgeInsets.fromLTRB(18, 0, 18, 6),
                                    child: Align(
                                        alignment: Alignment.centerRight,
                                        child: TextButton(
                                            key: const ValueKey(
                                                'notifications-mark-all-read'),
                                            style: TextButton.styleFrom(
                                                foregroundColor:
                                                    context.care.primaryInk,
                                                backgroundColor:
                                                    context.glass.capsule,
                                                shape: StadiumBorder(
                                                    side: BorderSide(
                                                        color: context.glass
                                                            .capsuleLine))),
                                            onPressed: s.busy
                                                ? null
                                                : cubit.markAllRead,
                                            child: s.busy
                                                ? const SizedBox(
                                                    width: 16,
                                                    height: 16,
                                                    child:
                                                        CircularProgressIndicator(
                                                            strokeWidth: 2))
                                                : Text(l10n.notificationsMarkAllRead,
                                                    style: const TextStyle(
                                                        fontSize: 13,
                                                        fontWeight: FontWeight.w800))))),
                              CacheStatusBar(
                                  offline: false,
                                  refreshing: s.refreshing,
                                  lastUpdated: s.lastUpdatedAt),
                              if (s.error != null)
                                InlineError(l10n.notificationsRefreshError,
                                    onRetry: cubit.refresh),
                              Appear(
                                  key: const ValueKey('inbox-filters'),
                                  child: _FilterTabs(
                                      labels: [
                                        l10n.notificationsFilterAll,
                                        l10n.notificationsFilterAppointments,
                                        l10n.notificationsFilterMessages,
                                        l10n.notificationsFilterSystem,
                                      ],
                                      selected: filters.indexOf(_filter),
                                      unread: s.unreadCount,
                                      onSelected: (i) => setState(
                                          () => _filter = filters[i]))),
                              if (items.isEmpty)
                                Appear(
                                    key: ValueKey('inbox-none-$_filter'),
                                    index: 1,
                                    child: _EmptyInbox(
                                        title: l10n.notificationsEmpty,
                                        body: l10n.notificationsSubtitle))
                              else
                                for (final g in groups.entries) ...[
                                  Appear(
                                      key: ValueKey(
                                          'inbox-group-$_filter-${g.key}'),
                                      index: order++,
                                      child: Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              18, 14, 18, 10),
                                          child: Row(children: [
                                            Text(g.key,
                                                style: TextStyle(
                                                    fontSize: 19,
                                                    fontWeight: FontWeight.w800,
                                                    color: context.care.grey)),
                                            const SizedBox(width: 10),
                                            Container(
                                                constraints:
                                                    const BoxConstraints(
                                                        minWidth: 28),
                                                height: 28,
                                                alignment: Alignment.center,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 8),
                                                decoration: BoxDecoration(
                                                    color: context.care.primary,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            14)),
                                                child: RollingNumber(
                                                    g.value.length,
                                                    style: const TextStyle(
                                                        color: Colors.white,
                                                        fontWeight:
                                                            FontWeight.w800))),
                                          ]))),
                                  for (final n in g.value)
                                    Appear(
                                        key: ValueKey(
                                            'inbox-row-$_filter-${n.id}'),
                                        index: order++,
                                        child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                                14, 0, 14, 12),
                                            child: _NotificationTile(
                                                key: ValueKey(n.id),
                                                notification: n,
                                                time:
                                                    _ago(context, n.createdAt),
                                                onTap: () => _handleTap(n)))),
                                ],
                              if (s.hasOlder)
                                TextButton(
                                    onPressed:
                                        s.loadingOlder ? null : cubit.loadOlder,
                                    child: Text(s.loadingOlder
                                        ? l10n.notificationsLoadingOlder
                                        : l10n.notificationsLoadOlder)),
                            ]))));
  }
}

/// The filter row: the chosen filter is solid green, the others are glass.
/// The first one carries the unread count.
class _FilterTabs extends StatelessWidget {
  const _FilterTabs(
      {required this.labels,
      required this.selected,
      required this.unread,
      required this.onSelected});
  final List<String> labels;
  final int selected, unread;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: _tab(context, i, active: i == selected)),
        ],
      ]));

  Widget _tab(BuildContext context, int i, {required bool active}) => Pressable(
      child: Material(
          color: active ? context.care.primary : context.glass.capsule,
          shape: StadiumBorder(
              side: BorderSide(
                  color: active
                      ? context.care.primaryInk
                      : context.glass.capsuleLine)),
          child: InkWell(
              key: ValueKey('peer-pill-${labels[i]}'),
              customBorder: const StadiumBorder(),
              onTap: () => onSelected(i),
              child: SizedBox(
                  height: 40,
                  child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                            child: Text(labels[i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: active
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: active
                                        ? Colors.white
                                        : context.care.navy))),
                        if (i == 0 && unread > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                              constraints: const BoxConstraints(minWidth: 22),
                              height: 22,
                              alignment: Alignment.center,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              decoration: BoxDecoration(
                                  color: active
                                      ? context.care.surface
                                      : context.glass.selected,
                                  borderRadius: BorderRadius.circular(11)),
                              child: RollingNumber(unread,
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: active
                                          ? context.care.primaryInk
                                          : context.glass.selectedText))),
                        ],
                      ])))));
}

/// Nothing to show for this filter. The illustration has a plain background
/// of its own, so it sits on a matching panel rather than on the glass.
class _EmptyInbox extends StatelessWidget {
  const _EmptyInbox({required this.title, required this.body});
  final String title, body;

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 24, 18, 24),
      child: GlassCard(
          radius: 24,
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
          child: Column(children: [
            Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                    color: context.care.surface,
                    borderRadius: BorderRadius.circular(16)),
                child: Image.asset(
                    context.care
                        .illustration('assets/peer/empty_notifications.webp'),
                    height: 200,
                    fit: BoxFit.contain)),
            const SizedBox(height: 20),
            Text(title,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                    color: context.care.navy)),
            const SizedBox(height: 8),
            Text(body,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 15, height: 1.45, color: context.care.grey)),
          ])));
}

/// One notification in the Peer Navigator notifications design: coloured
/// icon tile, title, body, when, unread dot and chevron. An unread one is
/// green glass with a green outline; a read one is plain glass.
class _NotificationTile extends StatelessWidget {
  const _NotificationTile(
      {super.key,
      required this.notification,
      required this.time,
      required this.onTap});
  final NotificationDto notification;
  final String time;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final n = notification;
    final unread = !n.isRead;
    final (IconData icon, Color bg, Color fg) =
        switch (notificationCategory(n.type)) {
      'appointments' => n.type.contains('REMINDER')
          ? (
              Icons.alarm_rounded,
              context.care
                  .pick(const Color(0xFFFFF5E5), CareDark.warningContainer),
              const Color(0xFFD98A00)
            )
          : n.type.contains('CANCEL') || n.type.contains('EXPIRED')
              ? (
                  Icons.event_busy_outlined,
                  context.care
                      .pick(const Color(0xFFFFF5E5), CareDark.warningContainer),
                  const Color(0xFFD98A00)
                )
              : (
                  Icons.event_available_outlined,
                  context.care.blue,
                  context.care.blueText
                ),
      'messages' => (
          Icons.chat_bubble_outline_rounded,
          context.care.purple,
          context.care.purpleText
        ),
      _ => (
          Icons.notifications_none_rounded,
          context.care.pick(const Color(0xFFE8F5E9), CareDark.highlightSoft),
          context.care.peerGreenInk
        ),
    };
    return GlassCard(
        onTap: onTap,
        radius: 20,
        tint: unread ? context.glass.selected : null,
        line: unread ? context.glass.selectedLine : null,
        padding: const EdgeInsets.fromLTRB(16, 16, 10, 16),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                  color: bg, borderRadius: BorderRadius.circular(16)),
              child: Icon(icon, color: fg, size: 30)),
          const SizedBox(width: 14),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(n.title,
                    style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: unread ? FontWeight.w800 : FontWeight.w700,
                        color: context.care.navy)),
                const SizedBox(height: 3),
                Text(n.body,
                    style: TextStyle(
                        fontSize: 13.5,
                        height: 1.35,
                        color:
                            unread ? context.care.navy : context.care.slate)),
                const SizedBox(height: 4),
                Text(time,
                    style:
                        TextStyle(fontSize: 12.5, color: context.care.slate)),
              ])),
          Column(children: [
            SizedBox(
                height: 14,
                child: unread
                    ? Container(
                        key: ValueKey('notification-unread-${n.id}'),
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                            color: context.care.peerGreen,
                            shape: BoxShape.circle))
                    : null),
            const SizedBox(height: 8),
            Icon(Icons.chevron_right_rounded, color: context.care.navy),
          ]),
        ]));
  }
}
