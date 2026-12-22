import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/local_notification_service.dart';
import 'package:hellodoctor_mobile_patient/core/notifications/reminder_alarm.dart';
import 'package:hellodoctor_mobile_patient/l10n/app_localizations.dart';

// B17 (bug audit 2026-12-22): the notification channel names in the phone's
// settings were English only.
void main() {
  test('channels are named in the chosen language; nothing else changes', () {
    final sw = NotificationChannels.localized(
        lookupAppLocalizations(const Locale('sw')));
    expect(sw.map((c) => c.id), NotificationChannels.all.map((c) => c.id));
    for (var i = 0; i < sw.length; i++) {
      final original = NotificationChannels.all[i];
      expect(sw[i].name, isNot(original.name), reason: original.id);
      expect(sw[i].importance, original.importance);
      expect(sw[i].sound?.sound, original.sound?.sound);
      expect(sw[i].audioAttributesUsage, original.audioAttributesUsage);
    }
    final en = NotificationChannels.localized(
        lookupAppLocalizations(const Locale('en')));
    expect(en.map((c) => c.name), NotificationChannels.all.map((c) => c.name),
        reason: 'English names are unchanged');
  });

  // B18 (bug audit 2026-12-22): server notifications stayed in the shade
  // after sign-out. Reminder alarms are kept, like the reminders themselves.
  test('sign-out clears server notifications, never reminder alarms', () {
    for (final channel in NotificationChannels.all) {
      expect(LocalNotificationService.clearedAtSignOut(channel.id), isTrue,
          reason: channel.id);
    }
    expect(LocalNotificationService.clearedAtSignOut(ReminderAlarm.channelId),
        isFalse);
    expect(LocalNotificationService.clearedAtSignOut(null), isFalse);
  });
}
