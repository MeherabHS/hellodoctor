// Edge cases 2027-01-01, on the real scheduler with the phone's side faked:
// EC-03, a repeating reminder rang before its start date; EC-04, a snoozed
// ring was lost when the app was opened.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/reminder_alarm.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_services.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminders_cubit.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

const _text = ReminderAlertText(
    channelName: 'Personal reminders',
    doneLabel: 'Done',
    snoozeLabel: 'Snooze 10 min');

class _Store implements ReminderStore {
  _Store(this.items);
  final List<Reminder> items;
  @override
  Future<List<Reminder>> load(String userId) async => items;
  @override
  Future<void> save(String userId, List<Reminder> reminders) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tzdata.initializeTimeZones();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'initialize' || 'canScheduleExactNotifications' => true,
        _ => null,
      };
    });
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Reminder reminder(DateTime at, ReminderRepeat repeat,
          {Set<int> weekdays = const {}}) =>
      Reminder(
          id: 'r1',
          category: ReminderCategory.art,
          title: 'Take my medication',
          at: at,
          repeat: repeat,
          weekdays: weekdays);

  Set<int> ringIds() => {
        for (var slot = 0; slot < ReminderAlarm.maxSlots; slot++)
          ReminderAlarm.slotIdFor('r1', slot)
      };

  /// The ring alarms as Android's plugin will set them: when the first one
  /// rings, and how it goes on (null: once). Mirrors
  /// `getNextFireDateMatchingDateTimeComponents`, which counts from today.
  List<({DateTime first, String? repeats, String mode})> alarms(DateTime now) {
    final found = <({DateTime first, String? repeats, String mode})>[];
    for (final call in calls) {
      final a = call.arguments;
      if (a is! Map || !ringIds().contains(a['id'])) continue;
      final mode = '${(a['platformSpecifics'] as Map?)?['scheduleMode']}';
      if (call.method == 'periodicallyShowWithDuration') {
        found.add((
          first: DateTime.fromMillisecondsSinceEpoch(a['calledAt'] as int),
          repeats: '${Duration(milliseconds: a['repeatIntervalMilliseconds'])}',
          mode: mode
        ));
      } else if (call.method == 'zonedSchedule') {
        final at = DateTime.parse('${a['scheduledDateTime']}+03:00').toLocal();
        final match = a['matchDateTimeComponents'] as int?;
        var first = at;
        if (match != null) {
          first = DateTime(now.year, now.month, now.day, at.hour, at.minute);
          bool fits() =>
              !first.isBefore(now) &&
              switch (DateTimeComponents.values[match]) {
                DateTimeComponents.time => true,
                DateTimeComponents.dayOfWeekAndTime =>
                  first.weekday == at.weekday,
                _ => first.day == at.day,
              };
          while (!fits()) {
            first = DateTime(
                first.year, first.month, first.day + 1, at.hour, at.minute);
          }
        }
        found.add((
          first: first,
          repeats: match == null ? null : DateTimeComponents.values[match].name,
          mode: mode
        ));
      }
    }
    return found..sort((a, b) => a.first.compareTo(b.first));
  }

  Future<void> arm(Reminder r, DateTime now) =>
      LocalReminderScheduler().schedule(r, text: _text, now: now);

  final now = DateTime.now();
  DateTime inDays(int days, [int hour = 8]) =>
      DateTime(now.year, now.month, now.day + days, hour);

  test('a daily reminder first rings on its start date, then every day',
      () async {
    await arm(reminder(inDays(10), ReminderRepeat.daily), now);
    final a = alarms(now).single;
    expect(a.first, inDays(10));
    expect(a.repeats, '${const Duration(days: 1)}');
    // In alarm-clock mode the plugin would hand this repeat to Android's
    // inexact one, which rings late.
    expect(a.mode, AndroidScheduleMode.exactAllowWhileIdle.name);
  });

  test('chosen weekdays and hours wait for the start date too', () async {
    await arm(
        reminder(inDays(20), ReminderRepeat.weekly, weekdays: {1, 4}), now);
    final weekly = alarms(now);
    expect(weekly, hasLength(2));
    expect(weekly.first.first.isBefore(inDays(20)), isFalse);
    expect({for (final a in weekly) a.first.weekday}, {1, 4});
    expect({for (final a in weekly) a.repeats}, {'${const Duration(days: 7)}'});

    calls.clear();
    await arm(reminder(inDays(5), ReminderRepeat.hourly), now);
    expect(alarms(now).first.first, inDays(5));
  });

  test('a monthly reminder rings in none of the months before its start',
      () async {
    final start = DateTime(now.year, now.month + 3, 5, 8);
    await arm(reminder(start, ReminderRepeat.monthly), now);
    final months = alarms(now);
    expect(months.first.first, start);
    expect(months[1].first, DateTime(start.year, start.month + 1, 5, 8));
    expect(months, hasLength(ReminderAlarm.maxSlots));
  });

  test('a reminder that has started is armed as before', () async {
    for (final (repeat, name) in [
      (ReminderRepeat.daily, 'time'),
      (ReminderRepeat.weekly, 'dayOfWeekAndTime'),
      (ReminderRepeat.monthly, 'dayOfMonthAndTime'),
    ]) {
      calls.clear();
      final r = reminder(inDays(-40), repeat);
      await arm(r, now);
      final a = alarms(now).single;
      expect(a.first, r.nextAlert(now));
      expect(a.repeats, name);
      expect(a.mode, AndroidScheduleMode.alarmClock.name);
    }
  });

  test('opening the app keeps a snoozed ring; changing the reminder ends it',
      () async {
    final snooze = ReminderAlarm.snoozeIdFor('r1');
    bool ended() => calls.any(
        (c) => c.method == 'cancel' && (c.arguments as Map)['id'] == snooze);
    final r = reminder(inDays(-3), ReminderRepeat.daily);
    final session = ReminderSession(store: _Store([r]));
    await session.start('user-a', _text);
    expect(alarms(now), isNotEmpty);
    expect(ended(), isFalse);

    await arm(r, now);
    expect(ended(), isTrue);
    calls.clear();
    await session.end('user-a');
    expect(ended(), isTrue, reason: 'signed out');
  });
}
