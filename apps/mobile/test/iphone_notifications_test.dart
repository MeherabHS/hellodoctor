// The notifications of the iPhone versions (2027-01-02), with the phone's side
// faked: what the plugins are told, not what a real iPhone does with it.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/notifications/local_notification_service.dart';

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
}
