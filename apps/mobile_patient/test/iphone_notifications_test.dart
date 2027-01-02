// The notifications of the iPhone versions (2027-01-02), with the phone's side
// faked: what the plugins are told, not what a real iPhone does with it.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/local_notification_service.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/reminder_alarm.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_services.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
  const shown = MethodChannel('hellodoctor/shown_notices');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  var allowed = false;
  var waiting = 0;

  setUp(() {
    calls.clear();
    allowed = false;
    waiting = 0;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    IOSFlutterLocalNotificationsPlugin.registerWith();
    Future<Object?> answer(MethodCall call) async {
      calls.add(call);
      return switch (call.method) {
        'initialize' => true,
        'requestPermissions' => allowed,
        'checkPermissions' => {'isEnabled': allowed},
        'pendingNotificationRequests' => [
            for (var i = 0; i < waiting; i++)
              {'id': i, 'title': '', 'body': '', 'payload': ''}
          ],
        _ => null,
      };
    }

    messenger.setMockMethodCallHandler(plugin, answer);
    messenger.setMockMethodCallHandler(shown, answer);
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(plugin, null);
    messenger.setMockMethodCallHandler(shown, null);
  });

  Map<dynamic, dynamic> phonePart(MethodCall call) =>
      (call.arguments as Map)['platformSpecifics'] as Map;

  test('the app asks for real notices, and knows when they are refused',
      () async {
    expect(await LocalNotificationService.requestPermission(), false);
    final asked = calls.single.arguments as Map;
    expect(
        [asked['alert'], asked['sound'], asked['badge']], everyElement(isTrue));
    // "Provisional" notices arrive without a sound and without showing.
    expect(asked['provisional'], false);
    expect(await LocalNotificationService.areNotificationsEnabled(), false);
    allowed = true;
    expect(await LocalNotificationService.areNotificationsEnabled(), true);
  });

  test('every notice has its own sound', () async {
    for (final (channel, sound) in [
      (NotificationChannels.messages, 'afya_notify_quick.wav'),
      (NotificationChannels.announcements, 'afya_notify_quick.wav'),
      (NotificationChannels.consultationReminders, 'afya_reminder_urgent.wav'),
    ]) {
      calls.clear();
      await LocalNotificationService.showNow(
          id: 1, channel: channel, title: 't', body: 'b');
      expect(phonePart(calls.singleWhere((c) => c.method == 'show'))['sound'],
          sound);
    }
  });

  test('signing out takes the notices of the server off the phone', () async {
    await LocalNotificationService.clearShownServerNotifications();
    expect(calls.map((c) => c.method), ['clear']);
  });

  group('reminders', () {
    tzdata.initializeTimeZones();
    const text = ReminderAlertText(
        channelName: 'Personal reminders',
        doneLabel: 'Done',
        snoozeLabel: 'Snooze 10 min');
    final now = DateTime(2027, 1, 2, 9);
    Reminder reminder(DateTime at, ReminderRepeat repeat,
            {Set<int> weekdays = const {}}) =>
        Reminder(
            id: 'r1',
            category: ReminderCategory.art,
            title: 'Take my ARVs',
            note: 'One tablet',
            at: at,
            repeat: repeat,
            weekdays: weekdays);
    Future<List<Map<dynamic, dynamic>>> set(Reminder r) async {
      calls.clear();
      await LocalReminderScheduler().schedule(r, text: text, now: now);
      expect(calls.map((c) => c.method),
          isNot(contains('periodicallyShowWithDuration')));
      return [
        for (final c in calls)
          if (c.method == 'zonedSchedule') c.arguments as Map
      ];
    }

    // Kenyan time, whatever the clock of the computer.
    String kenyan(DateTime at) =>
        reminderAlarmTime(at).toIso8601String().substring(0, 16);

    test('never carry their own words, and ring with the urgent tone',
        () async {
      final ring =
          (await set(reminder(DateTime(2027, 1, 2, 20), ReminderRepeat.daily)))
              .single;
      expect(ring['title'], 'Your reminder');
      expect('$ring', isNot(contains('ARV')));
      expect('$ring', isNot(contains('tablet')));
      final phone = ring['platformSpecifics'] as Map;
      expect(phone['sound'], 'afya_reminder_urgent.wav');
      expect(phone['categoryIdentifier'], ReminderAlarm.iPhoneButtons('Done'));
      expect(ring['matchDateTimeComponents'], DateTimeComponents.time.index);
    });

    test('have Done and Snooze in both languages', () {
      final groups = ReminderAlarm.iPhoneSettings().notificationCategories;
      expect(groups, hasLength(2));
      expect(groups.map((g) => g.identifier).toSet(), hasLength(2));
      for (final group in groups) {
        expect(group.identifier, startsWith('patient_reminder'));
        expect(group.actions.map((a) => a.identifier),
            [ReminderAlarm.doneAction, ReminderAlarm.snoozeAction]);
      }
    });

    test('that start later ring from that day, each ring once', () async {
      final rings =
          await set(reminder(DateTime(2027, 1, 9, 20), ReminderRepeat.daily));
      expect(rings, hasLength(ReminderAlarm.maxSlots));
      expect(rings.first['scheduledDateTime'],
          startsWith(kenyan(DateTime(2027, 1, 9, 20))));
      expect(rings[1]['scheduledDateTime'],
          startsWith(kenyan(DateTime(2027, 1, 10, 20))));
      expect(
          rings.map((r) => r['matchDateTimeComponents']), everyElement(isNull));
      expect(rings.map((r) => r['id']).toSet(), hasLength(rings.length));
    });

    test('over the limit of the phone are refused, not silently lost',
        () async {
      final r = reminder(DateTime(2027, 1, 2, 20), ReminderRepeat.daily);
      waiting = ReminderAlarm.iPhoneMaxWaiting - 1;
      expect(await set(r), hasLength(1));
      waiting = ReminderAlarm.iPhoneMaxWaiting;
      await expectLater(set(r), throwsStateError);
      expect(calls.map((c) => c.method), isNot(contains('zonedSchedule')));
    });
  });
}
