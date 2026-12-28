// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../network/api_client.dart';

/// Keeps trying until the server has this phone's push token. Without it no
/// message can appear while the app is closed, and a single refused or offline
/// attempt used to leave the phone silent until the app was fully restarted
/// (a campaign reached 2 of 7 accounts, 2026-12-23).
///
/// Tries again after a minute, then less and less often, and every time the
/// app comes back to the front, which includes closing Android's permission
/// dialog. It never shows a dialog itself, and sends a token only once.
class PushRegistration {
  PushRegistration({
    required this.allowed,
    required this.token,
    required this.send,
    required this.onError,
  }) {
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(attempt()));
  }

  /// Whether the phone currently allows this app's notifications.
  final Future<bool> Function() allowed;
  final Future<String?> Function() token;
  final Future<void> Function(String token) send;

  /// Told once, when [reportedAfter] tries in a row have failed. A phone that
  /// is offline for a moment, or that Google does not answer at once, usually
  /// registers at the next try.
  final void Function(Object error, StackTrace stack) onError;
  static const reportedAfter = 3;

  static const firstRetry = Duration(minutes: 1);
  static const slowestRetry = Duration(minutes: 16);

  late final AppLifecycleListener _lifecycle;
  Timer? _retry;
  Duration _wait = firstRetry;
  String? _sent;
  bool _busy = false;
  bool _again = false;
  int _failures = 0;
  bool _closed = false;

  Future<void> attempt() async {
    if (_closed) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    _retry?.cancel();
    var registered = false;
    try {
      do {
        _again = false;
        try {
          registered = await _register();
        } catch (error, stack) {
          registered = false;
          if (++_failures == reportedAfter) onError(error, stack);
        }
      } while (_again && !_closed);
    } finally {
      _busy = false;
    }
    if (_closed) return;
    if (registered) {
      _wait = firstRetry;
      _failures = 0;
      return;
    }
    _retry = Timer(_wait, () => unawaited(attempt()));
    if (_wait < slowestRetry) _wait *= 2;
  }

  Future<bool> _register() async {
    if (!await allowed()) return false;
    final current = await token();
    if (current == null || current.isEmpty || _closed) return false;
    if (current == _sent) return true;
    try {
      await send(current);
    } on ApiException catch (error) {
      // After 15 minutes away the first request only renews the session.
      if (error.code != 'SESSION_RENEWED') rethrow;
      await send(current);
    }
    _sent = current;
    return true;
  }

  void close() {
    _closed = true;
    _retry?.cancel();
    _lifecycle.dispose();
  }
}
