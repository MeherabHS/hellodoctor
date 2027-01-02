import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_cubit.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_models.dart';
import 'package:hellodoctor_mobile_patient/features/notifications/notification_repository.dart';

class _Inbox extends NotificationRepository {
  _Inbox() : super(ApiClient(dio: Dio()));
  List<NotificationDto> rows = [];
  @override
  Future<List<NotificationDto>> list({int? offset, int? limit}) async => rows;
  @override
  Future<int> unreadCount() async => rows.length;
}

/// Edge cases 2027-01-01, EC-19: a phone that was offline for three hours
/// announced "Your consultation starts in 15 minutes" when it came back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  NotificationDto notice(String id, String type, Duration ago,
          {int? ttl, Duration? due, String status = 'DELIVERED'}) =>
      NotificationDto.fromJson({
        'id': id,
        'user_id': 'u1',
        'notification_type': type,
        'title': id,
        'body': 'text',
        'delivery_status': status,
        'created_at': DateTime.now().toUtc().subtract(ago).toIso8601String(),
        if (due != null)
          'scheduled_for':
              DateTime.now().toUtc().subtract(due).toIso8601String(),
        'ttl_seconds': ttl,
      });

  /// The titles of the notices this app shows on the phone.
  List<String> watchPhone() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final shown = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'show') shown.add((call.arguments as Map)['title']);
      return call.method == 'initialize' ? true : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return shown;
  }

  test('a notice whose time is over is listed, not announced', () async {
    final shown = watchPhone();
    const reminder = 'CONSULTATION_REMINDER_15M';
    final inbox = _Inbox()
      ..rows = [notice('seen before', 'X', const Duration(hours: 5))];
    final cubit = NotificationCubit(inbox);
    addTearDown(cubit.close);
    await cubit.load();

    inbox.rows = [
      notice('reminder in time', reminder, const Duration(minutes: 2)),
      notice('late reminder', reminder, const Duration(hours: 3)),
      // Booked at the last moment: its time counts, not when it was written.
      notice('just booked', reminder, const Duration(minutes: 1),
          due: const Duration(minutes: 16)),
      notice('room still open', 'READY', const Duration(minutes: 9), ttl: 600),
      notice('room closed', 'READY', const Duration(minutes: 11), ttl: 600),
      notice('prescription', 'RX', const Duration(hours: 4)),
      ...inbox.rows,
    ];
    await cubit.load();
    await pumpEventQueue();
    expect(
        shown.toSet(), {'reminder in time', 'room still open', 'prescription'});
    expect(shown, hasLength(3));
    expect(cubit.state.items, hasLength(7), reason: 'all stay in the list');
  });

  // Edge cases 2027-01-01, EC-25: Android shows a push itself while the app is
  // in the background; coming back gave the same notice, and sound, again.
  test('what was pushed in the background is not shown again', () async {
    final shown = watchPhone();
    final inbox = _Inbox()
      ..rows = [notice('seen before', 'X', const Duration(hours: 5))];
    final cubit = NotificationCubit(inbox)..startPolling();
    addTearDown(cubit.close);
    await cubit.load();
    final phone = TestWidgetsFlutterBinding.instance;
    for (final state in [
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      phone.handleAppLifecycleStateChanged(state);
    }

    const ago = Duration(minutes: 2);
    inbox.rows = [
      notice('pushed', 'RX', ago, status: 'SENT_TO_PROVIDER'),
      notice('push failed', 'RX', ago, status: 'FAILED'),
      notice('push still to come', 'RX', ago, status: 'CREATED'),
      // While the app is in front it shows a push itself, under one number.
      notice('new', 'RX', -const Duration(seconds: 5),
          status: 'SENT_TO_PROVIDER'),
      ...inbox.rows,
    ];
    await cubit.load();
    await pumpEventQueue();
    expect(shown.toSet(), {'push failed', 'push still to come', 'new'});
    expect(shown, hasLength(3));
    expect(cubit.state.items, hasLength(5), reason: 'all stay in the list');
  });
}
