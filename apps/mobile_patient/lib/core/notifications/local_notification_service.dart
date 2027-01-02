// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'notification_taps.dart';
import '../../l10n/app_localizations.dart';
import 'reminder_alarm.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// The app's two notification sounds (product owner, 2026-11-17: every
/// notification plays one of these, no exceptions). Files are in
/// `android/app/src/main/res/raw/`, kept from resource shrinking by
/// `res/raw/keep.xml`.
class NotificationSounds {
  const NotificationSounds._();

  /// Looping urgent tone: personal reminders and the 15-minute consultation
  /// reminder. Played on the alarm stream, so it rings on silent/vibrate.
  static const urgent =
      RawResourceAndroidNotificationSound('afya_reminder_urgent');

  /// Short tone: every other notification, on the normal notification stream.
  static const quick = RawResourceAndroidNotificationSound('afya_notify_quick');
}

/// Android notification channels used throughout the app.
///
/// A channel's sound and importance are fixed by Android once the channel
/// exists, so the forced-sound channels (2026-11-17) use new `_V2` ids and
/// [legacyIds] are deleted at start-up. The backend names these same ids in
/// its pushes (`notification_transport.rs::android_channel_id`).
class NotificationChannels {
  const NotificationChannels._();

  static const consultationReminders = AndroidNotificationChannel(
    'CONSULTATION_REMINDERS_V2',
    'Consultation reminders',
    description: 'Reminders shortly before a scheduled consultation starts.',
    importance: Importance.max,
    playSound: true,
    sound: NotificationSounds.urgent,
    audioAttributesUsage: AudioAttributesUsage.alarm,
    enableVibration: true,
  );
  static const messages = AndroidNotificationChannel(
    'MESSAGES_V2',
    'Messages',
    description: 'New consultation chat messages.',
    importance: Importance.high,
    playSound: true,
    sound: NotificationSounds.quick,
    enableVibration: true,
  );
  static const appointments = AndroidNotificationChannel(
    'APPOINTMENTS_V2',
    'Appointments',
    description: 'Booking confirmations and consultation outcomes.',
    importance: Importance.high,
    playSound: true,
    sound: NotificationSounds.quick,
    enableVibration: true,
  );
  static const grievance = AndroidNotificationChannel(
    'GRIEVANCE_V2',
    'Grievance updates',
    description: 'Updates on a submitted grievance report.',
    importance: Importance.high,
    playSound: true,
    sound: NotificationSounds.quick,
    enableVibration: true,
  );
  static const general = AndroidNotificationChannel(
    'GENERAL_V2',
    'General',
    description: 'Other account and app notifications.',
    importance: Importance.high,
    playSound: true,
    sound: NotificationSounds.quick,
    enableVibration: true,
  );

  /// Admin-published announcements (ADMIN_CAMPAIGN), always at maximum
  /// importance (product owner, 2026-11-21). The backend names this id in
  /// its pushes for every role (`notification_transport.rs`).
  static const announcements = AndroidNotificationChannel(
    'ANNOUNCEMENTS_V3',
    'Announcements',
    description: 'Messages from the AfyaMkononi team.',
    importance: Importance.max,
    playSound: true,
    sound: NotificationSounds.quick,
    enableVibration: true,
  );

  /// The same channels, named and described in [t]'s language. Ids, sounds
  /// and importance are unchanged (Android fixes those once a channel
  /// exists; only its name and description can be updated). Bug audit B17:
  /// the names in the phone's settings were English only.
  static List<AndroidNotificationChannel> localized(AppLocalizations t) => [
        _named(consultationReminders, t.channelRemindersName,
            t.channelRemindersDesc),
        _named(messages, t.channelMessagesName, t.channelMessagesDesc),
        _named(
            appointments, t.channelAppointmentsName, t.channelAppointmentsDesc),
        _named(grievance, t.channelGrievanceName, t.channelGrievanceDesc),
        _named(general, t.channelGeneralName, t.channelGeneralDesc),
        _named(announcements, t.channelAnnouncementsName,
            t.channelAnnouncementsDesc),
      ];

  static AndroidNotificationChannel _named(
          AndroidNotificationChannel c, String name, String description) =>
      AndroidNotificationChannel(c.id, name,
          description: description,
          groupId: c.groupId,
          importance: c.importance,
          playSound: c.playSound,
          sound: c.sound,
          enableVibration: c.enableVibration,
          vibrationPattern: c.vibrationPattern,
          showBadge: c.showBadge,
          enableLights: c.enableLights,
          ledColor: c.ledColor,
          audioAttributesUsage: c.audioAttributesUsage);

  static const all = [
    consultationReminders,
    messages,
    appointments,
    grievance,
    general,
    announcements,
  ];

  /// Channels replaced by the forced-sound set; deleted at start-up so they
  /// no longer show in the phone's notification settings.
  static const legacyIds = [
    'CONSULTATION_REMINDERS',
    'MESSAGES',
    'APPOINTMENTS',
    'GRIEVANCE',
    'GENERAL',
    'patient_reminder_alarms_v1',
  ];

  /// Maps a backend `notification_type` to the channel it should display on.
  /// Falls through to [general] for any type not explicitly listed here —
  /// a new backend notification kind must never crash delivery, just land
  /// somewhere reasonable until this map is extended.
  ///
  /// As of this writing, direct backend source inspection
  /// (`services/backend/src/services/notification_scheduler.rs` and
  /// `notification_service.rs`) confirms exactly 7 real notification_type
  /// values exist, and every one of them currently targets a Doctor's
  /// `user_id` only (`CONSULTATION_REMINDER_15M`, `DAILY_CONSULTATION_SUMMARY`,
  /// `ARTICLE_STATUS_CHANGED`, `REGISTRATION_VERIFIED`, `REGISTRATION_REJECTED`,
  /// `EARNING_CREDITED`, `PAYOUT_PAID`) — none are patient-targeted today.
  /// `GET /notifications` is a real, generic, patient-callable endpoint, so
  /// this mapping stays forward-compatible for when patient-facing types
  /// (e.g. appointment confirmed, prescription issued, grievance resolved)
  /// are added; booking-hold events below are the first patient-targeted
  /// notification family.
  static AndroidNotificationChannel forType(String notificationType) {
    switch (notificationType) {
      case 'CONSULTATION_REMINDER_15M':
        return consultationReminders;
      case 'NEW_CHAT_MESSAGE':
        return messages;
      case 'BOOKING_HOLD_CREATED':
      case 'BOOKING_HOLD_ONE_MINUTE':
      case 'BOOKING_HOLD_EXPIRED':
        return appointments;
      case 'ADMIN_CAMPAIGN':
        return announcements;
      default:
        return general;
    }
  }
}

/// Thin wrapper around `flutter_local_notifications` + `timezone` — the only
/// place in the app that calls either package directly, so every other
/// module (realtime bridging, background worker, schedule reconciler)
/// depends on this single, testable seam instead of the plugin APIs
/// directly.
class LocalNotificationService {
  const LocalNotificationService._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _initialized = false;
  static Future<void>? _initializing;

  /// Kenya does not observe daylight saving, so a fixed `Africa/Nairobi`
  /// location (rather than the device's own configured timezone) is
  /// deliberately used for every scheduled notification, matching the
  /// Doctor app's convention — a patient whose phone happens to be set to a
  /// different timezone (e.g. while traveling) still gets a consult reminder
  /// anchored to the booked Nairobi-time slot, not local-device time.
  static const String _nairobiLocationName = 'Africa/Nairobi';

  /// Call once at app startup, before any other method here. Idempotent —
  /// a second call is a no-op, so callers (app init, background isolate
  /// entry point) don't need to coordinate who calls it first.
  static Future<void> init() {
    if (_initialized) return Future<void>.value();
    return _initializing ??=
        _initialize().whenComplete(() => _initializing = null);
  }

  static Future<void> _initialize() async {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation(_nairobiLocationName));
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    final initSettings = InitializationSettings(
        android: androidInit, iOS: ReminderAlarm.iPhoneSettings());
    await _plugin.initialize(initSettings,
        onDidReceiveNotificationResponse: (response) {
      // Personal reminder alarms are local and never routed to the
      // server-notification destinations (that would open the inbox).
      if (ReminderAlarm.isReminderPayload(response.payload)) {
        handleReminderAlarmAction(response);
        return;
      }
      NotificationTaps.receive(response.payload);
    }, onDidReceiveBackgroundNotificationResponse: handleReminderAlarmAction);
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp == true &&
        !ReminderAlarm.isReminderPayload(
            launch?.notificationResponse?.payload)) {
      NotificationTaps.receive(launch?.notificationResponse?.payload);
    }
    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    for (final id in NotificationChannels.legacyIds) {
      try {
        await androidImpl?.deleteNotificationChannel(id);
      } catch (_) {
        // Already gone (or never created on this device).
      }
    }
    // Only channels that do not exist yet: an existing channel keeps its
    // name, which may already be translated (a background start-up for a
    // push must not turn it back into English).
    final existing = <String>{};
    try {
      for (final c in await androidImpl?.getNotificationChannels() ??
          const <AndroidNotificationChannel>[]) {
        existing.add(c.id);
      }
    } catch (_) {
      // Unknown: create them all, as before.
    }
    for (final channel in NotificationChannels.all) {
      if (existing.contains(channel.id)) continue;
      await androidImpl?.createNotificationChannel(channel);
    }
    _initialized = true;
  }

  /// Whether a notification on [channelId] is a server notification that
  /// must not stay on screen after sign-out (personal reminder alarms use
  /// their own channel and are kept, like the reminders themselves).
  static bool clearedAtSignOut(String? channelId) =>
      NotificationChannels.all.any((c) => c.id == channelId);

  /// Sign-out and session expiry: removes the server notifications still
  /// showing in the shade, so the next person to pick up the phone does not
  /// see them (bug audit B18). Best effort; reminders are kept.
  static Future<void> clearShownServerNotifications() async {
    try {
      if (_iPhone != null) {
        // The plugin knows only its own notices there, not the pushes.
        await const MethodChannel('hellodoctor/shown_notices')
            .invokeMethod<void>('clear');
        return;
      }
      final androidImpl = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final shown = await androidImpl?.getActiveNotifications() ??
          const <ActiveNotification>[];
      for (final n in shown) {
        final id = n.id;
        if (id == null || !clearedAtSignOut(n.channelId)) continue;
        await _plugin.cancel(id, tag: n.tag);
      }
    } catch (_) {
      // Not available (tests, other platforms): nothing to clear.
    }
  }

  /// Names the channels in [t]'s language in the phone's settings.
  static Future<void> relabelChannels(AppLocalizations t) async {
    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    for (final channel in NotificationChannels.localized(t)) {
      try {
        await androidImpl?.createNotificationChannel(channel);
      } catch (_) {
        // Best effort: an untranslated name is not worth an error.
      }
    }
  }

  /// Android 13+ (API 33) requires this runtime permission before any
  /// notification can be shown. Returns true if granted (or not required on
  /// this OS version/already granted); never throws — a denial is an
  /// ordinary operational state, not an error.
  static Future<bool> requestPermission() async {
    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (androidImpl != null) {
      return await androidImpl.requestNotificationsPermission() ?? true;
    }
    return await _iPhone?.requestPermissions(
            alert: true, badge: true, sound: true) ??
        true;
  }

  /// Whether exact alarm-clock scheduling is allowed; asks once (Android 12+
  /// shows the system "Alarms & reminders" setting) when it is not.
  static Future<bool> requestExactAlarms() async {
    if (await ReminderAlarm.exactAlarmsAllowed(_plugin)) return true;
    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await androidImpl?.requestExactAlarmsPermission();
    return ReminderAlarm.exactAlarmsAllowed(_plugin);
  }

  static IOSFlutterLocalNotificationsPlugin? get _iPhone =>
      _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();

  static Future<bool> areNotificationsEnabled() async {
    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (androidImpl != null) {
      return await androidImpl.areNotificationsEnabled() ?? true;
    }
    return (await _iPhone?.checkPermissions())?.isEnabled ?? true;
  }

  /// Displays an immediate device notification. [id] must be one of the
  /// deterministic ids from `notification_ids.dart` so a duplicate discovery
  /// of the same event can never show twice.
  static Future<void> showNow({
    required int id,
    required AndroidNotificationChannel channel,
    required String title,
    required String body,
    String? payload,
  }) async {
    await _plugin.show(
      id,
      title,
      body,
      NotificationDetails(
        // The channel's own sound, repeated here because Android before 8.0
        // (no channels) takes the sound from each notification.
        android: AndroidNotificationDetails(
          channel.id,
          channel.name,
          channelDescription: channel.description,
          importance: channel.importance,
          priority: channel.importance == Importance.max
              ? Priority.max
              : Priority.high,
          playSound: true,
          sound: channel.sound,
          audioAttributesUsage: channel.audioAttributesUsage,
          enableVibration: true,
          // A notice shown on its push and again by the inbox poll (same id)
          // sounds once.
          onlyAlertOnce: true,
        ),
        // An iPhone plays the file of this name inside the app.
        iOS: DarwinNotificationDetails(
            sound: switch (channel.sound) {
          RawResourceAndroidNotificationSound(:final sound) => '$sound.wav',
          _ => null,
        }),
      ),
      payload: payload,
    );
  }
}
