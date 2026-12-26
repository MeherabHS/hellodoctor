// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import '../l10n/kenya_time.dart';
import '../utils/time_format.dart';

/// "Today", "Tomorrow", "Yesterday" or "Thu 20 Nov", in Kenya time — the same day
/// labels the Peer Navigator chat uses. Used for when a consultation chat
/// opens and stops accepting messages.
/// "Tomorrow, 2:00 PM", in Kenya time.
String consultationChatTime(AppLocalizations l, DateTime instant) =>
    '${consultationChatDayLabel(l, instant)}, '
    '${formatTime12h(kenyaTime(instant))}';

String consultationChatDayLabel(AppLocalizations l, DateTime instant) {
  final day = kenyaTime(instant);
  final today = kenyaTime(DateTime.now());
  final diff = DateTime(today.year, today.month, today.day)
      .difference(DateTime(day.year, day.month, day.day))
      .inDays;
  return switch (diff) {
    -1 => l.peerTomorrow,
    0 => l.peerToday,
    1 => l.peerYesterday,
    _ => DateFormat('EEE d MMM', l.localeName).format(day),
  };
}
