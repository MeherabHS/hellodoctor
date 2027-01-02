// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../../core/notifications/local_notification_service.dart';
import '../../../core/notifications/reminder_alarm.dart';
import 'reminder_models.dart';

/// Where a patient's reminders are kept.
abstract class ReminderStore {
  Future<List<Reminder>> load(String userId);
  Future<void> save(String userId, List<Reminder> reminders);
}

/// Encrypted, on-device storage. Reminder titles can name a treatment, so
/// they are kept in the platform keystore-backed secure storage, never in
/// plain preferences or a generic cache.
///
/// It uses its own storage file, separate from the session tokens: signing
/// out clears the token file, and a patient's reminders should still be
/// there when the same account signs back in. Each account has its own key,
/// so one account never sees another's reminders.
class SecureReminderStore implements ReminderStore {
  SecureReminderStore([FlutterSecureStorage? storage])
      : _storage = storage ??
            const FlutterSecureStorage(
                aOptions: AndroidOptions(
                    sharedPreferencesName: reminderSecureStorageFile));

  /// Named on every call; see `sessionSecureStorage` in api_client.dart for
  /// why an unnamed store would read the wrong file.
  static const reminderSecureStorageFile = 'afya_patient_reminders_v1';
  final FlutterSecureStorage _storage;

  String _key(String userId) => 'reminders_$userId';

  @override
  Future<List<Reminder>> load(String userId) async =>
      Reminder.decodeList(await _storage.read(key: _key(userId)));

  @override
  Future<void> save(String userId, List<Reminder> reminders) =>
      _storage.write(key: _key(userId), value: Reminder.encodeList(reminders));
}

/// Localized text an alarm needs (channel name and action labels).
class ReminderAlertText {
  const ReminderAlertText(
      {required this.channelName,
      required this.doneLabel,
      required this.snoozeLabel,
      this.upcomingChannelName = 'Upcoming reminders',
      this.upcomingTitle = 'Upcoming reminder',
      this.ringsAtTemplate = 'Rings at {time}',
      this.privateTitle = 'Your reminder',
      this.privateNote = 'Open AfyaMkononi to see it.',
      this.locale = 'en'});
  final String channelName, doneLabel, snoozeLabel;

  /// The "rings in ..." notice (see [ReminderAlarm.upcomingDetails]).
  final String upcomingChannelName, upcomingTitle;

  /// "Rings at {time}"; {time} is the ring time in [locale].
  final String ringsAtTemplate;

  /// What an iPhone shows instead of the reminder's own words, which can name
  /// a treatment: it may show a notice in full on the lock screen.
  final String privateTitle, privateNote;
  final String locale;
  String ringsAt(DateTime at) {
    String time;
    try {
      time = DateFormat.jm(locale).format(at);
    } catch (_) {
      // Locale data not loaded: a plain 24-hour time still says when.
      time = '${at.hour}:${at.minute.toString().padLeft(2, '0')}';
    }
    return ringsAtTemplate.replaceAll('{time}', time);
  }
}

/// The rings that get a "rings in ..." notice: the next ones within
/// [ReminderAlarm.upcomingHorizon], at most [ReminderAlarm.maxUpcoming].
List<DateTime> upcomingRings(Reminder reminder, DateTime now) {
  final rings = <DateTime>[];
  final until = now.add(ReminderAlarm.upcomingHorizon);
  var from = now;
  while (rings.length < ReminderAlarm.maxUpcoming) {
    final next = reminder.nextAlert(from);
    if (next == null || next.isAfter(until) || !next.isAfter(from)) break;
    rings.add(next);
    from = next;
  }
  return rings;
}

/// Schedules and cancels the device alerts for reminders.
abstract class ReminderScheduler {
  /// Whether the system will show this app's notifications. Asks the user
  /// when the platform requires a runtime permission.
  Future<bool> ensurePermission();

  /// Whether alarms can fire at the exact time (Android "Alarms &
  /// reminders"). Asks once when they cannot. When false, alerts may be a
  /// few minutes late and the reminders screen says so.
  Future<bool> ensureExactAlarms();

  /// Whether exact alarms are allowed right now, without asking.
  Future<bool> exactAlarmsAllowed();

  /// Sets the reminder's alarms anew. A ring the patient snoozed ends with
  /// it, as the reminder was changed, unless [keepSnooze].
  Future<void> schedule(Reminder reminder,
      {required ReminderAlertText text,
      required DateTime now,
      bool keepSnooze = false});
  Future<void> cancel(String reminderId);
}

/// Alarm-style local notifications (see [ReminderAlarm]): exact alarm-clock
/// timing where allowed, the system alarm sound repeating until Done or
/// Snooze, text hidden on a locked screen, no network needed.
class LocalReminderScheduler implements ReminderScheduler {
  LocalReminderScheduler([FlutterLocalNotificationsPlugin? plugin])
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();
  final FlutterLocalNotificationsPlugin _plugin;

  static int idFor(String reminderId) => ReminderAlarm.idFor(reminderId);

  @override
  Future<bool> ensurePermission() async {
    await LocalNotificationService.init();
    return LocalNotificationService.requestPermission();
  }

  @override
  Future<bool> ensureExactAlarms() async {
    await LocalNotificationService.init();
    return LocalNotificationService.requestExactAlarms();
  }

  @override
  Future<bool> exactAlarmsAllowed() async {
    await LocalNotificationService.init();
    return ReminderAlarm.exactAlarmsAllowed(_plugin);
  }

  @override
  Future<void> schedule(Reminder reminder,
      {required ReminderAlertText text,
      required DateTime now,
      bool keepSnooze = false}) async {
    await LocalNotificationService.init();
    await _cancelRings(reminder.id);
    if (!keepSnooze) await _cancelSnooze(reminder.id);
    if (!reminder.enabled) return;
    final exact = await ReminderAlarm.exactAlarmsAllowed(_plugin);
    final iPhone = defaultTargetPlatform == TargetPlatform.iOS;
    final title = iPhone ? text.privateTitle : reminder.title;
    final note = iPhone ? text.privateNote : reminder.note;
    final payload = ReminderAlarm.payload(
        reminderId: reminder.id,
        title: title,
        note: note,
        channelName: text.channelName,
        doneLabel: text.doneLabel,
        snoozeLabel: text.snoozeLabel);
    final match = switch (reminder.repeat) {
      ReminderRepeat.once => null,
      ReminderRepeat.daily || ReminderRepeat.hourly => DateTimeComponents.time,
      ReminderRepeat.weekly => DateTimeComponents.dayOfWeekAndTime,
      ReminderRepeat.monthly => DateTimeComponents.dayOfMonthAndTime,
    };
    // One native alarm per ring: a weekly reminder has one per chosen day,
    // an hourly one has one per daily ring time. Each repeats on its own
    // (Android re-arms it when it fires), so the loop keeps going with the
    // app closed. Nothing is left for the app to top up later.
    var rings = reminder.firstRings(now);
    // A repeat that matches the clock or the calendar counts from today,
    // whatever its first date says: a daily reminder set to start next week
    // rang tomorrow (edge cases 2027-01-01, EC-03). One that starts later
    // than its first match gets another kind of alarm, until the app is next
    // opened after the start and sets the usual one.
    final period = switch (reminder.repeat) {
      ReminderRepeat.once => null,
      ReminderRepeat.daily || ReminderRepeat.hourly => const Duration(days: 1),
      ReminderRepeat.weekly => const Duration(days: 7),
      ReminderRepeat.monthly => const Duration(days: 28),
    };
    bool waits(DateTime ring) =>
        period != null && ring.difference(now) > period;
    final monthly = reminder.repeat == ReminderRepeat.monthly;
    // Months differ in length: one alarm for each coming month. An iPhone has
    // no repeat that starts later: one alarm for each coming ring.
    final oneByOne = monthly
        ? rings.isNotEmpty && waits(rings.first)
        : iPhone && rings.any(waits);
    if (oneByOne) {
      if (!monthly) rings = [rings.reduce((a, b) => a.isBefore(b) ? a : b)];
      while (rings.length < ReminderAlarm.maxSlots) {
        final next = reminder.nextAlert(rings.last);
        if (next == null) break;
        rings = [...rings, next];
      }
    }
    final details = ReminderAlarm.details(
        channelName: text.channelName,
        doneLabel: text.doneLabel,
        snoozeLabel: text.snoozeLabel);
    if (iPhone) {
      final waiting = (await _plugin.pendingNotificationRequests()).length;
      if (waiting + rings.length > ReminderAlarm.iPhoneMaxWaiting) {
        // The screen then says that this reminder will not ring.
        throw StateError('No room for another reminder on this iPhone');
      }
    }
    for (var slot = 0;
        slot < rings.length && slot < ReminderAlarm.maxSlots;
        slot++) {
      if (!monthly && !oneByOne && waits(rings[slot])) {
        // Repeats at a fixed interval, counted from the moment the plugin
        // takes for "now": here the first ring. Kenya has no daylight
        // saving, so the hour stays. Not in alarm-clock mode, which the
        // plugin would turn into Android's inexact repeat.
        await withClock(
            Clock.fixed(rings[slot]),
            () => _plugin.periodicallyShowWithDuration(
                ReminderAlarm.slotIdFor(reminder.id, slot),
                title,
                note.isEmpty ? null : note,
                period!,
                details,
                androidScheduleMode: exact
                    ? AndroidScheduleMode.exactAllowWhileIdle
                    : AndroidScheduleMode.inexactAllowWhileIdle,
                payload: payload));
        continue;
      }
      await _plugin.zonedSchedule(
        ReminderAlarm.slotIdFor(reminder.id, slot),
        title,
        note.isEmpty ? null : note,
        reminderAlarmTime(rings[slot]),
        details,
        androidScheduleMode: exact
            ? AndroidScheduleMode.alarmClock
            : AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: payload,
        matchDateTimeComponents: rings.length > 1 && oneByOne ? null : match,
      );
    }
    // No countdown on an iPhone, and the notice would stay after the ring.
    if (iPhone) return;
    // The countdown notices are extra: a failure here (for example the
    // system's alarm limit) must not mark the reminder itself as failed.
    try {
      await _scheduleUpcoming(reminder, text: text, now: now, exact: exact);
    } catch (_) {}
  }

  /// One quiet "rings in ..." notice per coming ring, shown
  /// [ReminderAlarm.upcomingLead] before it (at once when the ring is
  /// sooner) and gone when it rings.
  Future<void> _scheduleUpcoming(Reminder reminder,
      {required ReminderAlertText text,
      required DateTime now,
      required bool exact}) async {
    final rings = upcomingRings(reminder, now);
    // Reminders can be armed before the app's localizations load (at start,
    // or from the preview): load the time format so "Rings at" shows a full
    // time such as "8:00 PM", not the plain fallback.
    try {
      await initializeDateFormatting(text.locale);
    } catch (_) {}
    for (var n = 0; n < rings.length; n++) {
      final ringAt = rings[n];
      final showAt = ringAt.subtract(ReminderAlarm.upcomingLead);
      final id = ReminderAlarm.upcomingIdFor(reminder.id, n);
      final body = text.ringsAt(ringAt);
      if (!showAt.isAfter(now)) {
        await _plugin.show(
            id,
            text.upcomingTitle,
            body,
            ReminderAlarm.upcomingDetails(
                channelName: text.upcomingChannelName,
                ringAt: ringAt,
                showFor: ringAt.difference(now)));
        continue;
      }
      await _plugin.zonedSchedule(
        id,
        text.upcomingTitle,
        body,
        reminderAlarmTime(showAt),
        ReminderAlarm.upcomingDetails(
            channelName: text.upcomingChannelName,
            ringAt: ringAt,
            showFor: ReminderAlarm.upcomingLead),
        androidScheduleMode: exact
            ? AndroidScheduleMode.exactAllowWhileIdle
            : AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
    }
  }

  @override
  Future<void> cancel(String reminderId) async {
    await _cancelRings(reminderId);
    await _cancelSnooze(reminderId);
  }

  Future<void> _cancelSnooze(String reminderId) =>
      _plugin.cancel(ReminderAlarm.snoozeIdFor(reminderId));

  Future<void> _cancelRings(String reminderId) async {
    for (var slot = 0; slot < ReminderAlarm.maxSlots; slot++) {
      await _plugin.cancel(ReminderAlarm.slotIdFor(reminderId, slot));
    }
    for (var n = 0; n < ReminderAlarm.maxUpcoming; n++) {
      await _plugin.cancel(ReminderAlarm.upcomingIdFor(reminderId, n));
    }
  }
}

/// A ring's alarm time in Nairobi time. Repeats match the clock and calendar
/// parts of this time, so a monthly reminder at 01:00 on the 1st repeats on
/// the 1st. In UTC it was 22:00 on the last day of the month before, and the
/// repeat drifted across 30- and 31-day months (bug audit F12). Kenya has no
/// daylight saving, so the time of day never shifts.
tz.TZDateTime reminderAlarmTime(DateTime ring) =>
    tz.TZDateTime.from(ring, tz.getLocation('Africa/Nairobi'));
