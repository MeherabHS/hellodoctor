// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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
      required this.snoozeLabel});
  final String channelName, doneLabel, snoozeLabel;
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
  Future<void> schedule(Reminder reminder,
      {required ReminderAlertText text, required DateTime now});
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
      {required ReminderAlertText text, required DateTime now}) async {
    await LocalNotificationService.init();
    await cancel(reminder.id);
    if (!reminder.enabled) return;
    final exact = await ReminderAlarm.exactAlarmsAllowed(_plugin);
    final payload = ReminderAlarm.payload(
        reminderId: reminder.id,
        title: reminder.title,
        note: reminder.note,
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
    final rings = reminder.firstRings(now);
    for (var slot = 0;
        slot < rings.length && slot < ReminderAlarm.maxSlots;
        slot++) {
      await _plugin.zonedSchedule(
        ReminderAlarm.slotIdFor(reminder.id, slot),
        reminder.title,
        reminder.note.isEmpty ? null : reminder.note,
        reminderAlarmTime(rings[slot]),
        ReminderAlarm.details(
            channelName: text.channelName,
            doneLabel: text.doneLabel,
            snoozeLabel: text.snoozeLabel),
        androidScheduleMode: exact
            ? AndroidScheduleMode.alarmClock
            : AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: payload,
        matchDateTimeComponents: match,
      );
    }
  }

  @override
  Future<void> cancel(String reminderId) async {
    for (var slot = 0; slot < ReminderAlarm.maxSlots; slot++) {
      await _plugin.cancel(ReminderAlarm.slotIdFor(reminderId, slot));
    }
    await _plugin.cancel(ReminderAlarm.snoozeIdFor(reminderId));
  }
}

/// A ring's alarm time in Nairobi time. Repeats match the clock and calendar
/// parts of this time, so a monthly reminder at 01:00 on the 1st repeats on
/// the 1st. In UTC it was 22:00 on the last day of the month before, and the
/// repeat drifted across 30- and 31-day months (bug audit F12). Kenya has no
/// daylight saving, so the time of day never shifts.
tz.TZDateTime reminderAlarmTime(DateTime ring) =>
    tz.TZDateTime.from(ring, tz.getLocation('Africa/Nairobi'));
