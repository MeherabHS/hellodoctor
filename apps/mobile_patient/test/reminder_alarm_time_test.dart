// Bug audit F12 (2026-12-22): alarms were armed in UTC, so a monthly
// reminder between 00:00 and 02:59 (Kenya, UTC+3) matched the UTC day of the
// month: the day before, which also drifts across 30- and 31-day months.
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/features/patient/reminders/reminder_services.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

void main() {
  setUpAll(tzdata.initializeTimeZones);

  test('a ring just after midnight keeps its Kenyan calendar day', () {
    // 01:00 on 1 January 2027 in Nairobi.
    final first = reminderAlarmTime(DateTime.utc(2026, 12, 31, 22));
    expect([first.year, first.month, first.day, first.hour], [2027, 1, 1, 1]);
    // 00:30 on 30 November 2026 in Nairobi.
    final thirtieth = reminderAlarmTime(DateTime.utc(2026, 11, 29, 21, 30));
    expect([thirtieth.month, thirtieth.day, thirtieth.hour, thirtieth.minute],
        [11, 30, 0, 30]);
    // 02:59 on 31 December 2026 in Nairobi.
    final last = reminderAlarmTime(DateTime.utc(2026, 12, 30, 23, 59));
    expect([last.day, last.hour, last.minute], [31, 2, 59]);
    expect(first.location.name, 'Africa/Nairobi');
  });

  test('the instant is unchanged', () {
    final ring = DateTime.utc(2026, 12, 31, 22);
    expect(reminderAlarmTime(ring).isAtSameMomentAs(ring), isTrue);
  });
}
