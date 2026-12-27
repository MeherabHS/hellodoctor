// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../theme/care_colors.dart';
import '../l10n/doctor_locale.dart';
import 'package:flutter/material.dart';
import '../theme/care_glass.dart';
import '../theme/tokens.dart';
import '../time/kenya_time.dart';
import '../utils/time_format.dart';
import 'glass.dart';
import 'refresh_line.dart';

class DoctorCard extends StatelessWidget {
  const DoctorCard(
      {super.key,
      required this.child,
      this.padding = const EdgeInsets.all(14)});
  final Widget child;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext c) =>
      GlassCard(radius: DoctorTokens.radius, padding: padding, child: child);
}

class StatusChip extends StatelessWidget {
  const StatusChip(this.text, {super.key, this.color, this.textColor});
  final String text;

  /// Defaults: the primary-light chip with primary-dark text.
  final Color? color, textColor;
  @override
  Widget build(BuildContext c) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
          color: color ?? c.care.primaryLight,
          borderRadius: BorderRadius.circular(20)),
      child: Text(text,
          style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: textColor ?? c.care.primaryDark)));
}

/// Header shared by the Doctor Mobile screens — ports docs/design/prototype/index.html's
/// `.dir-header`/`.dir-title`/`.dir-sub` (line ~796) exactly, rather than a
/// platform AppBar.
class DoctorPageHeader extends StatelessWidget {
  const DoctorPageHeader(this.title, this.subtitle,
      {super.key, this.onRefresh, this.actions = const []});
  final String title, subtitle;
  final VoidCallback? onRefresh;

  /// Extra trailing icons (e.g. the notification bell) shown before the
  /// refresh button, so screens needn't each rebuild the header's layout.
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) => Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.glass.cardLine))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // These screens were tab roots and are now pushed from More or Home;
        // a pushed one needs a way back.
        if (Navigator.of(context).canPop())
          Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  tooltip: 'Back',
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 36),
                  icon: const Icon(Icons.arrow_back, size: 22),
                  color: context.care.navy)),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: context.care.text,
                  letterSpacing: -0.3)),
          const SizedBox(height: 2),
          Text(subtitle,
              style: TextStyle(fontSize: 12, color: context.care.textSub))
        ])),
        ...actions,
        if (onRefresh != null)
          IconButton(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh, size: 18),
              color: context.care.primaryDark)
      ]));
}

/// Shared notification-bell entry point: an icon with an unread-count badge,
/// meant to be dropped into any `DoctorPageHeader.actions`. Deliberately a
/// dumb, stateless widget — the unread count and tap behavior are supplied
/// by whoever places it (see `features/notifications/notification_cubit.dart`),
/// so this file doesn't need to depend on that feature.
class NotificationBellAction extends StatelessWidget {
  const NotificationBellAction(
      {super.key, required this.unreadCount, required this.onTap});
  final int unreadCount;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => IconButton(
      onPressed: onTap,
      icon: Badge(
          isLabelVisible: unreadCount > 0,
          label: Text(unreadCount > 99 ? '99+' : '$unreadCount'),
          backgroundColor: context.care.dangerFill,
          child: const Icon(Icons.notifications_outlined, size: 20)),
      color: context.care.primaryDark);
}

class ErrorPanel extends StatelessWidget {
  const ErrorPanel(this.message, {super.key, this.onRetry});
  final String message;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext c) => Center(
      child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.cloud_off, color: c.care.textSub, size: 34),
            const SizedBox(height: 8),
            Text(message, textAlign: TextAlign.center),
            if (onRetry != null)
              TextButton(
                  onPressed: onRetry, child: Text(doctorL10n(c).retryButton))
          ])));
}

class InlineError extends StatelessWidget {
  const InlineError(this.message, {super.key, this.onRetry});
  final String message;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(18, 8, 18, 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
            color: context.care.danger.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          Icon(Icons.error_outline, color: context.care.danger, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(message)),
          if (onRetry != null)
            TextButton(
                onPressed: onRetry,
                child: Text(doctorL10n(context).retryButton)),
        ]),
      );
}

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

class CacheStatusBar extends StatelessWidget {
  const CacheStatusBar(
      {super.key,
      required this.offline,
      required this.refreshing,
      this.showsTime = true,
      this.lastUpdated});
  final bool offline, refreshing;

  /// False on a page that never says when it was updated: a line kept free
  /// for that closed again at every refresh, and the page moved with it.
  final bool showsTime;
  final DateTime? lastUpdated;

  @override
  Widget build(BuildContext context) {
    // Kenya time (EAT), not the device's timezone.
    final updated = lastUpdated == null ? null : kenyaTime(lastUpdated!);
    final today = kenyaTime(DateTime.now());
    // With the day when it is not today: saved data can be days old, and a
    // bare time read as today's (bug audit Care L14).
    final time = updated == null
        ? null
        : updated.year == today.year &&
                updated.month == today.month &&
                updated.day == today.day
            ? formatTime12h(updated)
            : '${updated.day} ${_months[updated.month - 1]}, ${formatTime12h(updated)}';
    return Column(children: [
      RefreshLine(refreshing: refreshing),
      if (offline)
        Container(
          width: double.infinity,
          color: context.care.text.withValues(alpha: .06),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          child: Row(children: [
            Icon(Icons.cloud_off, size: 16, color: context.care.textSub),
            const SizedBox(width: 8),
            Expanded(
                child: Text(time == null
                    ? doctorL10n(context).cacheOffline
                    : doctorL10n(context).cacheOfflineUpdated(time))),
          ]),
        )
      // While refreshing its line is kept free, so the page does not move when
      // the time comes in.
      else if (time != null || (refreshing && showsTime))
        Align(
            alignment: Alignment.centerLeft,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 2),
                child: Text(
                    time == null
                        ? ''
                        : doctorL10n(context).cacheLastUpdated(time),
                    style:
                        TextStyle(fontSize: 11, color: context.care.textSub)))),
    ]);
  }
}
