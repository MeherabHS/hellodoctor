// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../../l10n/app_localizations.dart';
import 'notification_ids.dart';

/// Alarm-style personal reminders (product owner, 2026-11-13: "work like an
/// alarm clock, with sound").
///
/// - Scheduled with Android's alarm-clock mode when exact alarms are allowed,
///   so the alert fires on time even in Doze; otherwise inexact (the reminders
///   screen says so).
/// - Its own channel with the app's urgent tone (product owner, 2026-11-17,
///   replacing the system alarm sound), alarm audio usage, maximum
///   importance and the "insistent" flag: the sound repeats until the patient
///   acts on it, and stops by itself after [ringFor].
/// - Done and Snooze actions work from the notification without opening the
///   app.
/// - Lock-screen privacy is unchanged: the text is hidden on a locked screen
///   (reminder titles can name a treatment). No full-screen takeover, because
///   it would show that text over the lock screen.
/// - On an iPhone it is a notice, not an alarm: the tone plays once, and an app
///   cannot hide the text on the lock screen, so the title is never in it.
class ReminderAlarm {
  const ReminderAlarm._();

  /// v2: the urgent-tone channel (a channel's sound cannot change once
  /// created). Re-arming at sign-in moves existing alarms onto it, and the
  /// v1 channel is deleted at start-up.
  static const channelId = 'patient_reminder_alarms_v2';
  static const doneAction = 'reminder_done';
  static const snoozeAction = 'reminder_snooze';
  static const snoozeFor = Duration(minutes: 10);
  static const ringFor = Duration(minutes: 10);
  static const _payloadKind = 'afya_reminder_alarm';

  /// Android `Notification.FLAG_INSISTENT`: repeat the sound until dismissed.
  static const _flagInsistent = 4;

  static int idFor(String reminderId) =>
      stableNotificationId('patient_reminder:$reminderId');

  /// Most native alarms one reminder can use: one per hour for an hourly
  /// reminder, seven for a weekly one.
  static const maxSlots = 24;

  /// Id of a reminder's [slot]-th native alarm. Slot 0 keeps [idFor], so
  /// reminders armed before multi-slot repeats are still found and cancelled.
  static int slotIdFor(String reminderId, int slot) => slot == 0
      ? idFor(reminderId)
      : stableNotificationId('patient_reminder:$reminderId:$slot');
  static int snoozeIdFor(String reminderId) =>
      stableNotificationId('patient_reminder_snooze:$reminderId');

  /// The quiet "rings in ..." notice before each ring, like an alarm clock's
  /// upcoming-alarm notification (product owner, 2026-12-23: it must show
  /// with the screen on or off). A live countdown to the ring, silent, gone
  /// when the reminder rings.
  static const upcomingChannelId = 'patient_reminder_upcoming';
  static const upcomingLead = Duration(minutes: 30);

  /// Notices prepared ahead per reminder, each a one-off: its countdown
  /// target must be its own ring time, and a repeating notification keeps
  /// the first one. They are topped up whenever reminders are armed (every
  /// app start and every change).
  static const maxUpcoming = 14;
  static const upcomingHorizon = Duration(days: 14);
  static int upcomingIdFor(String reminderId, int n) =>
      stableNotificationId('patient_reminder_upcoming:$reminderId:$n');

  /// Shown in full on the lock screen, so it never carries the reminder's
  /// title (titles can name a treatment): only "Upcoming reminder", the ring
  /// time and the countdown.
  static NotificationDetails upcomingDetails(
          {required String channelName,
          required DateTime ringAt,
          required Duration showFor}) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          upcomingChannelId,
          channelName,
          channelDescription: channelName,
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          category: AndroidNotificationCategory.reminder,
          visibility: NotificationVisibility.public,
          playSound: false,
          enableVibration: false,
          onlyAlertOnce: true,
          showWhen: true,
          when: ringAt.millisecondsSinceEpoch,
          usesChronometer: true,
          chronometerCountDown: true,
          timeoutAfter: showFor.inMilliseconds,
          autoCancel: true,
        ),
      );

  /// An iPhone keeps the 64 next notices of an app and drops the others
  /// without a word.
  static const iPhoneMaxWaiting = 64;

  /// The Done and Snooze buttons of an iPhone belong to a named group that is
  /// set at the start of the app: one for each language.
  static String iPhoneButtons(String doneLabel) =>
      'patient_reminder:$doneLabel';

  static DarwinInitializationSettings iPhoneSettings() =>
      DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: [
            for (final locale in AppLocalizations.supportedLocales)
              if (lookupAppLocalizations(locale) case final l)
                DarwinNotificationCategory(iPhoneButtons(l.reminderAlarmDone),
                    actions: [
                      DarwinNotificationAction.plain(
                          doneAction, l.reminderAlarmDone),
                      DarwinNotificationAction.plain(
                          snoozeAction, l.reminderAlarmSnooze),
                    ])
          ]);

  static NotificationDetails details(
          {required String channelName,
          required String doneLabel,
          required String snoozeLabel}) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: channelName,
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.alarm,
          visibility: NotificationVisibility.private,
          playSound: true,
          sound:
              const RawResourceAndroidNotificationSound('afya_reminder_urgent'),
          audioAttributesUsage: AudioAttributesUsage.alarm,
          enableVibration: true,
          additionalFlags: Int32List.fromList([_flagInsistent]),
          timeoutAfter: ringFor.inMilliseconds,
          autoCancel: true,
          actions: [
            AndroidNotificationAction(doneAction, doneLabel,
                cancelNotification: true),
            AndroidNotificationAction(snoozeAction, snoozeLabel,
                cancelNotification: true),
          ],
        ),
        iOS: DarwinNotificationDetails(
            sound: 'afya_reminder_urgent.wav',
            categoryIdentifier: iPhoneButtons(doneLabel)),
      );

  /// Carries what Snooze needs to show the same alarm again. Stays on the
  /// device inside the notification; never sent anywhere.
  static String payload({
    required String reminderId,
    required String title,
    required String note,
    required String channelName,
    required String doneLabel,
    required String snoozeLabel,
  }) =>
      jsonEncode({
        'kind': _payloadKind,
        'id': reminderId,
        'title': title,
        'note': note,
        'channel': channelName,
        'done': doneLabel,
        'snooze': snoozeLabel,
      });

  static Map<String, dynamic>? decode(String? payload) {
    if (payload == null || !payload.contains(_payloadKind)) return null;
    try {
      final data = jsonDecode(payload);
      if (data is Map<String, dynamic> && data['kind'] == _payloadKind) {
        return data;
      }
    } catch (_) {}
    return null;
  }

  static bool isReminderPayload(String? payload) => decode(payload) != null;

  /// Exact alarm-clock scheduling where allowed, inexact otherwise.
  static Future<bool> exactAlarmsAllowed(
      FlutterLocalNotificationsPlugin plugin) async {
    final android = plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return true;
    return await android.canScheduleExactNotifications() ?? false;
  }

  static Future<void> scheduleOnce(
    FlutterLocalNotificationsPlugin plugin, {
    required int id,
    required DateTime at,
    required Map<String, dynamic> data,
  }) async {
    final exact = await exactAlarmsAllowed(plugin);
    await plugin.zonedSchedule(
      id,
      '${data['title']}',
      '${data['note']}'.isEmpty ? null : '${data['note']}',
      tz.TZDateTime.from(at.toUtc(), tz.UTC),
      details(
          channelName: '${data['channel']}',
          doneLabel: '${data['done']}',
          snoozeLabel: '${data['snooze']}'),
      androidScheduleMode: exact
          ? AndroidScheduleMode.alarmClock
          : AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      payload: jsonEncode(data),
    );
  }
}

/// Handles a reminder alarm's Snooze action, in the foreground or (as the
/// plugin's background entry point) with the app closed. Done needs no work:
/// the action itself dismisses the alarm.
@pragma('vm:entry-point')
Future<void> handleReminderAlarmAction(NotificationResponse response) async {
  if (response.actionId != ReminderAlarm.snoozeAction) return;
  final data = ReminderAlarm.decode(response.payload);
  if (data == null) return;
  tzdata.initializeTimeZones();
  final plugin = FlutterLocalNotificationsPlugin();
  await plugin.initialize(InitializationSettings(
      android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: ReminderAlarm.iPhoneSettings()));
  await ReminderAlarm.scheduleOnce(plugin,
      id: ReminderAlarm.snoozeIdFor('${data['id']}'),
      at: DateTime.now().add(ReminderAlarm.snoozeFor),
      data: data);
}
