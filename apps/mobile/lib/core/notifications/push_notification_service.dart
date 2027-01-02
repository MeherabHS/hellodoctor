// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'local_notification_service.dart';
import 'notification_ids.dart';
import 'notification_taps.dart';
import 'push_registration.dart';
import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import '../../features/notifications/notification_repository.dart';
import '../network/client_error_reporter.dart';

/// Thin FCM adapter for the Doctor app. FCM messages only trigger a refresh of
/// the existing authenticated inbox; the payload is never used to authorize
/// navigation or change appointment, consultation or financial state.
class PushNotificationService {
  PushNotificationService({
    required this.repository,
    required this.onNotificationReceived,
  });

  final NotificationRepository repository;
  final Future<void> Function() onNotificationReceived;
  StreamSubscription<String>? _tokenSubscription;
  StreamSubscription<RemoteMessage>? _foregroundSubscription;
  StreamSubscription<RemoteMessage>? _openedSubscription;
  PushRegistration? _registration;
  bool _started = false;
  bool _disposed = false;

  Future<void> initialize() async {
    if (_started || _disposed) return;
    _started = true;
    try {
      await Firebase.initializeApp();
    } catch (error, stack) {
      // Missing google-services/GoogleService-Info configuration is a
      // deployment issue (see docs/FCM_SETUP.md) — push must never block
      // login or the app shell, but the failure must still be visible to
      // operators rather than silently invisible forever, so it goes through
      // the same sanitized client-diagnostics pipeline as any other
      // unexpected client error.
      _report(error, stack);
    }

    try {
      if (_disposed) return;
      final messaging = FirebaseMessaging.instance;
      _foregroundSubscription = FirebaseMessaging.onMessage.listen((message) {
        unawaited(showForegroundPush(message));
        unawaited(handleForegroundMessage());
      });
      _openedSubscription =
          FirebaseMessaging.onMessageOpenedApp.listen((message) {
        unawaited(handleOpenedMessage(message.data));
      });
      _registration = PushRegistration(
        allowed: () async {
          final settings = await messaging.getNotificationSettings();
          return settings.authorizationStatus != AuthorizationStatus.denied;
        },
        token: messaging.getToken,
        send: (token) async => repository.registerDevice(
          platform: NotificationRepository.currentPlatformLabel(),
          pushToken: token,
          deviceId: await repository.deviceId(),
        ),
        onError: _report,
      );
      _tokenSubscription = messaging.onTokenRefresh.listen((_) {
        unawaited(_registration?.attempt());
      });
      final initial = await messaging.getInitialMessage();
      if (initial != null) await handleOpenedMessage(initial.data);
      if (_disposed) return;
      try {
        // Not "provisional": an iPhone would then never ask, and put every
        // notice silently in its list instead of showing it.
        await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
      } catch (_) {
        // Home may be showing the same dialog at this moment, and Android
        // refuses a second one: expected, so not reported. The registration
        // below goes on regardless.
      }
      await _registration?.attempt();
    } catch (error, stack) {
      // Permissions, provider configuration and connectivity are all
      // best-effort. The in-app inbox remains available without FCM — but,
      // as above, the failure is still captured through sanitized
      // diagnostics instead of silently disappearing.
      _report(error, stack);
    }
  }

  void _report(Object error, StackTrace stack) {
    ClientErrorReporter.observe(error, stack,
        screen: 'Notifications', operation: 'push_init');
  }

  /// Shows a push that arrives while the app is open, with its own title and
  /// text, on its type's channel and sound (product owner, 2026-11-17: a
  /// notification must never be silent or wait for the inbox poll). Android
  /// does not display FCM notifications for a foreground app. Uses the id
  /// the inbox poll would use, so the notice never shows twice.
  static Future<void> showForegroundPush(RemoteMessage message) async {
    final notice = message.notification;
    final id = message.data['notification_id'];
    if (notice == null || id is! String || id.isEmpty) return;
    try {
      await LocalNotificationService.showNow(
        id: stableNotificationId(remoteEventKey(id)),
        channel: NotificationChannels.forType(
            '${message.data['notification_type'] ?? ''}'),
        title: notice.title ?? '',
        body: notice.body ?? '',
        payload: remoteEventKey(id),
      );
    } catch (_) {
      // Display is best-effort; the inbox still refreshes below.
    }
  }

  Future<void> handleForegroundMessage() async {
    if (!_disposed) await onNotificationReceived();
  }

  Future<void> handleOpenedMessage(Map<String, dynamic> data) async {
    if (_disposed) return;
    NotificationTaps.receive(data);
    await onNotificationReceived();
  }

  Future<void> dispose() async {
    _disposed = true;
    _registration?.close();
    await _tokenSubscription?.cancel();
    await _foregroundSubscription?.cancel();
    await _openedSubscription?.cancel();
  }
}
