// Product owner, 2026-12-23: "rings in x minute has to come out as notif as
// well ... it has to work on screen off screen both, as a simple alarm clock
// works". Before each ring a quiet notice counts down to it, readable on the
// lock screen, and goes when the reminder rings.
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/reminder_alarm.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_models.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_services.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

Reminder _reminder(DateTime at, ReminderRepeat repeat) => Reminder(
    id: 'r1',
    category: ReminderCategory.art,
    title: 'Take my ART medication',
    at: at,
    repeat: repeat);

void main() {
  setUpAll(() async {
    tzdata.initializeTimeZones();
    await initializeDateFormatting('en');
  });
  final now = DateTime(2026, 12, 23, 9);

  group('which rings get a notice', () {
    test('a daily reminder: the next 14 rings, one a day', () {
      final rings = upcomingRings(
          _reminder(DateTime(2026, 12, 20, 20), ReminderRepeat.daily), now);
      expect(rings, hasLength(ReminderAlarm.maxUpcoming));
      expect(rings.first, DateTime(2026, 12, 23, 20));
      expect(rings[1], DateTime(2026, 12, 24, 20));
    });

    test('a one-off reminder: only its ring; a past one: none', () {
      expect(
          upcomingRings(
              _reminder(DateTime(2026, 12, 23, 9, 20), ReminderRepeat.once),
              now),
          [DateTime(2026, 12, 23, 9, 20)]);
      expect(
          upcomingRings(
              _reminder(DateTime(2026, 12, 22, 9), ReminderRepeat.once), now),
          isEmpty);
    });

    test('never beyond the horizon', () {
      final rings = upcomingRings(
          _reminder(DateTime(2026, 12, 20, 20), ReminderRepeat.monthly), now);
      expect(rings, isEmpty, reason: 'next monthly ring is 20 January');
    });
  });

  group('the notice itself', () {
    final ringAt = DateTime(2026, 12, 23, 20);
    final android = ReminderAlarm.upcomingDetails(
            channelName: 'Upcoming reminders',
            ringAt: ringAt,
            showFor: ReminderAlarm.upcomingLead)
        .android!;

    test('counts down live to the ring and goes when it rings', () {
      expect(android.usesChronometer, isTrue);
      expect(android.chronometerCountDown, isTrue);
      expect(android.when, ringAt.millisecondsSinceEpoch);
      expect(android.timeoutAfter, ReminderAlarm.upcomingLead.inMilliseconds);
    });

    test('silent, and readable on the lock screen (screen off)', () {
      expect(android.playSound, isFalse);
      expect(android.enableVibration, isFalse);
      expect(android.visibility, NotificationVisibility.public);
      expect(android.importance, Importance.defaultImportance);
    });

    test('never names the reminder, so the lock screen stays private', () {
      const text = ReminderAlertText(
          channelName: 'Personal reminders',
          doneLabel: 'Done',
          snoozeLabel: 'Snooze 10 min');
      expect(text.upcomingTitle, 'Upcoming reminder');
      // intl puts a narrow no-break space before PM.
      expect(text.ringsAt(ringAt).replaceAll(' ', ' '), 'Rings at 8:00 PM');
      expect('${text.upcomingTitle} ${text.ringsAt(ringAt)}',
          isNot(contains('ART')));
    });
  });
}
